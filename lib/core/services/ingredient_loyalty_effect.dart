import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'loyalty_cache.dart';
import '../utils/receipt_text.dart' as receipt;

/// Frozen checkout eligibility/settings. Absence on historical requests means
/// no inferred loyalty action, not eligibility from current runtime settings.
class IngredientLoyaltyContext {
  IngredientLoyaltyContext({
    required this.customerId,
    required this.phoneKey,
    required this.eligible,
    required this.settings,
  }) {
    if (customerId != null && customerId! <= 0 ||
        phoneKey != null && (phoneKey!.isEmpty || phoneKey!.length > 100) ||
        !settings.minOrderAmount.isFinite ||
        settings.minOrderAmount < 0 ||
        settings.stampsRequired < 0 ||
        settings.stampsRequired > 1000000000 ||
        eligible && customerId == null) {
      throw ArgumentError('Invalid frozen loyalty context');
    }
  }
  factory IngredientLoyaltyContext.fromCheckout({
    required int? customerId,
    required String? phone,
    required bool eligible,
    required LoyaltySettings settings,
  }) => IngredientLoyaltyContext(
    customerId: customerId,
    phoneKey: receipt.phoneKey(phone),
    eligible: eligible,
    settings: settings,
  );
  final int? customerId;
  final String? phoneKey;
  final bool eligible;
  final LoyaltySettings settings;
  Map<String, Object?> toJson() => {
    'version': 1,
    'customerId': customerId,
    'phoneKey': phoneKey,
    'eligible': eligible,
    'settings': settings.toJson(),
  };
  factory IngredientLoyaltyContext.fromJson(Map<String, dynamic> value) {
    if (value['version'] != 1) {
      throw ArgumentError('Unknown loyalty context version');
    }
    final s = Map<String, dynamic>.from(value['settings'] as Map);
    return IngredientLoyaltyContext(
      customerId: value['customerId'] as int?,
      phoneKey: value['phoneKey'] as String?,
      eligible: value['eligible'] as bool,
      settings: LoyaltySettings(
        enabled: s['enabled'] as bool,
        stampsRequired: s['stampsRequired'] as int,
        minOrderAmount: (s['minOrderAmount'] as num).toDouble(),
        rewardEn: s['rewardEn'] as String,
        rewardAr: s['rewardAr'] as String,
      ),
    );
  }
}

class IngredientLoyaltyEffect {
  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute(
      '''CREATE TABLE IF NOT EXISTS ingredient_loyalty_effects_v1(
      order_id INTEGER PRIMARY KEY, payload TEXT NOT NULL,
      before_stamps INTEGER, after_stamps INTEGER, created_at TEXT NOT NULL)''',
    );
    for (final action in ['UPDATE', 'DELETE']) {
      await db.execute(
        'CREATE TRIGGER IF NOT EXISTS ingredient_loyalty_effects_${action.toLowerCase()} BEFORE $action ON ingredient_loyalty_effects_v1 BEGIN SELECT RAISE(ABORT,\'Immutable loyalty effect\'); END',
      );
    }
  }

  static Future<
    ({Map<String, dynamic> cards, Map<String, dynamic> card, int stamps})
  >
  _readCard(DatabaseExecutor db, String key) async {
    final rows = await db.query(
      'app_settings',
      where: 'key=?',
      whereArgs: ['loyalty_cards'],
    );
    final cards =
        rows.isEmpty
            ? <String, dynamic>{}
            : Map<String, dynamic>.from(
              jsonDecode(rows.single['value'] as String) as Map,
            );
    final card = Map<String, dynamic>.from(cards[key] as Map? ?? {});
    final stamps = card['stamps'] ?? 0;
    if (stamps is! int || stamps < 0 || stamps > 9007199254740990) {
      throw StateError('Invalid loyalty balance');
    }
    return (cards: cards, card: card, stamps: stamps);
  }

  /// Read-only preflight. The transaction repeats this check to catch later changes.
  static Future<void> validateBeforeTender(
    DatabaseExecutor db,
    IngredientLoyaltyContext context, {
    required bool redeemed,
  }) async {
    if (context.eligible &&
        context.phoneKey != null &&
        (context.settings.enabled || redeemed)) {
      await _readCard(db, context.phoneKey!);
    }
  }

  /// Must run inside the SAME transaction as the ingredient sale/request.
  /// No remote call; no printer; exact existing local stamp formula.
  static Future<void> apply(
    Transaction tx, {
    required int orderId,
    required IngredientLoyaltyContext context,
  }) async {
    final orders = await tx.query(
      'orders',
      where: 'id=?',
      whereArgs: [orderId],
    );
    if (orders.length != 1 ||
        orders.single['customer_id'] != context.customerId) {
      throw StateError('Loyalty sale/customer mismatch');
    }
    final order = orders.single;
    final total = (order['total_amount'] as num).toDouble();
    final redeemed = order['loyalty_redeemed'] == 1;
    final payload = jsonEncode({
      'context': context.toJson(),
      'total': total,
      'redeemed': redeemed,
    });
    final previous = await tx.query(
      'ingredient_loyalty_effects_v1',
      where: 'order_id=?',
      whereArgs: [orderId],
    );
    if (previous.isNotEmpty) {
      if (previous.single['payload'] != payload) {
        throw StateError('Loyalty effect conflict');
      }
      return;
    }
    int? before, after;
    if (context.eligible &&
        context.phoneKey != null &&
        (context.settings.enabled || redeemed)) {
      final state = await _readCard(tx, context.phoneKey!);
      final cards = state.cards;
      final card = state.card;
      final stamps = state.stamps;
      before = stamps;
      after = LoyaltyCache.stampsAfterSale(
        stamps: before,
        settings: context.settings,
        total: total,
        redeemed: redeemed,
      );
      cards[context.phoneKey!] = {...card, 'stamps': after};
      await tx.insert('app_settings', {
        'key': 'loyalty_cards',
        'value': jsonEncode(cards),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await tx.insert('ingredient_loyalty_effects_v1', {
      'order_id': orderId,
      'payload': payload,
      'before_stamps': before,
      'after_stamps': after,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }
}
