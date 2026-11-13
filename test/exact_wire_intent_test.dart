import 'dart:convert';
import 'dart:io';
import 'package:cave_restaurants/core/services/exact_wire_intent.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(ExactWireIntentStore.schema);
  });
  tearDown(() async => db.close());
  test('Node and Dart hash the exact same UTF-8 bytes and numbers', () {
    const payload =
        '{"expectedActorUid":"actor","orderId":"o","amount":1.0,"note":"العربية ☃"}';
    expect(
      ExactWireIntentStore.fingerprint('order-payment', 'actor', payload),
      'a087128d201536b41bca0dfbdc75f0dd183763ef97dbaa00b32913d31ae29898',
    );
  });
  test(
    'legacy rows and missing identity stay held; frozen request survives retry',
    () async {
      const kind = 'order-payment';
      final request = {
        'orderId': 'order',
        'paymentId': 'stable-payment',
        'amount': 1.0,
        'expectedActorUid': 'actor',
      };
      Future<FrozenWireIntent> freeze({
        String actor = 'actor',
        String snapshot = 'before',
        Map<String, dynamic>? value,
      }) => db.transaction(
        (tx) => ExactWireIntentStore.freeze(
          tx,
          kind: kind,
          localId: 1,
          actor: actor,
          shop: 'shop',
          request: value ?? request,
          snapshot: snapshot,
        ),
      );
      await expectLater(freeze(), throwsStateError);
      await db.transaction(
        (tx) => ExactWireIntentStore.enrollNew(
          tx,
          kind: kind,
          localId: 1,
          actor: null,
          shop: 'shop',
        ),
      );
      await expectLater(freeze(), throwsStateError);
      await db.transaction(
        (tx) => ExactWireIntentStore.enrollNew(
          tx,
          kind: kind,
          localId: 1,
          actor: 'actor',
          shop: 'shop',
        ),
      );
      final initial = await freeze(), retry = await freeze();
      expect(retry.payload, initial.payload);
      expect(retry.fingerprint, initial.fingerprint);
      await expectLater(freeze(actor: 'other'), throwsStateError);
      await expectLater(freeze(snapshot: 'changed'), throwsStateError);
      await expectLater(
        freeze(value: {...request, 'amount': 2.0}),
        throwsStateError,
      );
      expect(ExactWireIntentStore.verifyResponse(initial, {}), false);
      expect(
        ExactWireIntentStore.verifyResponse(initial, {
          'intentReceipt': {
            'protocol': 'exact-wire-v2',
            'fingerprint': 'other',
          },
        }),
        false,
      );
      expect(
        ExactWireIntentStore.verifyResponse(initial, {
          'intentReceipt': {
            'protocol': 'exact-wire-v2',
            'fingerprint': initial.fingerprint,
          },
        }),
        true,
      );
    },
  );
  test('database rollback leaves no eligible operation', () async {
    await expectLater(
      db.transaction((tx) async {
        await ExactWireIntentStore.enrollNew(
          tx,
          kind: 'order-create',
          localId: 5,
          actor: 'actor',
          shop: 'shop',
        );
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    expect(await db.query('exact_wire_intents'), isEmpty);
  });
  test('frozen bytes survive a real database close and reopen', () async {
    final dir = await Directory.systemTemp.createTemp('exact-wire-test-');
    final path = '${dir.path}/journal.db';
    final disk = await databaseFactoryFfi.openDatabase(path);
    try {
      await disk.execute(ExactWireIntentStore.schema);
      await disk.transaction(
        (tx) => ExactWireIntentStore.enrollNew(
          tx,
          kind: 'order-create',
          localId: 7,
          actor: 'actor',
          shop: 'shop',
        ),
      );
      final request = {
        'expectedActorUid': 'actor',
        'orderId': 'sale',
        'total': 1.0,
      };
      final first = await disk.transaction(
        (tx) => ExactWireIntentStore.freeze(
          tx,
          kind: 'order-create',
          localId: 7,
          actor: 'actor',
          shop: 'shop',
          request: request,
          snapshot: 'sale-snapshot',
        ),
      );
      await disk.close();
      final reopened = await databaseFactoryFfi.openDatabase(path);
      try {
        final retry = await reopened.transaction(
          (tx) => ExactWireIntentStore.freeze(
            tx,
            kind: 'order-create',
            localId: 7,
            actor: 'actor',
            shop: 'shop',
            request: request,
            snapshot: 'sale-snapshot',
          ),
        );
        expect(retry.payload, first.payload);
        expect(retry.fingerprint, first.fingerprint);
        expect((await reopened.query('exact_wire_intents')).length, 1);
      } finally {
        await reopened.close();
      }
    } finally {
      if (disk.isOpen) await disk.close();
      await dir.delete(recursive: true);
    }
  });
  test(
    'lost response replays committed payload and rejects changed local state',
    () async {
      await db.transaction(
        (tx) => ExactWireIntentStore.enrollNew(
          tx,
          kind: 'order-payment',
          localId: 9,
          actor: 'actor',
          shop: 'shop',
        ),
      );
      final initial = await db.transaction(
        (tx) => ExactWireIntentStore.freeze(
          tx,
          kind: 'order-payment',
          localId: 9,
          actor: 'actor',
          shop: 'shop',
          request: {
            'orderId': 'sale',
            'paymentId': 'p',
            'expectedActorUid': 'actor',
            'amount': 3.0,
          },
          snapshot: 'financial-state',
        ),
      );
      // A synthetic server commits once but its response is lost.
      final server = <String, String>{};
      server['p'] = initial.fingerprint;
      final retry = await db.transaction(
        (tx) => ExactWireIntentStore.loadFrozen(
          tx,
          kind: 'order-payment',
          localId: 9,
          actor: 'actor',
          shop: 'shop',
          snapshot: 'financial-state',
        ),
      );
      expect(retry.envelope, initial.envelope);
      expect(
        ExactWireIntentStore.verifyResponse(retry, {
          'intentReceipt': {
            'protocol': 'exact-wire-v2',
            'fingerprint': server['p'],
          },
        }),
        isTrue,
      );
      expect(server.length, 1);
      await expectLater(
        db.transaction(
          (tx) => ExactWireIntentStore.loadFrozen(
            tx,
            kind: 'order-payment',
            localId: 9,
            actor: 'other',
            shop: 'shop',
            snapshot: 'financial-state',
          ),
        ),
        throwsStateError,
      );
      await expectLater(
        db.transaction(
          (tx) => ExactWireIntentStore.loadFrozen(
            tx,
            kind: 'order-payment',
            localId: 9,
            actor: 'actor',
            shop: 'other',
            snapshot: 'financial-state',
          ),
        ),
        throwsStateError,
      );
      await expectLater(
        db.transaction(
          (tx) => ExactWireIntentStore.loadFrozen(
            tx,
            kind: 'order-payment',
            localId: 9,
            actor: 'actor',
            shop: 'shop',
            snapshot: 'changed',
          ),
        ),
        throwsStateError,
      );
    },
  );
  test(
    'payment receipt alone or changed persisted fields never confirms the outcome',
    () {
      final payload = jsonEncode({
        'orderId': 'sale',
        'paymentId': 'payment',
        'expectedCustomerId': 'customer',
        'amount': 1.25,
        'method': 'cash',
        'paidAt': '2026-01-01T12:00:00.000Z',
        'expectedActorUid': 'actor',
        'cashierLocalId': 7,
      });
      final intent = FrozenWireIntent(
        payload: payload,
        fingerprint: ExactWireIntentStore.fingerprint(
          'order-payment',
          'actor',
          payload,
        ),
      );
      final receipt = {
        'protocol': 'exact-wire-v2',
        'fingerprint': intent.fingerprint,
      };
      final outcome = {
        'orderId': 'sale',
        'paymentId': 'payment',
        'customerId': 'customer',
        'amount': 1.25,
        'method': 'cash',
        'paidAt': '2026-01-01T12:00:00.000Z',
        'recordedBy': 'actor',
        'cashierLocalId': 7,
        'currency': 'USD',
      };
      bool check(Map<String, dynamic> response) =>
          ExactWireIntentStore.verifyPaymentOutcome(
            intent,
            response,
            actor: 'actor',
            currency: 'USD',
          );
      expect(check({'intentReceipt': receipt}), false);
      expect(check({'intentReceipt': receipt, 'intentOutcome': outcome}), true);
      for (final changed in [
        {'amount': 1.2},
        {'paidAt': '2026-01-01T12:00:01.000Z'},
        {'currency': 'EUR'},
        {'customerId': 'other'},
        {'cashierLocalId': 8},
        {'recordedBy': 'other'},
        {'method': 'card'},
      ]) {
        expect(
          check({
            'intentReceipt': receipt,
            'intentOutcome': {...outcome, ...changed},
          }),
          false,
        );
      }
    },
  );
  test(
    'order fingerprint cannot confirm a changed or absent financial outcome',
    () {
      final order = {
        'shopId': 's',
        'saleDate': '2026-01-01T00:00:00.000Z',
        'currency': 'USD',
        'currencyDecimalPlaces': 2,
        'subtotal': 10.0,
        'discountAmount': 0.0,
        'tax': 0.0,
        'exchangeRate': 1.0,
        'totalAmount': 10.0,
        'paidAmount': 3.0,
        'dueAmount': 7.0,
        'status': 'partially_paid',
        'items': [
          {
            'productId': 'p',
            'quantity': 1.0,
            'unitPrice': 10.0,
            'discount': 0.0,
            'total': 10.0,
            'cost': 2.0,
          },
        ],
        'tenderBreakdown': [],
        'payments': [
          {
            'id': 'p1',
            'amount': 3.0,
            'method': 'cash',
            'paidAt': '2026-01-01T00:00:00.000Z',
            'cashierLocalId': 1,
          },
        ],
      };
      final payload = jsonEncode({
        'expectedActorUid': 'actor',
        'orderId': 'o',
        'initialPaymentId': null,
        'initialPaidAmount': 0.0,
        'order': order,
      });
      final intent = FrozenWireIntent(
        payload: payload,
        fingerprint: ExactWireIntentStore.fingerprint(
          'order-create',
          'actor',
          payload,
        ),
      );
      final receipt = {
        'protocol': 'exact-wire-v2',
        'fingerprint': intent.fingerprint,
      };
      final outcome = {
        'orderId': 'o',
        'shopId': 's',
        'createdBy': 'actor',
        'loyaltyRedeemed': false,
        'saleDate': '2026-01-01T00:00:00.000Z',
        'currency': 'USD',
        'currencyDecimalPlaces': 2,
        'subtotal': 10.0,
        'discountAmount': 0.0,
        'tax': 0.0,
        'exchangeRate': 1.0,
        'serviceCharge': 0.0,
        'deliveryFee': 0.0,
        'serviceChargePercent': 0.0,
        'totalAmount': 10.0,
        'paidAmount': 3.0,
        'dueAmount': 7.0,
        'status': 'partially_paid',
        'fulfillmentStatus': null,
        'initialPaymentId': null,
        'initialPaidAmount': 0.0,
        'items': order['items'],
        'tenders': [],
        'payments': [
          {
            'id': 'p1',
            'amount': 3.0,
            'method': 'cash',
            'paidAt': '2026-01-01T00:00:00.000Z',
            'cashierLocalId': 1,
            'recordedBy': 'actor',
          },
        ],
      };
      bool check(Map<String, dynamic> data) =>
          ExactWireIntentStore.verifyOrderOutcome(intent, data, actor: 'actor');
      expect(check({'intentReceipt': receipt}), false);
      expect(check({'intentReceipt': receipt, 'intentOutcome': outcome}), true);
      for (final change in [
        {'paidAmount': 2.99},
        {'totalAmount': 11},
        {'currencyDecimalPlaces': 0},
        {'payments': []},
        {'items': []},
      ]) {
        expect(
          check({
            'intentReceipt': receipt,
            'intentOutcome': {...outcome, ...change},
          }),
          false,
        );
      }
      final changedPayment = {
        'id': 'p1',
        'amount': 3.0,
        'method': 'cash',
        'paidAt': '2026-01-01T00:01:00.000Z',
        'cashierLocalId': 1,
        'recordedBy': 'actor',
      };
      expect(
        check({
          'intentReceipt': receipt,
          'intentOutcome': {
            ...outcome,
            'payments': [changedPayment],
          },
        }),
        false,
      );
    },
  );
  test('partially populated journal never becomes a new send', () async {
    await db.transaction(
      (tx) => ExactWireIntentStore.enrollNew(
        tx,
        kind: 'order-payment',
        localId: 42,
        actor: 'actor',
        shop: 'shop',
      ),
    );
    await db.update(
      'exact_wire_intents',
      {'fingerprint': 'orphaned'},
      where: 'kind=? AND local_id=?',
      whereArgs: ['order-payment', 42],
    );
    await expectLater(
      db.transaction(
        (tx) => ExactWireIntentStore.freeze(
          tx,
          kind: 'order-payment',
          localId: 42,
          actor: 'actor',
          shop: 'shop',
          request: {'expectedActorUid': 'actor'},
          snapshot: 'state',
        ),
      ),
      throwsStateError,
    );
    expect((await db.query('exact_wire_intents')).single['payload'], isNull);
  });
}
