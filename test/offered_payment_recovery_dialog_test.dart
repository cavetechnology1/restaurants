import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_adapter.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_ui.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_payment_recovery_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/models/offered_payment_snapshot.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/restaurant/offered_payment_recovery_dialog.dart';

const owner = UserSession(
  id: 1,
  username: 'qa',
  displayName: 'QA',
  role: 'owner',
);
void main() {
  final confirm = find.byKey(const Key('confirm-observed-payment'));
  Future<void> drain(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  late ProviderContainer container;
  late ValueNotifier<String> request;
  ObservedPaymentRows? result;
  int callbacks = 0;
  Future<void> open(WidgetTester t, String method) async {
    result = null;
    callbacks = 0;
    container = ProviderContainer();
    container.read(currentUserProvider.notifier).state = owner;
    request = ValueNotifier('original-request');
    addTearDown(() {
      container.dispose();
      request.dispose();
    });
    final offer = OfferedPaymentSnapshot(
      baseCurrency: 'USD',
      displayCurrency: 'LBP',
      method: method,
      totalBase: 2,
      currencies: const [
        CurrencyEntity(
          code: 'USD',
          name: 'Dollar',
          symbol: r'$',
          rateToBase: 1,
          isBase: true,
        ),
        CurrencyEntity(
          code: 'LBP',
          name: 'Pound',
          symbol: 'L',
          rateToBase: 100,
          decimalPlaces: 0,
        ),
      ],
      whishPhone: method == 'whish' ? 'ORIGINAL-RECIPIENT' : null,
    );
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder:
                (context) => Scaffold(
                  body: TextButton(
                    onPressed: () async {
                      final value = await showDialog<ObservedPaymentRows>(
                        context: context,
                        builder:
                            (_) => OfferedPaymentRecoveryDialog(
                              offer: offer,
                              actor: owner,
                              requestKey: 'original-request',
                              currentRequest: request,
                            ),
                      );
                      if (value != null) {
                        callbacks++;
                        result = value;
                      }
                    },
                    child: const Text('Open'),
                  ),
                ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    await drain(t);
  }

  testWidgets(
    'panel removal redacts an open offer without callback or disposal error',
    (t) async {
      final scope = ProviderContainer();
      scope.read(currentUserProvider.notifier).state = owner;
      final visible = ValueNotifier(true);
      var writes = 0;
      final offer = OfferedPaymentSnapshot(
        baseCurrency: 'USD',
        displayCurrency: 'EUR',
        method: 'whish',
        totalBase: 10,
        currencies: const [
          CurrencyEntity(
            code: 'USD',
            name: 'Dollar',
            symbol: r'$',
            rateToBase: 1,
            isBase: true,
          ),
          CurrencyEntity(
            code: 'EUR',
            name: 'Euro',
            symbol: 'E',
            rateToBase: 1 / 3,
          ),
        ],
        whishPhone: 'PRIVATE-ORIGINAL-RECIPIENT',
      );
      final payment = IngredientPaymentRecovery(
        entry: IngredientPaymentJournalEntry({
          'request_key': 'panel-key',
          'actor_id': 1,
          'basis': '{}',
        }),
        basis: IngredientCheckoutPayload(
          items: const [],
          userId: 1,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 0,
          paymentMethod: 'whish',
          currencyCode: 'USD',
          exchangeRate: 1,
          decimalPlaces: 2,
          ingredientRecipeVersions: const {},
          offeredPayment: offer,
        ),
        summary: const IngredientCheckoutRecovery(
          requestKey: 'panel-key',
          userId: 1,
          amount: '10.00',
          currencyCode: 'USD',
          itemsSummary: 'Fake item',
        ),
      );
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: visible,
                builder:
                    (_, shown, __) =>
                        shown
                            ? IngredientPaymentRecoveryPanel(
                              payment: payment,
                              busy: false,
                              onNoCash: (_) async {},
                              onRecordReceived: (_, __) async {},
                              onRetry: () async {},
                              onReview: () async {},
                              onRecordTenderRows: (_, __) async {
                                writes++;
                              },
                            )
                            : const Text('Panel removed'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Record Whish payment already confirmed'));
      await drain(t);
      expect(find.text('whish: 10.00 USD / 3.33 EUR'), findsOneWidget);
      expect(find.textContaining('PRIVATE-ORIGINAL-RECIPIENT'), findsOneWidget);
      visible.value = false;
      await drain(t);
      expect(find.textContaining('PRIVATE-ORIGINAL-RECIPIENT'), findsNothing);
      expect(find.byKey(const Key('observed-amount-0')), findsNothing);
      expect(confirm, findsNothing);
      expect(
        find.text('Session or request changed. Close and review again.'),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
      await t.tap(find.text('Close'));
      await drain(t);
      expect(writes, 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      scope.dispose();
      visible.dispose();
    },
  );

  testWidgets(
    'explicit mixed currency cash and returned change use original frozen rates',
    (t) async {
      await open(t, 'cash');
      await t.enterText(find.byKey(const Key('observed-amount-0')), '300');
      await t.tap(find.byKey(const Key('add-observed-change')));
      await drain(t);
      await t.ensureVisible(find.byKey(const Key('observed-currency-1')));
      await drain(t);
      await t.tap(find.byKey(const Key('observed-currency-1')));
      await drain(t);
      await t.tap(find.text('USD').last);
      await drain(t);
      await t.enterText(find.byKey(const Key('observed-amount-1')), '1');
      await t.tap(confirm);
      await drain(t);
      expect(callbacks, 1);
      expect(result!.paid, 2);
      expect(result!.rows.map((r) => r.kind), ['tender', 'change']);
      expect(result!.rows.map((r) => r.currencyCode), ['LBP', 'USD']);
      expect(result!.rows.map((r) => r.amountInBase), [3, 1]);
    },
  );
  testWidgets(
    'foreign card records only observed amount without change or full amount guess',
    (t) async {
      await open(t, 'card');
      expect(find.byKey(const Key('add-observed-change')), findsNothing);
      expect(
        t
            .widget<TextField>(find.byKey(const Key('observed-amount-0')))
            .controller!
            .text,
        isEmpty,
      );
      await t.enterText(find.byKey(const Key('observed-amount-0')), '100');
      await t.tap(confirm);
      await drain(t);
      expect(callbacks, 1);
      expect(result!.paid, 1);
      expect(result!.rows.single.amount, 100);
    },
  );
  testWidgets(
    'Whish partial and overprecise observations remain blocked, full original offer records once',
    (t) async {
      await open(t, 'whish');
      expect(find.textContaining('ORIGINAL-RECIPIENT'), findsOneWidget);
      for (final input in ['100', '200.1', '1e100']) {
        await t.enterText(find.byKey(const Key('observed-amount-0')), input);
        await t.tap(confirm);
        await drain(t);
        expect(find.byKey(const Key('observed-payment-error')), findsOneWidget);
        expect(callbacks, 0);
      }
      await t.enterText(find.byKey(const Key('observed-amount-0')), '200');
      await t.tap(confirm);
      await drain(t);
      expect(callbacks, 1);
      expect(result!.paid, 2);
      expect(result!.rows.single.amount, 200);
    },
  );
  testWidgets('cash never invents missing returned change', (t) async {
    await open(t, 'cash');
    await t.enterText(find.byKey(const Key('observed-amount-0')), '100');
    await t.tap(confirm);
    await drain(t);
    expect(callbacks, 0);
    expect(find.byKey(const Key('observed-payment-error')), findsOneWidget);
    await t.tap(find.text('Keep blocked'));
    await drain(t);
    expect(result, isNull);
  });
  for (final actorChange in [true, false]) {
    testWidgets(
      '${actorChange ? 'actor' : 'request'} change redacts original recipient and removes action',
      (t) async {
        await open(t, 'whish');
        if (actorChange) {
          container
              .read(currentUserProvider.notifier)
              .state = const UserSession(
            id: 2,
            username: 'new',
            displayName: 'New',
            role: 'owner',
          );
        } else {
          request.value = 'different-request';
        }
        await drain(t);
        expect(find.textContaining('ORIGINAL-RECIPIENT'), findsNothing);
        expect(find.byKey(const Key('observed-amount-0')), findsNothing);
        expect(confirm, findsNothing);
        await t.tap(find.text('Close'));
        await drain(t);
        expect(callbacks, 0);
      },
    );
  }
}
