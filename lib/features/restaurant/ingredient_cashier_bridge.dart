import '../../core/database/app_database.dart';
import '../../core/services/ingredient_checkout_mode.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/entities.dart';
import '../../core/models/restaurant_ingredient.dart';
import '../../core/providers/providers.dart';
import '../../core/services/ingredient_checkout_attempt.dart';
import '../../core/services/ingredient_checkout_coordinator.dart';
import '../../core/services/table_tab_service.dart';
import 'ingredient_checkout_adapter.dart';
import 'ingredient_checkout_ui.dart';

/// No setting, route or entitlement can activate this gate. Qualification tests
/// may override it. Shipping default remains false.
final ingredientCashierTableServiceProvider = Provider<TableTabService>(
  (ref) => TableTabService(),
);
final ingredientCashierCapabilityProvider = Provider<bool>(
  (ref) => RestaurantIngredientsCapability.automaticConsumptionEnabled,
);
final ingredientCashierModeReadyProvider = Provider<bool>(
  (ref) =>
      !ref.watch(ingredientCashierCapabilityProvider) ||
      ref.watch(ingredientCashierRequestedProvider) is AsyncData<bool>,
);
final ingredientCashierRequestedProvider = FutureProvider<bool>(
  (ref) => IngredientCheckoutMode(AppDatabase.instance.db).requested(),
);
final ingredientCashierPendingProbeProvider = Provider<Future<bool> Function()>(
  (ref) =>
      () => IngredientCheckoutMode(AppDatabase.instance.db).hasUnresolved(),
);
final ingredientCashierEnabledProvider = Provider<bool>(
  (ref) =>
      ref.watch(ingredientCashierCapabilityProvider) &&
      (ref.watch(ingredientCashierRequestedProvider).valueOrNull ?? false),
);
final ingredientCashierUncertainProvider = StateProvider<bool>((ref) => false);
final ingredientCashierReviewProvider =
    StateProvider<IngredientCheckoutRecovery?>((ref) => null);
final ingredientCashierAdapterProvider =
    Provider<LocalIngredientCheckoutAdapter>((ref) {
      UserSession? actor() => ref.read(currentUserProvider);
      final enabled = ref.watch(ingredientCashierEnabledProvider);
      final review = ref.read(ingredientCashierReviewProvider.notifier);
      final uncertain = ref.read(ingredientCashierUncertainProvider.notifier);
      // ignore: invalid_use_of_visible_for_testing_member
      void committed(OrderEntity receipt, String key) {
        review.state = IngredientCheckoutRecovery(
          requestKey: key,
          userId: receipt.userId,
          amount: receipt.totalAmount.toString(),
          currencyCode: receipt.currencyCode,
          itemsSummary: receipt.receiptNumber,
          tableNumber: receipt.tableNumber,
        );
        uncertain.state = false;
      }

      return enabled
          // ignore: invalid_use_of_visible_for_testing_member
          ? LocalIngredientCheckoutAdapter.forQualification(
            currentUser: actor,
            onCommitted: committed,
          )
          : LocalIngredientCheckoutAdapter.forRecovery(
            currentUser: actor,
            onCommitted: committed,
          );
    });

/// Recovery never saves a cart. It serializes against existing table writes and
/// invalidates their generation even when commit acknowledgement is uncertain.
class IngredientCashierBridge implements IngredientCheckoutUiAdapter {
  IngredientCashierBridge(
    this.adapter,
    this.tabs, {
    this.onRecovered,
    this.acquireLease,
    this.releaseLease,
    this.onAbandoned,
  });
  final bool Function()? acquireLease;
  final void Function()? releaseLease;
  final void Function()? onAbandoned;
  final void Function(IngredientCheckoutRecovery)? onRecovered;
  final LocalIngredientCheckoutAdapter adapter;
  final TableTabService tabs;
  @override
  bool get enabled => adapter.enabled;
  @override
  Future<List<IngredientRecipeChoice>> recipes(Set<int> ids) =>
      adapter.recipes(ids);
  @override
  Future<IngredientCheckoutRecovery?> pending() => adapter.pending();
  Future<IngredientCheckoutAttempt> prepare(
    IngredientCheckoutPayload payload,
    Map<int, String> recipes,
  ) => adapter.prepare(payload, recipes);
  @override
  Future<void> abandon({
    required String expectedRequestKey,
    required String reason,
  }) async {
    await adapter.abandon(
      expectedRequestKey: expectedRequestKey,
      reason: reason,
    );
    onAbandoned?.call();
  }

  @override
  Future<OrderEntity> resume({required String expectedRequestKey}) async {
    if (acquireLease != null && !acquireLease!()) {
      throw StateError('CHECKOUT_BUSY');
    }
    try {
      final original = await adapter.pending();
      if (original == null || original.requestKey != expectedRequestKey) {
        throw StateError('CHECKOUT_REQUEST_CHANGED');
      }
      final table = original.tableNumber;
      Future<OrderEntity> run() async {
        try {
          final receipt = await adapter.resume(
            expectedRequestKey: expectedRequestKey,
          );
          onRecovered?.call(original);
          return receipt;
        } finally {
          if (table != null) tabs.invalidatePendingWrites(table);
        }
      }

      return table == null ? await run() : await tabs.exclusive(table, run);
    } finally {
      releaseLease?.call();
    }
  }
}
