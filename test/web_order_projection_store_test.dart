import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/core/services/web_order_projection_store.dart';
import 'package:cave_restaurants/core/services/web_order_projection_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Transport implements WebOrderProjectionTransport {
  _Transport(this.call);
  final Future<Map<String, Object?>> Function(Map<String, Object?>) call;
  @override
  Future<Map<String, Object?>> claimAndRecord(Map<String, Object?> input) =>
      call(input);
}

class _Release implements WebOrderReleaseTransport {
  _Release(this.call);
  final Future<Map<String, Object?>> Function(Map<String, Object?>) call;
  @override
  Future<Map<String, Object?>> release(Map<String, Object?> input) =>
      call(input);
}

void main() {
  late Directory root;
  late Database db;
  late WebOrderProjectionStore store;
  WebOrderProjectionRequest request({
    String register = 'r1',
    String actor = 'a1',
    String version = '123:456',
  }) => WebOrderProjectionRequest(
    shopId: 's1',
    orderId: 'o1',
    registerId: register,
    actorUid: actor,
    branchId: 'b1',
    sourceVersion: version,
  );
  Map<String, Object?> ack(WebOrderProjectionRequest req) => {
    ...req.toJson(),
    'state': 'recorded',
    'canFinalize': false,
    'economicOwner': 'shops-original-order',
    'stockAction': 'none',
    'paymentAction': 'none',
    'bookkeepingAction': 'none',
    'order': <String, Object?>{
      'items': [
        {
          'productId': 'p1',
          'quantity': 2,
          'total': 10,
          'stockDeducted': true,
          'productName': 'Synthetic',
        },
      ],
      'subtotal': 10,
      'discountAmount': 0,
      'tax': 0,
      'serviceCharge': 0,
      'deliveryFee': 0,
      'totalAmount': 10,
      'paidAmount': 3,
      'dueAmount': 7,
      'currency': 'USD',
      'currencyDecimalPlaces': 2,
      'status': 'partially_paid',
      'invoiceId': 'original-invoice',
      'stockInventoryMode': 'global',
      'branchId': null,
    },
  };
  setUp(() async {
    sqfliteFfiInit();
    root = await Directory.systemTemp.createTemp('web_projection_');
    db = await databaseFactoryFfi.openDatabase('${root.path}/test.db');
    store = WebOrderProjectionStore(db);
    await db.execute(
      'CREATE TABLE orders (id TEXT PRIMARY KEY, total REAL, due REAL, sync_status TEXT)',
    );
    await db.execute('CREATE TABLE products (id TEXT PRIMARY KEY, stock REAL)');
    await db.insert('orders', {
      'id': 'o1',
      'total': 8,
      'due': 4,
      'sync_status': 'pending',
    });
    await db.insert('products', {'id': 'p1', 'stock': 8});
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  test('release intent blocks late ack and retains original history', () async {
    final req = request();
    await store.prepare(req);
    await store.recordAcknowledgement(req, ack(req));
    await store.prepareRelease(req);
    expect(await store.releaseState(req), 'pending');
    await expectLater(store.prepare(req), throwsStateError);
    await expectLater(
      store.recordAcknowledgement(req, ack(req)),
      throwsStateError,
    );
    expect(await store.load(req.receiptId), isNotNull);
    await db.close();
    db = await databaseFactoryFfi.openDatabase('${root.path}/test.db');
    store = WebOrderProjectionStore(db);
    expect(await store.releaseState(req), 'pending');
    await expectLater(
      store.recordAcknowledgement(req, ack(req)),
      throwsStateError,
    );
    expect((await db.query('orders')).single['sync_status'], 'pending');
    expect((await db.query('orders')).single['due'], 4);
    expect((await db.query('products')).single['stock'], 8);
  });
  test(
    'backend release fixture replays and rejects forged tombstone',
    () async {
      final req = WebOrderProjectionRequest(
        shopId: 'shop',
        orderId: 'order',
        registerId: 'till',
        branchId: 'main',
        actorUid: 'owner',
        sourceVersion: '1:2',
      );
      final fixture =
          jsonDecode(
                File(
                  'test/fixtures/pos-order-release-v1.json',
                ).readAsStringSync(),
              )
              as Map;
      final release = Map<String, Object?>.from(fixture['receipt'] as Map);
      await store.prepare(req);
      await store.prepareRelease(req);
      await Future.wait([
        store.recordRelease(req, release),
        store.recordRelease(req, release),
      ]);
      expect(await store.releaseState(req), 'released');
      await expectLater(store.prepare(req), throwsStateError);
      expect((await db.query('web_order_projection_requests')).length, 1);
      await expectLater(
        store.recordRelease(req, {...release, 'canFinalize': true}),
        throwsStateError,
      );
      await expectLater(
        store.recordRelease(req, {...release, 'economicOwner': 'pos'}),
        throwsStateError,
      );
    },
  );
  test('lost release response remains pending until exact retry', () async {
    final req = request();
    await store.prepare(req);
    final client = WebOrderProjectionClient(
      store: store,
      transport: _Transport((_) async => throw StateError('Never claim')),
      isCurrentContext: (_) async => true,
    );
    await expectLater(
      client.release(
        req,
        _Release((_) async {
          expect(await store.releaseState(req), 'pending');
          throw StateError('Lost response');
        }),
      ),
      throwsStateError,
    );
    await expectLater(client.record(req), throwsStateError);
    await client.release(
      req,
      _Release(
        (_) async => {
          'replay': true,
          'receipt': <String, Object?>{
            'protocol': 'cave-restaurants-web-order-release-v1',
            'state': 'released',
            'canFinalize': false,
            'deferredEventsRequireReview': true,
            'key': req.receiptId,
            ...req.toServerInput(),
            'actorUid': req.actorUid,
          },
        },
      ),
    );
    expect(await store.releaseState(req), 'released');
  });
  test('unprepared and wrong actor cannot request release', () async {
    final req = request();
    await expectLater(store.prepareRelease(req), throwsStateError);
    await store.prepare(req);
    await expectLater(
      store.prepareRelease(request(actor: 'other')),
      throwsStateError,
    );
    expect(await store.releaseState(req), isNull);
  });
  test(
    'client sends only server fields and persists request across lost response',
    () async {
      final req = request();
      var attempts = 0;
      final client = WebOrderProjectionClient(
        store: store,
        isCurrentContext: (_) async => true,
        transport: _Transport((input) async {
          expect(input.keys.toSet(), {
            'shopId',
            'orderId',
            'registerId',
            'branchId',
            'sourceVersion',
          });
          if (attempts++ == 0) {
            throw const SocketException('synthetic lost response');
          }
          return {'receipt': ack(req), 'replay': true};
        }),
      );
      await expectLater(client.record(req), throwsA(isA<SocketException>()));
      expect(await store.load(req.receiptId), isNull);
      final recovered = await store.recoverPrepared(
        shopId: 's1',
        orderId: 'o1',
        registerId: 'r1',
        actorUid: 'a1',
        branchId: 'b1',
      );
      expect((await client.record(recovered!)).receiptId, req.receiptId);
      expect(attempts, 2);
    },
  );

  test(
    'client does not persist response after account or shop changes',
    () async {
      final req = request();
      var current = true;
      final client = WebOrderProjectionClient(
        store: store,
        isCurrentContext: (_) async => current,
        transport: _Transport((_) async {
          current = false;
          return {'receipt': ack(req), 'replay': false};
        }),
      );
      await expectLater(client.record(req), throwsStateError);
      expect(await store.load(req.receiptId), isNull);
      await expectLater(
        store.recoverPrepared(
          shopId: 's1',
          orderId: 'o1',
          registerId: 'r1',
          actorUid: 'other',
          branchId: 'b1',
        ),
        throwsStateError,
      );
    },
  );

  test(
    'client refuses malformed server wrapper without storing a receipt',
    () async {
      final req = request();
      final client = WebOrderProjectionClient(
        store: store,
        isCurrentContext: (_) async => true,
        transport: _Transport((_) async => {'receipt': ack(req)}),
      );
      await expectLater(client.record(req), throwsStateError);
      expect(await store.load(req.receiptId), isNull);
    },
  );

  test(
    'scoped receipt reads reject another actor and source revision',
    () async {
      final req = request();
      await store.prepare(req);
      await store.recordAcknowledgement(req, ack(req));
      var authorized = true;
      final client = WebOrderProjectionClient(
        store: store,
        transport: _Transport(
          (_) async => throw StateError('No network expected'),
        ),
        isCurrentContext: (_) async => authorized,
      );
      expect((await client.loadSaved(req))?.receiptId, req.receiptId);
      await expectLater(
        client.loadSaved(request(actor: 'other')),
        throwsStateError,
      );
      await expectLater(
        client.loadSaved(request(version: '9:9')),
        throwsStateError,
      );
      authorized = false;
      await expectLater(client.loadSaved(req), throwsStateError);
    },
  );

  test(
    'fractional weighted line totals remain raw with server aggregate',
    () async {
      final req = request();
      final payload = ack(req);
      final order = payload['order'] as Map<String, Object?>;
      order['items'] = [
        {
          'productId': 'p1',
          'productName': 'Weighted A',
          'quantity': 0.1,
          'total': 0.335,
          'stockDeducted': true,
        },
        {
          'productId': 'p2',
          'productName': 'Weighted B',
          'quantity': 0.1,
          'total': 0.335,
          'stockDeducted': true,
        },
      ];
      order['subtotal'] = 0.67;
      order['totalAmount'] = 0.67;
      order['paidAmount'] = 0;
      order['dueAmount'] = 0.67;
      order['status'] = 'unpaid';
      await store.prepare(req);
      final saved = await store.recordAcknowledgement(req, payload);
      final decoded = jsonDecode(saved.acknowledgementJson);
      expect(decoded['order']['items'][0]['total'], 0.335);
      expect(decoded['order']['totalAmount'], 0.67);
    },
  );

  test('precision outside backend zero to four is rejected', () async {
    final req = request();
    final payload = ack(req);
    (payload['order'] as Map<String, Object?>)['currencyDecimalPlaces'] = 5;
    await store.prepare(req);
    await expectLater(
      store.recordAcknowledgement(req, payload),
      throwsStateError,
    );
  });

  test('exact Shops-generated protocol fixture is interoperable', () async {
    final fixture =
        jsonDecode(
              File(
                'test/fixtures/pos-order-projection-v1.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final req = WebOrderProjectionRequest(
      shopId: 'shop',
      orderId: 'order',
      registerId: 'till',
      actorUid: 'owner',
      branchId: 'main',
      sourceVersion: '1:2',
    );
    await store.prepare(req);
    final receipt = await store.recordAcknowledgement(
      req,
      Map<String, Object?>.from(fixture['receipt'] as Map),
    );
    expect(receipt.receiptId, fixture['receipt']['receiptId']);
    expect(receipt.canFinalize, isFalse);
    expect(jsonDecode(receipt.acknowledgementJson), fixture['receipt']);
  });
  test(
    'global source may retain its enrolled branch, never another branch',
    () async {
      final req = request();
      await store.prepare(req);
      final value = ack(req);
      (value['order'] as Map)['branchId'] = req.branchId;
      await store.recordAcknowledgement(req, value);
      final wrong = ack(req);
      (wrong['order'] as Map)['branchId'] = 'other';
      await expectLater(
        store.recordAcknowledgement(req, wrong),
        throwsStateError,
      );
    },
  );

  test('projection never alters same-ID pending sale, debt or stock', () async {
    final req = request();
    final orders = await db.query('orders'),
        products = await db.query('products');
    await store.prepare(req);
    final receipt = await store.recordAcknowledgement(req, ack(req));
    expect(receipt.canFinalize, isFalse);
    expect(await db.query('orders'), orders);
    expect(await db.query('products'), products);
    expect(
      jsonDecode(receipt.acknowledgementJson)['order']['invoiceId'],
      'original-invoice',
    );
  });
  test('concurrent retries record one immutable projection', () async {
    final req = request();
    await Future.wait(List.generate(6, (_) => store.prepare(req)));
    final results = await Future.wait(
      List.generate(6, (_) => store.recordAcknowledgement(req, ack(req))),
    );
    expect(results.map((r) => r.receiptId).toSet(), hasLength(1));
    expect(await db.query('web_order_receipt_projections'), hasLength(1));
  });
  test(
    'lost response and restart retry recover the same acknowledgement',
    () async {
      final req = request();
      await store.prepare(
        req,
      ); // Server may have committed; local response lost.
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${root.path}/test.db');
      store = WebOrderProjectionStore(db);
      await store.prepare(req);
      await store.recordAcknowledgement(req, ack(req));
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${root.path}/test.db');
      store = WebOrderProjectionStore(db);
      final restored = await store.load(req.receiptId);
      expect(restored, isNotNull);
      expect(
        (await store.recordAcknowledgement(req, ack(req))).acknowledgementJson,
        restored!.acknowledgementJson,
      );
    },
  );
  test(
    'another register/account or changed source cannot replace pending context',
    () async {
      await store.prepare(request());
      for (final other in [
        request(register: 'r2'),
        request(actor: 'a2'),
        request(version: '124:0'),
      ]) {
        await expectLater(store.prepare(other), throwsStateError);
        await expectLater(
          store.recordAcknowledgement(other, ack(other)),
          throwsStateError,
        );
      }
      expect(await store.load(request().receiptId), isNull);
    },
  );
  test('scope, protocol and economic action mismatches never record', () async {
    final req = request();
    await store.prepare(req);
    for (final change in <Map<String, Object?>>[
      {'protocol': 'cave-restaurants-web-order-projection-v2'},
      {'receiptId': 'wrong'},
      {'shopId': 'other'},
      {'orderId': 'other'},
      {'branchId': 'other'},
      {'registerId': 'other'},
      {'actorUid': 'other'},
      {'sourceVersion': '124:0'},
      {'canFinalize': true},
      {'stockAction': 'deduct'},
      {'paymentAction': 'collect'},
      {'bookkeepingAction': 'sale'},
      {'economicOwner': 'pos'},
      {'state': 'pending'},
    ]) {
      await expectLater(
        store.recordAcknowledgement(req, {...ack(req), ...change}),
        throwsStateError,
      );
    }
    expect(await store.load(req.receiptId), isNull);
  });
  test(
    'record requires prepare and immutable acknowledgement survives conflict',
    () async {
      final req = request();
      await expectLater(
        store.recordAcknowledgement(req, ack(req)),
        throwsStateError,
      );
      await store.prepare(req);
      final first = await store.recordAcknowledgement(req, ack(req));
      final changed = ack(req);
      (changed['order'] as Map)['invoiceId'] = 'changed';
      await expectLater(
        store.recordAcknowledgement(req, changed),
        throwsStateError,
      );
      expect(
        (await store.load(req.receiptId))!.acknowledgementJson,
        first.acknowledgementJson,
      );
    },
  );
  test('invalid snapshot or branch mode does not create projection', () async {
    final req = request();
    await store.prepare(req);
    for (final changes in <Map<String, Object?>>[
      {'invoiceId': []},
      {'status': null},
      {'status': 'cancelled'},
      {'totalAmount': double.nan},
      {'paidAmount': -1},
      {'currencyDecimalPlaces': 2.5},
      {'stockInventoryMode': 'branch', 'branchId': 'other'},
      {'items': []},
    ]) {
      final value = ack(req);
      (value['order'] as Map).addAll(changes);
      await expectLater(
        store.recordAcknowledgement(req, value),
        throwsStateError,
      );
    }
    expect(await store.load(req.receiptId), isNull);
  });
}
