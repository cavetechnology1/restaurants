import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_adapter.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_ui.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_payment_recovery_panel.dart';

void main() {
  final basis = IngredientCheckoutPayload(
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
  IngredientPaymentRecovery payment({
    bool recorded = false,
    OrderEntity? receipt,
  }) => IngredientPaymentRecovery(
    entry: IngredientPaymentJournalEntry({
      'request_key': 'fake-key',
      'basis': '{}',
      'actor_id': 1,
      if (recorded) 'final_payload': '{}',
    }),
    basis: basis,
    receipt: receipt,
    summary: const IngredientCheckoutRecovery(
      requestKey: 'fake-key',
      userId: 1,
      amount: '4.00',
      currencyCode: 'USD',
      itemsSummary: 'Fake tea × 2',
    ),
  );
  Future<void> mount(
    WidgetTester tester, {
    bool recorded = false,
    bool busy = false,
    Future<void> Function(String)? noCash,
    Future<void> Function(double, double)? record,
    Future<void> Function()? retry,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: IngredientPaymentRecoveryPanel(
            payment: payment(recorded: recorded),
            busy: busy,
            onNoCash: noCash ?? (_) async {},
            onRecordReceived: record ?? (_, __) async {},
            onRetry: retry ?? () async {},
            onReview: () async {},
          ),
        ),
      ),
    );
  }

  testWidgets('unknown cash has no automatic resolution or retry', (
    tester,
  ) async {
    var noCash = 0, recorded = 0;
    await mount(
      tester,
      noCash: (_) async {
        noCash++;
      },
      record: (_, __) async {
        recorded++;
      },
    );
    expect(
      find.text('Cash outcome is unknown. Do not collect again.'),
      findsOneWidget,
    );
    expect(find.text('Retry recorded checkout'), findsNothing);
    expect(noCash, 0);
    expect(recorded, 0);
    await tester.tap(find.text('Declare no cash collected'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep blocked'));
    await tester.pumpAndSettle();
    expect(noCash, 0);
    expect(recorded, 0);
    expect(tester.takeException(), isNull);
  });
  testWidgets('no cash declaration requires explicit nonempty reason', (
    tester,
  ) async {
    String? reason;
    await mount(
      tester,
      noCash: (value) async {
        reason = value;
      },
    );
    await tester.tap(find.text('Declare no cash collected'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      'Checked drawer: no cash received',
    );
    await tester.tap(find.text('Confirm no cash collected'));
    await tester.pumpAndSettle();
    expect(reason, 'Checked drawer: no cash received');
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'already received cash is explicit and never collected by opening',
    (tester) async {
      List<double>? amounts;
      await mount(
        tester,
        record: (received, change) async {
          amounts = [received, change];
        },
      );
      await tester.tap(find.text('Record cash already received'));
      await tester.pumpAndSettle();
      expect(amounts, isNull);
      await tester.enterText(find.byType(TextField).at(0), '5.00');
      await tester.enterText(find.byType(TextField).at(1), '1.00');
      await tester.tap(find.text('Record verified cash'));
      await tester.pumpAndSettle();
      expect(amounts, [5, 1]);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('recorded tender cannot be declared unpaid or recollected', (
    tester,
  ) async {
    var retries = 0;
    await mount(
      tester,
      recorded: true,
      retry: () async {
        retries++;
      },
    );
    expect(find.text('Declare no cash collected'), findsNothing);
    expect(find.text('Record cash already received'), findsNothing);
    expect(retries, 0);
    await tester.tap(find.text('Retry recorded checkout'));
    await tester.pumpAndSettle();
    expect(retries, 1);
  });
  testWidgets('busy state disables manual resolution', (tester) async {
    var calls = 0;
    await mount(
      tester,
      busy: true,
      noCash: (_) async {
        calls++;
      },
      record: (_, __) async {
        calls++;
      },
    );
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Declare no cash collected'),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Record cash already received'),
          )
          .onPressed,
      isNull,
    );
    expect(calls, 0);
  });
  testWidgets(
    'invalid received cash stays blocked without callback or exception',
    (tester) async {
      var calls = 0;
      await mount(
        tester,
        record: (_, __) async {
          calls++;
        },
      );
      await tester.tap(find.text('Record cash already received'));
      await tester.pumpAndSettle();
      for (final value in ['-1', '4.001', 'NaN', '1e6', '']) {
        await tester.enterText(find.byType(TextField).at(0), value);
        await tester.tap(find.text('Record verified cash'));
        await tester.pumpAndSettle();
        expect(find.text('Enter exact nonnegative amounts'), findsOneWidget);
        expect(calls, 0);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('Keep blocked'));
      await tester.pumpAndSettle();
    },
  );
  testWidgets('blank no-cash reason never resolves the journal', (
    tester,
  ) async {
    var calls = 0;
    await mount(
      tester,
      noCash: (_) async {
        calls++;
      },
    );
    await tester.tap(find.text('Declare no cash collected'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm no cash collected'));
    await tester.pumpAndSettle();
    expect(find.text('Reason is required'), findsOneWidget);
    expect(calls, 0);
    await tester.tap(find.text('Keep blocked'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
