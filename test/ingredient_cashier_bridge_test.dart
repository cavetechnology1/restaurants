import 'dart:async';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_adapter.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_ui.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_cashier_bridge.dart';

const receipt = OrderEntity(
  id: 7,
  receiptNumber: 'R7',
  userId: 1,
  subtotal: 4,
  discountAmount: 0,
  taxAmount: 0,
  totalAmount: 4,
  paidAmount: 4,
  dueAmount: 0,
  currencyCode: 'USD',
  exchangeRate: 1,
  paymentMethod: 'cash',
  status: 'completed',
  createdAt: 'now',
);

class FakeLocal extends LocalIngredientCheckoutAdapter {
  FakeLocal() : super(currentUser: () => null);
  @override
  bool get enabled => true;
  IngredientCheckoutRecovery? attempt = const IngredientCheckoutRecovery(
    requestKey: 'original',
    userId: 1,
    amount: '4',
    currencyCode: 'USD',
    itemsSummary: 'bread',
    tableNumber: 'A',
  );
  int resumes = 0;
  bool fail = false;
  Completer<void>? wait;
  @override
  Future<IngredientCheckoutRecovery?> pending() async => attempt;
  @override
  Future<OrderEntity> resume({required String expectedRequestKey}) async {
    if (expectedRequestKey != attempt?.requestKey) throw StateError('stale');
    resumes++;
    await wait?.future;
    if (fail) throw StateError('uncertain');
    attempt = null;
    return receipt;
  }
}

class FakeTabs extends TableTabService {
  final events = <String>[];
  @override
  Future<T> exclusive<T>(String table, Future<T> Function() op) async {
    events.add('lock:$table');
    return op();
  }

  @override
  void invalidatePendingWrites(String table) {
    events.add('invalidate:$table');
  }
}

void main() {
  test(
    'shipping gate stays off and recovery-only adapter rejects new checkout',
    () async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      c.read(currentUserProvider.notifier).state = const UserSession(
        id: 1,
        username: 'qa',
        displayName: 'QA',
        role: 'owner',
      );
      expect(c.read(ingredientCashierEnabledProvider), false);
      final adapter = c.read(ingredientCashierAdapterProvider);
      expect(adapter.enabled, true);
      expect(adapter.recoveryOnly, true);
      final draft = IngredientCheckoutPayload(
        items: const [],
        userId: 1,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
        decimalPlaces: 2,
        ingredientRecipeVersions: const {},
      );
      final denied = throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'reason',
          'RECOVERY_ONLY_NO_NEW_CHECKOUT',
        ),
      );
      await expectLater(adapter.beginTender(draft), denied);
      await expectLater(adapter.prepare(draft, const {}), denied);
    },
  );
  test(
    'recovery holds shared lease across async completion, rotates table queue and reports original',
    () async {
      final a = FakeLocal()..wait = Completer<void>();
      final tabs = FakeTabs();
      bool busy = false;
      IngredientCheckoutRecovery? review;
      final bridge = IngredientCashierBridge(
        a,
        tabs,
        onRecovered: (v) => review = v,
        acquireLease: () {
          if (busy) return false;
          busy = true;
          return true;
        },
        releaseLease: () => busy = false,
      );
      final future = bridge.resume(expectedRequestKey: 'original');
      await Future<void>.delayed(Duration.zero);
      expect(busy, true);
      await expectLater(
        bridge.resume(expectedRequestKey: 'original'),
        throwsStateError,
      );
      expect(a.resumes, 1);
      a.wait!.complete();
      expect((await future).id, 7);
      expect(busy, false);
      expect(tabs.events, ['lock:A', 'invalidate:A']);
      expect(review!.requestKey, 'original');
    },
  );
  test(
    'ambiguous failure invalidates pending saves and does not claim recovery',
    () async {
      final a = FakeLocal()..fail = true;
      final tabs = FakeTabs();
      bool reviewed = false;
      final bridge = IngredientCashierBridge(
        a,
        tabs,
        onRecovered: (_) => reviewed = true,
      );
      await expectLater(
        bridge.resume(expectedRequestKey: 'original'),
        throwsStateError,
      );
      expect(tabs.events, ['lock:A', 'invalidate:A']);
      expect(reviewed, false);
      expect(a.attempt, isNotNull);
    },
  );
  test(
    'untabled recovery publishes review without table or cart mutation',
    () async {
      final a =
          FakeLocal()
            ..attempt = const IngredientCheckoutRecovery(
              requestKey: 'till',
              userId: 1,
              amount: '4',
              currencyCode: 'USD',
              itemsSummary: 'bread',
            );
      final tabs = FakeTabs();
      IngredientCheckoutRecovery? review;
      await IngredientCashierBridge(
        a,
        tabs,
        onRecovered: (v) => review = v,
      ).resume(expectedRequestKey: 'till');
      expect(review!.requestKey, 'till');
      expect(tabs.events, isEmpty);
    },
  );
}
