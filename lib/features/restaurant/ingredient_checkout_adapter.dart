import '../../core/services/product_stock_config.dart';
import '../../core/services/order_stock_provenance.dart';
import 'dart:convert';
import '../../core/services/ingredient_payment_journal.dart';
import 'package:flutter/foundation.dart';
import '../../core/auth/permissions.dart';
import '../../core/database/app_database.dart';
import '../../core/models/entities.dart';
import '../../core/services/ingredient_checkout_coordinator.dart';
import '../../core/services/ingredient_checkout_attempt.dart';
import '../../core/services/restaurant_ingredient_service.dart';
import '../../core/utils/money.dart';
import 'ingredient_checkout_ui.dart';
import 'ingredient_inventory_provider.dart' show ingredientDecimal;

class IngredientPaymentRecovery {
  const IngredientPaymentRecovery({
    required this.entry,
    required this.basis,
    required this.summary,
    this.receipt,
  });
  final IngredientPaymentJournalEntry entry;
  final IngredientCheckoutPayload basis;
  final IngredientCheckoutRecovery summary;
  final OrderEntity? receipt;
  bool get awaitingTender => entry.finalPayload == null;
}

/// Dormant local UI bridge. No production provider selects the qualification
/// constructor. Never gives a new actor another actor's pending sale details.
class LocalIngredientCheckoutAdapter implements IngredientCheckoutUiAdapter {
  LocalIngredientCheckoutAdapter({required this.currentUser})
    : enabled = false,
      recoveryOnly = false,
      onCommitted = null;
  @visibleForTesting
  LocalIngredientCheckoutAdapter.forQualification({
    required this.currentUser,
    this.onCommitted,
  }) : enabled = true,
       recoveryOnly = false;
  LocalIngredientCheckoutAdapter.forRecovery({
    required this.currentUser,
    this.onCommitted,
  }) : enabled = true,
       recoveryOnly = true;
  final bool recoveryOnly;
  final UserSession? Function() currentUser;
  final void Function(OrderEntity receipt, String requestKey)? onCommitted;
  @override
  final bool enabled;
  UserSession _actor() {
    final user = currentUser();
    if (!enabled || user == null || !roleCan(user.role, Permission.sell)) {
      throw StateError('INGREDIENT_CHECKOUT_NOT_AVAILABLE');
    }
    return user;
  }

  void _same(UserSession actor) {
    final next = _actor();
    if (actor.id != next.id || actor.role != next.role) {
      throw StateError('CHECKOUT_ACTOR_CHANGED');
    }
  }

  IngredientCheckoutCoordinator get _coordinator {
    _actor();
    // This adapter is available only in explicitly opted-in local qualification.
    // ignore: invalid_use_of_visible_for_testing_member
    if (recoveryOnly) {
      return IngredientCheckoutCoordinator.forRecovery(
        currentUser: currentUser,
      );
    }
    // ignore: invalid_use_of_visible_for_testing_member
    return IngredientCheckoutCoordinator.forQualification(
      currentUser: currentUser,
    );
  }

  Future<Map<int, OrderStockSelection>> resolveStockSources(
    Set<int> productIds,
  ) async {
    final actor = _actor();
    if (recoveryOnly) throw StateError('RECOVERY_ONLY_NO_NEW_CHECKOUT');
    final result = await ProductStockConfig(
      AppDatabase.instance.db,
    ).resolve(actorId: actor.id, productIds: productIds);
    _same(actor);
    return result;
  }

  @override
  Future<List<IngredientRecipeChoice>> recipes(Set<int> productIds) async {
    final actor = _actor();
    if (recoveryOnly) throw StateError('RECOVERY_ONLY_NO_NEW_CHECKOUT');
    final db = AppDatabase.instance.db;
    await RestaurantIngredientService(db).ensureSchema();
    final result = <IngredientRecipeChoice>[];
    for (final product in productIds) {
      if (product <= 0) {
        throw ArgumentError('Invalid product');
      }
      final versions = await db.query(
        'restaurant_recipe_versions_v1',
        where: 'product_id=? AND sealed=1',
        whereArgs: [product],
        orderBy: 'version DESC',
      );
      for (final version in versions) {
        final lines = await db.rawQuery(
          'SELECT l.quantity_micro, i.name, i.base_unit FROM restaurant_recipe_lines_v1 l JOIN restaurant_ingredients_v1 i ON i.id=l.ingredient_id WHERE l.recipe_id=? ORDER BY i.name',
          [version['id']],
        );
        if (lines.isEmpty) {
          continue;
        }
        result.add(
          IngredientRecipeChoice(
            productId: product,
            recipeId: version['id'] as String,
            version: version['version'] as int,
            summary: lines
                .map(
                  (l) =>
                      '${l['name']}: ${ingredientDecimal(l['quantity_micro'] as int)} ${l['base_unit']}',
                )
                .join('\n'),
          ),
        );
      }
    }
    _same(actor);
    return List.unmodifiable(result);
  }

  Future<IngredientPaymentJournalEntry> beginTender(
    IngredientCheckoutPayload unpaidBasis,
  ) async {
    final actor = _actor();
    if (unpaidBasis.userId != actor.id) {
      throw StateError('CHECKOUT_ACTOR_CHANGED');
    }
    final entry = await _coordinator.beginTender(unpaidBasis);
    _same(actor);
    return entry;
  }

