import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/ingredient_receipt_service.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_receipt_dialog.dart';

const actor = UserSession(
  id: 1,
  username: 'fake',
  displayName: 'Fake',
  role: 'cashier',
);
const sale = OrderEntity(
  id: 1,
  receiptNumber: 'FAKE-1',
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
  createdAt: '2026-01-01',
);

class FakeReceipts implements IngredientReceiptService {
  bool attempted = false;
  int reservations = 0;
  Completer<void>? pause;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
  @override
  Future<IngredientReceipt> load({
    required String requestKey,
    required int actorId,
  }) async => IngredientReceipt(sale, [], [], attempted);
  @override
  Future<void> reservePrint({
    required String requestKey,
    required int actorId,
  }) async {
    if (attempted) {
      throw StateError('already');
    }
    attempted = true;
    reservations++;
    await pause?.future;
  }
}

void main() {
  Future<ProviderContainer> show(
    WidgetTester t,
    FakeReceipts service,
    Future<void> Function(IngredientReceipt) emit,
  ) async {
    final c = ProviderContainer(
      overrides: [ingredientReceiptServiceProvider.overrideWithValue(service)],
    );
    c.read(currentUserProvider.notifier).state = actor;
    addTearDown(c.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          home: Scaffold(
            body: IngredientReceiptDialog(
              requestKey: 'original',
              actorSession: actor,
              actorId: 1,
              printReceipt: emit,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  testWidgets(
    'double click confirmation, cancel, then failed output never auto retries',
    (t) async {
      final f = FakeReceipts();
      int emits = 0;
      await show(t, f, (_) async {
        emits++;
        throw StateError('unknown');
      });
      final action =
          t
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Print receipt'),
              )
              .onPressed!;
      action();
      action();
      await t.pumpAndSettle();
      expect(find.text('Print this receipt once?'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(f.reservations, 0);
      await t.tap(find.text('Print receipt'));
      await t.pumpAndSettle();
      await t.tap(find.text('Print once'));
      await t.pumpAndSettle();
      expect(emits, 1);
      expect(f.reservations, 1);
      expect(find.text('Print receipt'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      await show(t, f, (_) async {
        emits++;
      });
      expect(find.text('Print receipt'), findsNothing);
      expect(emits, 1);
    },
  );
  testWidgets(
    'session change after reservation prevents output and preserves uncertainty',
    (t) async {
      final f = FakeReceipts()..pause = Completer<void>();
      int emits = 0;
      final c = await show(t, f, (_) async {
        emits++;
      });
      await t.tap(find.text('Print receipt'));
      await t.pumpAndSettle();
      await t.tap(find.text('Print once'));
      await t.pump();
      c.read(currentUserProvider.notifier).state = null;
      await t.pump();
      f.pause!.complete();
      await t.pumpAndSettle();
      expect(f.reservations, 1);
      expect(emits, 0);
      expect(find.text('FAKE-1'), findsNothing);
      expect(find.text('Session changed. Close and reopen.'), findsOneWidget);
    },
  );
}
