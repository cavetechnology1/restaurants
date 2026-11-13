import 'dart:convert';

import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/utils/receipt_text.dart';

/// The shop's loyalty card settings (shop.loyalty in the cloud).
class LoyaltySettings {
  const LoyaltySettings({
    this.enabled = false,
    this.stampsRequired = 10,
    this.minOrderAmount = 0,
    this.rewardEn = '',
    this.rewardAr = '',
  });

  final bool enabled;
  final int stampsRequired;
  final double minOrderAmount;
  final String rewardEn;
  final String rewardAr;

  String reward({required bool arabic}) =>
      (arabic && rewardAr.isNotEmpty)
          ? rewardAr
          : (rewardEn.isNotEmpty ? rewardEn : rewardAr);

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'stampsRequired': stampsRequired,
    'minOrderAmount': minOrderAmount,
    'rewardEn': rewardEn,
    'rewardAr': rewardAr,
  };

  /// The settings kept on this computer (see [LoyaltyCache]).
  static Future<LoyaltySettings> load() => LoyaltyCache.settings();

  factory LoyaltySettings.fromJson(Map<String, dynamic> j) => LoyaltySettings(
    enabled: j['enabled'] as bool? ?? false,
    stampsRequired: (j['stampsRequired'] as num?)?.toInt() ?? 10,
    minOrderAmount: (j['minOrderAmount'] as num?)?.toDouble() ?? 0,
    rewardEn: j['rewardEn'] as String? ?? '',
    rewardAr: j['rewardAr'] as String? ?? '',
  );
}

/// One customer's card, as last seen (cloud) plus this till's own sales
/// since then, so the count is right offline too.
class LoyaltyCardInfo {
  const LoyaltyCardInfo({this.id, required this.stamps});
  final String? id;
  final int stamps;

  String? get link => id == null ? null : '$loyaltyCardBaseUrl$id';
}

/// Loyalty data kept on this computer: the settings and every card by
/// phone key. Filled by cloud sync; updated right away after each sale.
/// The cloud (applyLoyaltyFromOrder) stays the source of truth - the next
/// sync replaces these numbers with the real ones.
class LoyaltyCache {
  static const _kSettings = 'loyalty_settings';
  static const _kCards = 'loyalty_cards';

  static Future<LoyaltySettings> settings() async {
    try {
      final raw = await PreferencesService().getString(_kSettings);
      if (raw == null || raw.isEmpty) return const LoyaltySettings();
      return LoyaltySettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const LoyaltySettings();
    }
  }

  static Future<Map<String, Map<String, dynamic>>> _cards() async {
    try {
      final raw = await PreferencesService().getString(_kCards);
      if (raw == null || raw.isEmpty) return {};
      return (jsonDecode(raw) as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, Map<String, dynamic>.from(v as Map)),
      );
    } catch (_) {
      return {};
    }
  }

  /// Replaces everything with what the cloud has (cloud sync).
  static Future<void> replace(
    LoyaltySettings settings,
    Map<String, ({String id, int stamps})> cards,
  ) async {
    final prefs = PreferencesService();
    await prefs.setString(_kSettings, jsonEncode(settings.toJson()));
    await prefs.setString(
      _kCards,
      jsonEncode({
        for (final e in cards.entries)
          e.key: {'id': e.value.id, 'stamps': e.value.stamps},
      }),
    );
  }

  /// The card for [phone], or an empty one (no stamps yet).
  static Future<LoyaltyCardInfo?> forPhone(String? phone) async {
    final key = phoneKey(phone);
    if (key == null) return null;
    final c = (await _cards())[key];
    return LoyaltyCardInfo(
      id: c?['id'] as String?,
      stamps: (c?['stamps'] as num?)?.toInt() ?? 0,
    );
  }

  /// What a sale does to the card - same rules as the server.
  static int stampsAfterSale({
    required int stamps,
    required LoyaltySettings settings,
    required double total,
    required bool redeemed,
  }) {
    final stamp = settings.enabled && total >= settings.minOrderAmount ? 1 : 0;
    final next = stamps + stamp - (redeemed ? settings.stampsRequired : 0);
    return next < 0 ? 0 : next;
  }

  /// Records this till's sale on the local copy right away.
  static Future<LoyaltyCardInfo?> recordSale({
    required String? phone,
    required double total,
    required bool redeemed,
  }) async {
    final key = phoneKey(phone);
    if (key == null) return null;
    final s = await settings();
    if (!s.enabled && !redeemed) return forPhone(phone);
    final cards = await _cards();
    final c = cards[key] ?? {};
    final stamps = stampsAfterSale(
      stamps: (c['stamps'] as num?)?.toInt() ?? 0,
      settings: s,
      total: total,
      redeemed: redeemed,
    );
    cards[key] = {...c, 'stamps': stamps};
    await PreferencesService().setString(_kCards, jsonEncode(cards));
    return LoyaltyCardInfo(id: c['id'] as String?, stamps: stamps);
  }
}