  Future<IngredientCheckoutAttempt> recordTender({
    required String expectedRequestKey,
    required IngredientCheckoutPayload payload,
  }) async {
    final actor = _actor();
    if (payload.userId != actor.id) throw StateError('CHECKOUT_ACTOR_CHANGED');
    final result = await _coordinator.recordTender(
      expectedRequestKey: expectedRequestKey,
      payload: payload,
    );
    _same(actor);
    return result;
  }

  Future<IngredientPaymentRecovery?> paymentJournal() async {
    final actor = _actor();
    final entry = await _coordinator.unresolvedPayment();
    _same(actor);
    if (entry == null) return null;
    final map = jsonDecode(entry.basis) as Map<String, dynamic>;
    map['paidAmount'] = 0;
    map['tenderRows'] = [];
    final basis = IngredientCheckoutPayload.decode(jsonEncode(map));
    final receipt =
        entry.finalPayload == null
            ? null
            : await _coordinator.reconcilePaymentReceipt(
              expectedRequestKey: entry.requestKey,
            );
    _same(actor);
    return IngredientPaymentRecovery(
      entry: entry,
      basis: basis,
      receipt: receipt,
      summary: _summary(entry.requestKey, basis),
    );
  }

  IngredientCheckoutRecovery _summary(
    String key,
    IngredientCheckoutPayload payload,
  ) {
    final precision = MoneyPrecision(payload.decimalPlaces);
    final units =
        payload.items.fold<int>(
          0,
          (sum, i) => sum + precision.units(i.lineTotal),
        ) -
        precision.units(payload.discountAmount) +
        precision.units(payload.taxAmount) +
        precision.units(payload.serviceCharge);
    return IngredientCheckoutRecovery(
      requestKey: key,
      userId: payload.userId,
      tableNumber: payload.tableNumber,
      amount: precision.value(units).toStringAsFixed(payload.decimalPlaces),
      currencyCode: payload.currencyCode,
      itemsSummary: payload.items
          .map((i) => '${i.product.name} × ${i.qty}')
          .join('\n'),
    );
  }

  Future<OrderEntity?> reconcilePaymentReceipt({
    required String expectedRequestKey,
  }) async {
    final actor = _actor();
    final receipt = await _coordinator.reconcilePaymentReceipt(
      expectedRequestKey: expectedRequestKey,
    );
    _same(actor);
    return receipt;
  }

  Future<void> declareNoCash({
    required String expectedRequestKey,
    required String reason,
  }) async {
    final actor = _actor();
    await _coordinator.declareNoCash(
      expectedRequestKey: expectedRequestKey,
      reason: reason,
    );
    _same(actor);
  }

  Future<void> reviewReceipt({
    required String expectedRequestKey,
    required int orderId,
    required String reason,
  }) async {
    final actor = _actor();
    await _coordinator.acknowledgePaymentReceipt(
      expectedRequestKey: expectedRequestKey,
      orderId: orderId,
      reason: reason,
    );
    _same(actor);
  }

  Future<IngredientCheckoutAttempt> prepare(
    IngredientCheckoutPayload draft,
    Map<int, String> selectedRecipes,
  ) async {
    final actor = _actor();
    if (draft.userId != actor.id) {
      throw StateError('CHECKOUT_ACTOR_CHANGED');
    }
    final result = await _coordinator.prepare(
      draft.withRecipes(selectedRecipes),
    );
    _same(actor);
    return result;
  }

  @override
  Future<IngredientCheckoutRecovery?> pending() async {
    final actor = _actor();
    final attempt = await _coordinator.pending();
    _same(actor);
    if (attempt == null) {
      return null;
    }
    final payload = IngredientCheckoutPayload.decode(attempt.payload);
    final precision = MoneyPrecision(payload.decimalPlaces);
    final units =
        payload.items.fold<int>(
          0,
          (sum, i) => sum + precision.units(i.lineTotal),
        ) -
        precision.units(payload.discountAmount) +
        precision.units(payload.taxAmount) +
        precision.units(payload.serviceCharge);
    return IngredientCheckoutRecovery(
      requestKey: attempt.requestKey,
      userId: payload.userId,
      tableNumber: payload.tableNumber,
      amount: precision.value(units).toStringAsFixed(payload.decimalPlaces),
      currencyCode: payload.currencyCode,
      itemsSummary: payload.items
          .map((i) => '${i.product.name} × ${i.qty}')
          .join('\n'),
    );
  }

  @override
  Future<void> abandon({
    required String expectedRequestKey,
    required String reason,
  }) async {
    final actor = _actor();
    await _coordinator.abandon(
      expectedRequestKey: expectedRequestKey,
      reason: reason,
    );
    _same(actor);
  }

  @override
  Future<OrderEntity> resume({required String expectedRequestKey}) async {
    final actor = _actor();
    final journal = await _coordinator.unresolvedPayment();
    if (journal != null && journal.requestKey != expectedRequestKey) {
      throw StateError('PAYMENT_CHANGED');
    }
    final existing =
        journal == null
            ? null
            : await _coordinator.reconcilePaymentReceipt(
              expectedRequestKey: expectedRequestKey,
            );
    final receipt =
        existing ??
        await _coordinator.resume(expectedRequestKey: expectedRequestKey);
    onCommitted?.call(receipt, expectedRequestKey);
    _same(actor);
    return receipt;
  }
}
