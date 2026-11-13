import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/exact_wire_intent.dart';
import 'package:cave_restaurants/core/services/secret_store.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Map<String, dynamic> syntheticOrderOutcome(Map data) {
  final order = data['order'] as Map;
  return {
    'orderId': data['orderId'],
    'shopId': order['shopId'],
    for (final key in [
      'invoiceId',
      'customerId',
      'customerName',
      'customerPhone',
      'branchId',
      'branchName',
      'tableNumber',
      'orderType',
      'notes',
      'reviewToken',
      'source',
    ])
      key: order[key],
    'createdBy': data['expectedActorUid'],
    'loyaltyRedeemed': order['loyaltyRedeemed'] ?? false,
    'saleDate': order['saleDate'],
    'currency': order['currency'],
    'currencyDecimalPlaces': order['currencyDecimalPlaces'],
    'subtotal': order['subtotal'],
    'discountAmount': order['discountAmount'],
    'tax': order['tax'],
    'serviceCharge': order['serviceCharge'] ?? 0,
    'deliveryFee': order['deliveryFee'] ?? 0,
    'serviceChargePercent': order['serviceChargePercent'] ?? 0,
    'exchangeRate': order['exchangeRate'],
    'totalAmount': order['totalAmount'],
    'paidAmount': order['paidAmount'],
    'dueAmount': order['dueAmount'],
    'status': order['status'],
    'fulfillmentStatus': order['fulfillmentStatus'],
    'initialPaymentId': data['initialPaymentId'],
    'initialPaidAmount': data['initialPaidAmount'],
    'items': order['items'],
    'tenders': order['tenderBreakdown'],
    'payments': [
      for (final payment in (order['payments'] as List))
        {
          ...Map<String, dynamic>.from(payment as Map),
          'recordedBy': data['expectedActorUid'],
        },
    ],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Map<String, Map<String, Object?>> remote;
  late Set<String> deleted;
  late Map<String, String> receipts;
  late List<Map<String, dynamic>> requests;
  var revision = 0;
  var losePaymentResponse = false;
  var denyCustomer = false;
  final cloud = CloudSyncService();
  Future<void> till(String name) async {
    if (AppDatabase.instance.isOpen) await AppDatabase.instance.close();
    final dir = Directory('${root.path}/$name');
    await dir.create(recursive: true);
    PathProviderPlatform.instance = _Paths(dir.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    await prefs.setString('cloud_sync_shop_id', 'shop');
    await prefs.setString('pos_installation_id', name.padRight(36, name));
    await prefs.setString(
      'cloud_sync_token_expiry',
      DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
    );
    FlutterSecureStorage.setMockInitialValues({
      'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoib3duZXIifQ.s',
    });
  }

  Map<String, Object?> sale({String status = 'unpaid', double paid = 0}) => {
    'shopId': 'shop',
    'customerId': 'customer',
    'source': 'pos',
    'invoiceId': 'SAME-LABEL',
    'subtotal': 10.0,
    'totalAmount': 10.0,
    'paidAmount': paid,
    'dueAmount': 10 - paid,
    'currency': 'USD',
    'currencyDecimalPlaces': 2,
    'status': status,
    'paymentMethod': 'cash',
    'createdAt': DateTime.utc(2026, 1, 1),
    'updatedAt': DateTime.utc(2026, 1, 1, 0, 0, revision++),
    'payments': <Object>[],
    'items': [
      {
        'productId': 'product',
        'productName': 'Original',
        'quantity': 0.5,
        'unitPrice': 20.0,
        'discount': 0.0,
        'total': 10.0,
        'cost': 2.0,
        'note': 'Keep note',
      },
    ],
    'tenderBreakdown': [
      {
        'kind': 'received',
        'currency': 'USD',
        'amount': paid,
        'amountInBase': paid,
      },
    ],
    'createdBy': 'remote-owner',
  };
  Future<http.Response> server(http.Request req) async {
    if (req.url.path.endsWith(':runQuery')) {
      final query = (jsonDecode(req.body) as Map)['structuredQuery'] as Map;
      final collection = (query['from'] as List).first['collectionId'];
      final records =
          collection == 'deletedOrders'
              ? {
                for (final id in deleted)
                  id: <String, Object?>{'shopId': 'shop'},
              }
              : collection == 'orders'
              ? remote
              : <String, Map<String, Object?>>{};
      return http.Response(
        jsonEncode([
          for (final e in records.entries)
            {
              'document': {
                'name':
                    'projects/test/databases/(default)/documents/$collection/${e.key}',
                if (collection == 'orders')
                  'updateTime': '1970-01-01T00:16:40.000000050Z',
                'fields': encodeFirestoreFields(e.value),
              },
            },
        ]),
        200,
      );
    }
    if (req.method == 'GET') {
      final id = req.url.pathSegments.last;
      if (req.url.path.contains('/deletedOrders/')) {
        return deleted.contains(id)
            ? http.Response(
              jsonEncode({
                'fields': encodeFirestoreFields({'shopId': 'shop'}),
              }),
              200,
            )
            : http.Response('{}', 404);
      }
      return remote.containsKey(id)
          ? http.Response(
            jsonEncode({'fields': encodeFirestoreFields(remote[id]!)}),
            200,
          )
          : http.Response('{}', 404);
    }
    final envelope = Map<String, dynamic>.from(
      (jsonDecode(req.body) as Map)['data'] as Map? ?? {},
    );
    final wire = envelope['idempotencyProtocol'] == 'exact-wire-v2';
    final payload = wire ? envelope['payload'] as String : '';
    final data =
        wire ? Map<String, dynamic>.from(jsonDecode(payload) as Map) : envelope;
    final kind =
        req.url.path.endsWith('createCapacityOrder')
            ? 'order-create'
            : 'order-payment';
    final hash =
        wire
            ? ExactWireIntentStore.fingerprint(
              kind,
              data['expectedActorUid'] as String,
              payload,
            )
            : '';
    final receiptKey =
        kind == 'order-create'
            ? '${data['orderId']}'
            : '${data['orderId']}/${data['paymentId']}';
    requests.add({'function': req.url.pathSegments.last, ...data});
    if (req.url.path.endsWith('mutateCatalogRecord')) {
      return http.Response(
        jsonEncode(
          denyCustomer
              ? {
                'error': {'message': 'CATALOG_LIMIT_REACHED'},
              }
              : {
                'result': {'id': data['id']},
              },
        ),
        denyCustomer ? 400 : 200,
      );
    }
    if (req.url.path.endsWith('createCapacityOrder')) {
      expect(data['clientProtocol'], 'canonical-bookkeeping-v1');
      if (remote.containsKey(data['orderId']) && receipts[receiptKey] != hash) {
        return http.Response(
          jsonEncode({
            'error': {'message': 'EXACT_INTENT_RECONCILIATION_REQUIRED'},
          }),
          400,
        );
      }
      receipts[receiptKey] = hash;
      remote.putIfAbsent(data['orderId'], () {
        final order = Map<String, Object?>.from(data['order'] as Map);
        order['payments'] = [
          for (final p in (order['payments'] as List? ?? []))
            {
              ...Map<String, Object?>.from(p as Map),
              'recordedBy': data['expectedActorUid'],
            },
        ];
        return order;
      });
      return http.Response(
        jsonEncode({
          'result': {
            'created': true,
            'intentCurrentChanged': [
              'paidAmount',
              'dueAmount',
              'status',
              'fulfillmentStatus',
              'notes',
              'customerId',
            ].any(
              (key) =>
                  remote[data['orderId']]![key] != (data['order'] as Map)[key],
            ),
            'intentReceipt': {'protocol': 'exact-wire-v2', 'fingerprint': hash},
            'intentCurrentRevision': {'seconds': 1000, 'nanos': 50},
            'intentOutcome': syntheticOrderOutcome(data),
          },
        }),
        200,
      );
    }
    if (req.url.path.endsWith('recordOrderPayment')) {
      expect(data['rejectOverpayment'], true);
      final order = remote[data['orderId']]!;
      final history = order['payments'] as List;
      if (history.any((p) => (p as Map)['id'] == data['paymentId']) &&
          receipts[receiptKey] != hash) {
        return http.Response(
          jsonEncode({
            'error': {'message': 'EXACT_INTENT_RECONCILIATION_REQUIRED'},
          }),
          400,
        );
      }
      if (!history.any((p) => (p as Map)['id'] == data['paymentId'])) {
        if ([
              'cancelled',
              'refunded',
              'voided',
              'void',
            ].contains(order['status']) ||
            (data['amount'] as num) > (order['dueAmount'] as num)) {
          return http.Response(
            jsonEncode({
              'error': {'message': 'ORDER_PAYMENT_CONFLICT'},
            }),
            400,
          );
        }
        receipts[receiptKey] = hash;
        history.add({
          'id': data['paymentId'],
          'amount': data['amount'],
          'method': data['method'],
          'recordedBy': data['expectedActorUid'],
        });
        order['paidAmount'] =
            (order['paidAmount'] as num) + (data['amount'] as num);
        order['dueAmount'] = 10 - (order['paidAmount'] as num);
        order['status'] = order['dueAmount'] == 0 ? 'paid' : 'partially_paid';
        order['updatedAt'] = DateTime.utc(2026, 1, 1, 0, 0, revision++);
      }
      if (losePaymentResponse) {
        losePaymentResponse = false;
        throw http.ClientException('synthetic lost response');
      }
      return http.Response(
        jsonEncode({
          'result': {
            'recorded': true,
            'intentReceipt': {'protocol': 'exact-wire-v2', 'fingerprint': hash},
            'intentOutcome': {
              'orderId': data['orderId'],
              'paymentId': data['paymentId'],
              'customerId': data['expectedCustomerId'],
              'amount': data['amount'],
              'currency': order['currency'],
              'method': data['method'],
              'paidAt': data['paidAt'],
              'recordedBy': data['expectedActorUid'],
              'cashierLocalId': data['cashierLocalId'],
            },
          },
        }),
        200,
      );
    }
    return http.Response('{}', 200);
  }

  Future<CloudSyncResult> pull() =>
      http.runWithClient(cloud.syncOrdersFromCloud, () => MockClient(server));
  setUp(() async {
    root = await Directory.systemTemp.createTemp('cave_two_tills_');
    remote = {};
    deleted = {};
    receipts = {};
    requests = [];
    revision = 0;
    losePaymentResponse = false;
    denyCustomer = false;
    await till('A');
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });
  Future<Map<String, Object?>> order(String id) async =>
      (await AppDatabase.instance.db.query(
        'orders',
        where: 'cloud_id=?',
        whereArgs: [id],
      )).single;
  Future<int> due(int orderId, double amount) =>
      OrderService().recordDuePayment(
        orderId: orderId,
        amount: amount,
        method: 'cash',
        userId: 1,
      );
  Future<bool> push(int orderId, int paymentId) => http.runWithClient(
    () => cloud.pushDuePaymentToCloud(
      orderId: orderId,
      localPaymentId: paymentId,
      amount: 999,
      method: 'ignored',
      userId: 99,
    ),
    () => MockClient(server),
  );

  test(
    'returned-sale rejection holds payment and blocks further collection',
    () async {
      remote['sale'] = sale();
      expect((await pull()).success, true);
      final localId = (await order('sale'))['id'] as int;
      final paymentId = await due(localId, 3);
      final accepted = await http.runWithClient(
        () => cloud.pushDuePaymentToCloud(
          orderId: localId,
          localPaymentId: paymentId,
          amount: 3,
          method: 'cash',
          userId: 1,
        ),
        () => MockClient((request) async {
          if (request.url.path.endsWith('recordOrderPayment')) {
            return http.Response(
              jsonEncode({
                'error': {'message': 'RETURNED_SALE_IMMUTABLE'},
              }),
              400,
            );
          }
          return server(request);
        }),
      );
      expect(accepted, isFalse);
      final db = AppDatabase.instance.db;
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [paymentId],
        )).single['sync_status'],
        'pending',
      );
      expect(
        (await db.query(
          'cloud_order_state',
          where: 'order_id=?',
          whereArgs: [localId],
        )).single['conflict'],
        'ORDER_PAYMENT_CONFLICT',
      );
      final hold =
          (await db.query(
            'cloud_order_refresh_versions',
            where: 'cloud_id=?',
            whereArgs: ['sale'],
          )).single;
      expect(hold['must_refresh'], 1);
      expect(hold['seconds'], isNull);
      await expectLater(due(localId, 1), throwsStateError);
      expect((await pull()).success, isFalse);
      await expectLater(due(localId, 1), throwsStateError);
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [paymentId],
        )).single['sync_status'],
        'pending',
      );
    },
  );

  test(
    'a legacy success without a matching receipt never acknowledges money',
    () async {
      remote['sale'] = sale();
      await pull();
      final localId = (await order('sale'))['id'] as int,
          paymentId = await due(localId, 3);
      final ok = await http.runWithClient(
        () => cloud.pushDuePaymentToCloud(
          orderId: localId,
          localPaymentId: paymentId,
          amount: 3,
          method: 'cash',
          userId: 1,
        ),
        () => MockClient((request) async {
          if (request.url.path.endsWith('recordOrderPayment')) {
            return http.Response(
              jsonEncode({
                'result': {'alreadyRecorded': true},
              }),
              200,
            );
          }
          return server(request);
        }),
      );
      expect(ok, false);
      expect(
        (await AppDatabase.instance.db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [paymentId],
        )).single['sync_status'],
        'pending',
      );
      expect(remote['sale']!['payments'], isEmpty);
      final journal =
          (await AppDatabase.instance.db.query(
            'exact_wire_intents',
            where: 'kind=? AND local_id=?',
            whereArgs: ['order-payment', paymentId],
          )).single;
      expect(journal['payload'], isNotNull);
    },
  );
  test(
    'permission failure during order absence check cannot cause a financial send',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'P403',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      final sale = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final items = await OrderService().getItems(sale.id);
      var writes = 0;
      final result = await http.runWithClient(
        () => cloud.pushOrderToCloud(sale, items),
        () => MockClient((request) async {
          if (request.method == 'GET') return http.Response('{}', 403);
          writes++;
          return http.Response('{}', 200);
        }),
      );
      expect(result.success, false);
      expect(writes, 0);
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [sale.id],
        )).single['sync_status'],
        'pending',
      );
      expect(
        (await db.query(
          'exact_wire_intents',
          where: 'kind=? AND local_id=?',
          whereArgs: ['order-create', sale.id],
        )).single['payload'],
        isNull,
      );
    },
  );
  test(
    'bound legacy pending payment without a journal is never resent or acknowledged by pull',
    () async {
      remote['sale'] = sale();
      await pull();
      final id = (await order('sale'))['id'] as int, payment = await due(id, 3);
      final db = AppDatabase.instance.db;
      final row =
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [payment],
          )).single;
      await db.delete(
        'exact_wire_intents',
        where: 'kind=? AND local_id=?',
        whereArgs: ['order-payment', payment],
      );
      remote['sale'] = {
        ...sale(paid: 3),
        'payments': [
          {
            'id': row['cloud_payment_id'],
            'amount': 3,
            'method': 'cash',
            'recordedBy': 'owner',
          },
        ],
      };
      expect(await push(id, payment), false);
      expect((await pull()).success, false);
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [payment],
        )).single['sync_status'],
        'pending',
      );
      expect(
        requests.where((r) => r['function'] == 'recordOrderPayment'),
        isEmpty,
      );
    },
  );
  test(
    'credential revision change after server commit keeps payment pending until verified retry',
    () async {
      remote['sale'] = sale();
      await pull();
      final id = (await order('sale'))['id'] as int, payment = await due(id, 3);
      final result = await http.runWithClient(
        () => cloud.pushDuePaymentToCloud(
          orderId: id,
          localPaymentId: payment,
          amount: 3,
          method: 'cash',
          userId: 1,
        ),
        () => MockClient((request) async {
          final response = await server(request);
          if (request.url.path.endsWith('recordOrderPayment')) {
            await PreferencesService().setString(
              SecretStore.credentialRevisionKey,
              'changed-revision',
            );
          }
          return response;
        }),
      );
      expect(result, false);
      expect((remote['sale']!['payments'] as List), hasLength(1));
      expect(
        (await AppDatabase.instance.db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [payment],
        )).single['sync_status'],
        'pending',
      );
      expect(await push(id, payment), true);
      expect((remote['sale']!['payments'] as List), hasLength(1));
    },
  );
  test(
    'legacy order success without a receipt never acknowledges local sale',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'P-old',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      final sale = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final items = await OrderService().getItems(sale.id);
      final result = await http.runWithClient(
        () => cloud.pushOrderToCloud(sale, items),
        () => MockClient((request) async {
          if (request.url.path.endsWith('createCapacityOrder')) {
            return http.Response(
              jsonEncode({
                'result': {'created': true},
              }),
              200,
            );
          }
          return server(request);
        }),
      );
      expect(result.success, false);
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [sale.id],
        )).single['sync_status'],
        'pending',
      );
      expect(
        (await db.query(
          'exact_wire_intents',
          where: 'kind=? AND local_id=?',
          whereArgs: ['order-create', sale.id],
        )).single['payload'],
        isNotNull,
      );
    },
  );
  test(
    'lost order response survives another sale of the same SKU and an older snapshot shape',
    () async {
      final db = AppDatabase.instance.db;
      await db.update('shop_profile', {'track_stock': 1}, where: 'id=1');
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'retry-sku',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
        'stock_qty': 10,
      });
      Future<ProductEntity> product() async => ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      Future<OrderEntity> saleOfSameSku() async => OrderService().createOrder(
        items: [CartItem(product: await product(), qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 10,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final first = await saleOfSameSku(),
          items = await OrderService().getItems(first.id);
      final lost = await http.runWithClient(
        () => cloud.pushOrderToCloud(first, items),
        () => MockClient((request) async {
          final result = await server(request);
          if (request.url.path.endsWith('createCapacityOrder')) {
            throw http.ClientException('lost');
          }
          return result;
        }),
      );
      expect(lost.success, false);
      expect(remote.containsKey(first.cloudId), true);
      // Simulate an already-frozen 11b5b84 snapshot and later unrelated updates.
      final row =
          (await db.query(
            'exact_wire_intents',
            where: 'kind=? AND local_id=?',
            whereArgs: ['order-create', first.id],
          )).single;
      final old = Map<String, dynamic>.from(
        jsonDecode(row['snapshot'] as String) as Map,
      )..remove('paymentJournals');
      old['products'] = [
        {'id': productId, 'stock_qty': 9},
      ];
      old['customer'] = [
        {'id': customer},
      ];
      old['shop'] = [];
      old['currencies'] = [];
      await db.update(
        'exact_wire_intents',
        {'snapshot': jsonEncode(old)},
        where: 'kind=? AND local_id=?',
        whereArgs: ['order-create', first.id],
      );
      await saleOfSameSku();
      await db.update(
        'customers',
        {'name': 'Updated name'},
        where: 'id=?',
        whereArgs: [customer],
      );
      await db.update('shop_profile', {
        'name': 'Updated profile',
      }, where: 'id=1');
      final retry = await http.runWithClient(
        () => cloud.pushOrderToCloud(first, items),
        () => MockClient(server),
      );
      expect(retry.success, true);
      expect(remote.keys.where((id) => id == first.cloudId), hasLength(1));
      expect(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single['stock_qty'],
        8,
      );
    },
  );
  test(
    'lost payment A can retry after collecting B without duplicating either',
    () async {
      remote['sale'] = sale();
      await pull();
      final id = (await order('sale'))['id'] as int;
      final a = await due(id, 3);
      losePaymentResponse = true;
      expect(await push(id, a), false);
      final db = AppDatabase.instance.db;
      final journal =
          (await db.query(
            'exact_wire_intents',
            where: 'kind=? AND local_id=?',
            whereArgs: ['order-payment', a],
          )).single;
      final old = Map<String, dynamic>.from(
        jsonDecode(journal['snapshot'] as String) as Map,
      );
      old['order'] =
          (await db.query('orders', where: 'id=?', whereArgs: [id])).single;
      await db.update(
        'exact_wire_intents',
        {'snapshot': jsonEncode(old)},
        where: 'kind=? AND local_id=?',
        whereArgs: ['order-payment', a],
      );
      final b = await due(id, 2);
      expect(await push(id, a), true);
      expect(await push(id, b), true);
      expect((remote['sale']!['payments'] as List), hasLength(2));
      expect(remote['sale']!['paidAmount'], 5);
    },
  );
  test(
    'frozen payment retry tolerates unrelated fulfillment and timestamp changes',
    () async {
      remote['sale'] = sale();
      await pull();
      final id = (await order('sale'))['id'] as int;
      final a = await due(id, 3);
      losePaymentResponse = true;
      expect(await push(id, a), false);
      remote['sale']!['fulfillmentStatus'] = 'preparing';
      expect((await pull()).success, false); // The pull never acknowledges A.
      await AppDatabase.instance.db.update(
        'orders',
        {
          'fulfillment_status': 'preparing',
          'updated_at': '2026-11-06T01:02:03Z',
        },
        where: 'id=?',
        whereArgs: [id],
      );
      expect(await push(id, a), true);
      expect((remote['sale']!['payments'] as List), hasLength(1));
    },
  );
  test(
    'invalid embedded amount or timestamp is held before sending a sale',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'corrupt-wire',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      for (final invalid in [
        {'amount': 3.001},
        {'paid_at': 'not-a-time'},
      ]) {
        final sale = await OrderService().createOrder(
          items: [CartItem(product: product, qty: 1, unitPrice: 10)],
          userId: 1,
          customerId: customer,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 0,
          paymentMethod: 'due',
          currencyCode: 'USD',
          exchangeRate: 1,
        );
        final payment = await due(sale.id, 3);
        await db.update(
          'due_payments',
          invalid,
          where: 'id=?',
          whereArgs: [payment],
        );
        final items = await OrderService().getItems(sale.id);
        final result = await http.runWithClient(
          () => cloud.pushOrderToCloud(sale, items),
          () => MockClient(server),
        );
        expect(result.success, false);
        expect(
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [payment],
          )).single['sync_status'],
          'pending',
        );
        expect(remote.containsKey(sale.cloudId), false);
      }
    },
  );
  test(
    'genuine old frozen payload and old receipt remain held after upgrade',
    () async {
      final old =
          jsonDecode(
                await File('test/fixtures/old_11b_payment.json').readAsString(),
              )
              as Map;
      final receipt =
          jsonDecode(
                await File('test/fixtures/old_a4d_receipt.json').readAsString(),
              )
              as Map;
      expect(old['sourceCommit'], '11b5b84ce222370f1f0cb13877080904df15e7c1');
      expect(
        receipt['sourceCommit'],
        'a4d5a2602a864f9f8cd615b6762ba01882f601cf',
      );
      final saved = Map<String, dynamic>.from(old['snapshot'] as Map),
          journal = Map<String, dynamic>.from(old['journal'] as Map);
      final payment = Map<String, dynamic>.from(saved['payment'] as Map),
          oldOrder = Map<String, dynamic>.from(saved['order'] as Map);
      expect(
        (jsonDecode(journal['payload'] as String) as Map).containsKey(
          'expectedCustomerId',
        ),
        false,
      );
      expect((receipt['response'] as Map).containsKey('intentOutcome'), false);
      final db = AppDatabase.instance.db;
      await db.insert('orders', oldOrder);
      await db.insert('due_payments', payment);
      await db.insert('exact_wire_intents', journal);
      remote['sale'] = {
        ...sale(paid: 3),
        'payments': [
          {
            'id': payment['cloud_payment_id'],
            'amount': 3,
            'method': 'cash',
            'recordedBy': 'owner',
          },
        ],
      };
      var calls = 0;
      final result = await http.runWithClient(
        () => cloud.pushDuePaymentToCloud(
          orderId: oldOrder['id'] as int,
          localPaymentId: payment['id'] as int,
          amount: 3,
          method: 'cash',
          userId: 1,
        ),
        () => MockClient((request) async {
          if (request.url.path.endsWith('recordOrderPayment')) {
            calls++;
            return http.Response(
              jsonEncode({'result': receipt['response']}),
              200,
            );
          }
          return server(request);
        }),
      );
      expect(result, false);
      expect(calls, 1);
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [payment['id']],
        )).single['sync_status'],
        'pending',
      );
      expect(
        (await db.query(
          'exact_wire_intents',
          where: 'kind=? AND local_id=?',
          whereArgs: ['order-payment', payment['id']],
        )).single['payload'],
        journal['payload'],
      );
    },
  );
  test(
    'separate due payment holds on account switch and retries with original actor',
    () async {
      remote['sale'] = sale();
      await pull();
      final orderId = (await order('sale'))['id'] as int,
          paymentId = await due(orderId, 3);
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoiYW5vdGhlciJ9.s',
      });
      expect(await push(orderId, paymentId), false);
      var payment =
          (await AppDatabase.instance.db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [paymentId],
          )).single;
      expect(payment['cloud_actor_uid'], 'owner');
      expect(payment['cloud_shop_id'], 'shop');
      expect(payment['sync_status'], 'pending');
      expect(
        requests.where((r) => r['function'] == 'recordOrderPayment'),
        isEmpty,
      );
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoib3duZXIifQ.s',
      });
      await PreferencesService().setString('cloud_sync_shop_id', 'other-shop');
      expect(await push(orderId, paymentId), false);
      await PreferencesService().setString('cloud_sync_shop_id', 'shop');
      expect(await push(orderId, paymentId), true);
      expect(requests.last['expectedActorUid'], 'owner');
      payment =
          (await AppDatabase.instance.db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [paymentId],
          )).single;
      expect(payment['sync_status'], 'synced');
    },
  );
  test(
    'account switch after due commit leaves the receipt pending for its original actor',
    () async {
      remote['sale'] = sale();
      await pull();
      final orderId = (await order('sale'))['id'] as int,
          paymentId = await due(orderId, 3);
      final first = await http.runWithClient(
        () => cloud.pushDuePaymentToCloud(
          orderId: orderId,
          localPaymentId: paymentId,
          amount: 3,
          method: 'cash',
          userId: 1,
        ),
        () => MockClient((request) async {
          final response = await server(request);
          if (request.url.path.endsWith('recordOrderPayment')) {
            FlutterSecureStorage.setMockInitialValues({
              'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoiYW5vdGhlciJ9.s',
            });
          }
          return response;
        }),
      );
      expect(first, false);
      expect((remote['sale']!['payments'] as List), hasLength(1));
      final db = AppDatabase.instance.db;
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [paymentId],
        )).single['sync_status'],
        'pending',
      );
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoib3duZXIifQ.s',
      });
      expect(await push(orderId, paymentId), true);
      expect((remote['sale']!['payments'] as List), hasLength(1));
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [paymentId],
        )).single['sync_status'],
        'synced',
      );
    },
  );
  test(
    'first order upload holds mixed-actor due payments without changing local money',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'P',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      final order = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoiYW5vdGhlciJ9.s',
      });
      final paymentId = await due(order.id, 3);
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoib3duZXIifQ.s',
      });
      final items = await OrderService().getItems(order.id);
      final result = await http.runWithClient(
        () => cloud.pushOrderToCloud(order, items),
        () => MockClient(server),
      );
      expect(result.success, false);
      expect(result.error, 'ORDER_ACTOR_RECONCILIATION_REQUIRED');
      expect(
        requests.where((r) => r['function'] == 'createCapacityOrder'),
        isEmpty,
      );
      final saved =
          (await db.query(
            'orders',
            where: 'id=?',
            whereArgs: [order.id],
          )).single;
      final payment =
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [paymentId],
          )).single;
      expect(saved['paid_amount'], 3);
      expect(saved['sync_status'], 'pending');
      expect(payment['cloud_actor_uid'], 'another');
      expect(payment['sync_status'], 'pending');
      await db.update(
        'due_payments',
        {'cloud_actor_uid': 'owner'},
        where: 'id=?',
        whereArgs: [paymentId],
      );
      await db.update(
        'orders',
        {'cloud_actor_uid': null},
        where: 'id=?',
        whereArgs: [order.id],
      );
      expect(
        (await http.runWithClient(
          () => cloud.pushOrderToCloud(order, items),
          () => MockClient(server),
        )).success,
        false,
      );
      await db.update(
        'orders',
        {'cloud_actor_uid': 'owner'},
        where: 'id=?',
        whereArgs: [order.id],
      );
      await db.update(
        'due_payments',
        {'cloud_actor_uid': null},
        where: 'id=?',
        whereArgs: [paymentId],
      );
      expect(
        (await http.runWithClient(
          () => cloud.pushOrderToCloud(order, items),
          () => MockClient(server),
        )).success,
        false,
      );
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [paymentId],
        )).single['cloud_actor_uid'],
        isNull,
      );
      expect(
        requests.where((r) => r['function'] == 'createCapacityOrder'),
        isEmpty,
      );
    },
  );
  test(
    'unlinked offline sale and due remain local after later sign-in',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'P',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      FlutterSecureStorage.setMockInitialValues({});
      final order = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final paymentId = await due(order.id, 3);
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoib3duZXIifQ.s',
      });
      final items = await OrderService().getItems(order.id);
      expect(
        (await http.runWithClient(
          () => cloud.pushOrderToCloud(order, items),
          () => MockClient(server),
        )).success,
        false,
      );
      expect(await push(order.id, paymentId), false);
      final saved =
          (await db.query(
            'orders',
            where: 'id=?',
            whereArgs: [order.id],
          )).single;
      final payment =
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [paymentId],
          )).single;
      expect(saved['cloud_actor_uid'], isNull);
      expect(payment['cloud_actor_uid'], isNull);
      expect(saved['paid_amount'], 3);
      expect(saved['sync_status'], 'pending');
      expect(payment['sync_status'], 'pending');
      expect(
        requests.where(
          (r) =>
              r['function'] == 'createCapacityOrder' ||
              r['function'] == 'recordOrderPayment',
        ),
        isEmpty,
      );
    },
  );
  test(
    'unbound legacy due is not acknowledged merely because a matching cloud payment exists',
    () async {
      remote['sale'] = sale();
      await pull();
      final orderId = (await order('sale'))['id'] as int,
          paymentId = await due(orderId, 3);
      final db = AppDatabase.instance.db;
      final row =
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [paymentId],
          )).single;
      await db.update(
        'due_payments',
        {'cloud_actor_uid': null, 'cloud_shop_id': null},
        where: 'id=?',
        whereArgs: [paymentId],
      );
      remote['sale'] = {
        ...sale(paid: 3),
        'payments': [
          {'id': row['cloud_payment_id'], 'amount': 3, 'method': 'cash'},
        ],
      };
      expect((await pull()).success, false);
      final preserved =
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [paymentId],
          )).single;
      expect(preserved['sync_status'], 'pending');
      expect(preserved['cloud_actor_uid'], isNull);
    },
  );
  test(
    'matching amount and ID from a different remote actor cannot acknowledge a due payment',
    () async {
      remote['sale'] = sale();
      await pull();
      final orderId = (await order('sale'))['id'] as int,
          paymentId = await due(orderId, 3);
      final db = AppDatabase.instance.db;
      final row =
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [paymentId],
          )).single;
      remote['sale'] = {
        ...sale(paid: 3),
        'payments': [
          {
            'id': row['cloud_payment_id'],
            'amount': 3,
            'method': 'cash',
            'recordedBy': 'another',
          },
        ],
      };
      expect(await push(orderId, paymentId), false);
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [paymentId],
        )).single['sync_status'],
        'pending',
      );
      expect(
        (await db.query(
          'cloud_order_state',
          where: 'order_id=?',
          whereArgs: [orderId],
        )).single['conflict'],
        'ORDER_PAYMENT_CONFLICT',
      );
    },
  );
  test(
    'account switch after order commit retains pending intent for original actor retry',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'P',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      final order = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final items = await OrderService().getItems(order.id);
      final first = await http.runWithClient(
        () => cloud.pushOrderToCloud(order, items),
        () => MockClient((request) async {
          final response = await server(request);
          if (request.url.path.endsWith('createCapacityOrder')) {
            FlutterSecureStorage.setMockInitialValues({
              'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoiYW5vdGhlciJ9.s',
            });
          }
          return response;
        }),
      );
      expect(first.success, false);
      expect(remote.containsKey(order.cloudId), true);
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [order.id],
        )).single['sync_status'],
        'pending',
      );
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoib3duZXIifQ.s',
      });
      expect(
        (await http.runWithClient(
          () => cloud.pushOrderToCloud(order, items),
          () => MockClient(server),
        )).success,
        true,
      );
      expect(remote.keys.where((key) => key == order.cloudId), hasLength(1));
    },
  );
  test(
    'a due added during upload remains pending while the original order is acknowledged',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'P',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      final order = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final items = await OrderService().getItems(order.id);
      int? paymentId;
      final result = await http.runWithClient(
        () => cloud.pushOrderToCloud(order, items),
        () => MockClient((request) async {
          final response = await server(request);
          if (request.url.path.endsWith('createCapacityOrder')) {
            paymentId = await due(order.id, 3);
          }
          return response;
        }),
      );
      expect(result.success, true);
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [order.id],
        )).single['sync_status'],
        'synced',
      );
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [paymentId],
        )).single['sync_status'],
        'pending',
      );
      expect((remote[order.cloudId]!['payments'] as List), isEmpty);
      expect(await push(order.id, paymentId!), true);
      expect((remote[order.cloudId]!['payments'] as List), hasLength(1));
    },
  );
  for (final scenario in [
    'lost-response',
    'tampered-balance',
    'different-actor',
    'prior-embedded',
  ]) {
    test('post-freeze due handling: $scenario', () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final pid = await db.insert('products', {
        'name': 'Product',
        'sku': 'late-$scenario',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query('products', where: 'id=?', whereArgs: [pid])).single,
      );
      final sale = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      int? original;
      if (scenario == 'prior-embedded') original = await due(sale.id, 2);
      final items = await OrderService().getItems(sale.id);
      int? added;
      final first = await http.runWithClient(
        () => cloud.pushOrderToCloud(sale, items),
        () => MockClient((request) async {
          final response = await server(request);
          if (request.url.path.endsWith('createCapacityOrder')) {
            added = await due(sale.id, 3);
            if (scenario == 'tampered-balance') {
              await db.update(
                'orders',
                {'paid_amount': 9},
                where: 'id=?',
                whereArgs: [sale.id],
              );
            }
            if (scenario == 'different-actor') {
              await db.update(
                'due_payments',
                {'cloud_actor_uid': 'other'},
                where: 'id=?',
                whereArgs: [added],
              );
              await db.update(
                'exact_wire_intents',
                {'actor_uid': 'other'},
                where: 'kind=? AND local_id=?',
                whereArgs: ['order-payment', added],
              );
            }
            if (scenario == 'lost-response') {
              throw http.ClientException('lost original order response');
            }
          }
          return response;
        }),
      );
      expect(first.success, false);
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [sale.id],
        )).single['sync_status'],
        'pending',
      );
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [added],
        )).single['sync_status'],
        'pending',
      );
      if (scenario == 'lost-response') {
        final retry = await http.runWithClient(
          () => cloud.pushOrderToCloud(sale, items),
          () => MockClient(server),
        );
        expect(retry.success, true);
        expect(
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [added],
          )).single['sync_status'],
          'pending',
        );
        expect(await push(sale.id, added!), true);
        expect((remote[sale.cloudId]!['payments'] as List), hasLength(1));
      } else if (original != null) {
        expect(
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [original],
          )).single['sync_status'],
          'pending',
        );
      }
    });
  }
  test(
    'older order response without changed-state evidence stays pending',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final pid = await db.insert('products', {
        'name': 'Product',
        'sku': 'no-change-flag',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query('products', where: 'id=?', whereArgs: [pid])).single,
      );
      final sale = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final items = await OrderService().getItems(sale.id);
      final first = await http.runWithClient(
        () => cloud.pushOrderToCloud(sale, items),
        () => MockClient((request) async {
          final response = await server(request);
          if (request.url.path.endsWith('createCapacityOrder')) {
            final body = jsonDecode(response.body) as Map;
            (body['result'] as Map).remove('intentCurrentChanged');
            return http.Response(jsonEncode(body), 200);
          }
          return response;
        }),
      );
      expect(first.success, false);
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [sale.id],
        )).single['sync_status'],
        'pending',
      );
      final retry = await http.runWithClient(
        () => cloud.pushOrderToCloud(sale, items),
        () => MockClient(server),
      );
      expect(retry.success, true);
    },
  );
  test(
    'later remote payment acknowledges original but blocks new dues until refreshed',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final pid = await db.insert('products', {
        'name': 'Product',
        'sku': 'remote-after',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query('products', where: 'id=?', whereArgs: [pid])).single,
      );
      final sale = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final items = await OrderService().getItems(sale.id);
      final first = await http.runWithClient(
        () => cloud.pushOrderToCloud(sale, items),
        () => MockClient((request) async {
          final response = await server(request);
          if (request.url.path.endsWith('createCapacityOrder')) {
            throw http.ClientException('lost');
          }
          return response;
        }),
      );
      expect(first.success, false);
      final captured = Completer<http.Response>();
      final release = Completer<void>();
      final delayedPull = http.runWithClient(
        () => cloud.syncOrdersFromCloud(),
        () => MockClient((request) async {
          final response = await server(request);
          if (request.url.path.endsWith(':runQuery') &&
              ((jsonDecode(request.body) as Map)['structuredQuery']['from']
                          as List)
                      .first['collectionId'] ==
                  'orders') {
            final body = jsonDecode(response.body) as List;
            for (final row in body) {
              row['document']['updateTime'] = '1970-01-01T00:16:40.000000049Z';
            }
            final stale = http.Response(jsonEncode(body), 200);
            captured.complete(stale);
            await release.future;
            return stale;
          }
          return response;
        }),
      );
      final staleResponse = await captured.future;
      remote[sale.cloudId]!['payments'] = [
        {
          'id': 'other-till-payment',
          'amount': 3.0,
          'method': 'cash',
          'recordedBy': 'owner',
        },
      ];
      remote[sale.cloudId]!['paidAmount'] = 3.0;
      remote[sale.cloudId]!['dueAmount'] = 7.0;
      remote[sale.cloudId]!['status'] = 'partially_paid';
      remote[sale.cloudId]!['updatedAt'] = DateTime.utc(2026, 11, 6, 23, 50);
      await db.insert('cloud_order_refresh_versions', {
        'cloud_id': sale.cloudId,
        'seconds': null,
        'nanos': null,
        'must_refresh': 1,
      });
      final heldRetry = await http.runWithClient(
        () => cloud.pushOrderToCloud(sale, items),
        () => MockClient(server),
      );
      expect(heldRetry.success, false);
      expect(
        (await db.query(
          'cloud_order_refresh_versions',
          where: 'cloud_id=?',
          whereArgs: [sale.cloudId],
        )).single['seconds'],
        isNull,
      );
      // Reset this disposable fixture to exercise the separate revision race.
      await db.delete(
        'cloud_order_refresh_versions',
        where: 'cloud_id=?',
        whereArgs: [sale.cloudId],
      );
      final bothReturned = Completer<void>();
      final allowHigh = Completer<void>();
      final allowLow = Completer<void>();
      var acknowledgements = 0;
      Future<CloudSyncResult> retryAt(int nanos, Completer<void> gate) =>
          http.runWithClient(
            () => cloud.pushOrderToCloud(sale, items),
            () => MockClient((request) async {
              final response = await server(request);
              if (request.url.path.endsWith('createCapacityOrder')) {
                final body = jsonDecode(response.body) as Map;
                body['result']['intentCurrentRevision'] = {
                  'seconds': 1000,
                  'nanos': nanos,
                };
                if (++acknowledgements == 2) bothReturned.complete();
                await gate.future;
                return http.Response(jsonEncode(body), 200);
              }
              return response;
            }),
          );
      final high = retryAt(51, allowHigh);
      final low = retryAt(50, allowLow);
      await bothReturned.future;
      allowHigh.complete();
      final retry = await high;
      allowLow.complete();
      await low;
      expect(retry.success, true);
      expect(
        (await db.query(
          'cloud_order_refresh_versions',
          where: 'cloud_id=?',
          whereArgs: [sale.cloudId],
        )).single['nanos'],
        51,
      );
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [sale.id],
        )).single['sync_status'],
        'synced',
      );
      expect(
        (await db.query(
          'cloud_order_state',
          where: 'order_id=?',
          whereArgs: [sale.id],
        )).single['conflict'],
        'ORDER_RECONCILIATION_REQUIRED',
      );
      await expectLater(due(sale.id, 1), throwsStateError);
      release.complete();
      expect((await delayedPull).success, false);
      expect(
        (await db.query(
          'cloud_order_state',
          where: 'order_id=?',
          whereArgs: [sale.id],
        )).single['conflict'],
        'ORDER_RECONCILIATION_REQUIRED',
      );
      await expectLater(due(sale.id, 1), throwsStateError);
      // An application timestamp can move backwards even when the actual
      // Firestore document revision advances.
      await db.update(
        'cloud_order_state',
        {'remote_updated_at': '2099-01-01T00:00:00Z'},
        where: 'order_id=?',
        whereArgs: [sale.id],
      );
      final newerPull = await http.runWithClient(
        () => cloud.syncOrdersFromCloud(),
        () => MockClient((request) async {
          final response = await server(request);
          if (request.url.path.endsWith(':runQuery') &&
              ((jsonDecode(request.body) as Map)['structuredQuery']['from']
                          as List)
                      .first['collectionId'] ==
                  'orders') {
            final body = jsonDecode(response.body) as List;
            for (final row in body) {
              row['document']['updateTime'] = '1970-01-01T00:16:40.000000051Z';
            }
            return http.Response(jsonEncode(body), 200);
          }
          return response;
        }),
      );
      expect(newerPull.success, true);
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [sale.id],
        )).single['due_amount'],
        7,
      );
      expect(
        (await db.query(
          'cloud_order_state',
          where: 'order_id=?',
          whereArgs: [sale.id],
        )).single['conflict'],
        isNull,
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final body50 = jsonDecode(staleResponse.body) as List;
      for (final row in body50) {
        row['document']['updateTime'] = '1970-01-01T00:16:40.000000050Z';
      }
      final staleAfterRestart = http.Response(jsonEncode(body50), 200);
      final staleAgain = await http.runWithClient(
        () => cloud.syncOrdersFromCloud(),
        () => MockClient((request) async {
          if (request.url.path.endsWith(':runQuery') &&
              ((jsonDecode(request.body) as Map)['structuredQuery']['from']
                          as List)
                      .first['collectionId'] ==
                  'orders') {
            return staleAfterRestart;
          }
          return server(request);
        }),
      );
      expect(staleAgain.success, false);
      expect(
        (await AppDatabase.instance.db.query(
          'orders',
          where: 'id=?',
          whereArgs: [sale.id],
        )).single['due_amount'],
        7,
      );
    },
  );
  test(
    'cloud deletion tombstone retains the pending local order for reconciliation',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'P',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      final order = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 10)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      deleted.add(order.cloudId!);
      final items = await OrderService().getItems(order.id);
      final result = await http.runWithClient(
        () => cloud.pushOrderToCloud(order, items),
        () => MockClient(server),
      );
      expect(result.success, false);
      expect(result.error, 'ORDER_DELETED_RECONCILIATION_REQUIRED');
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [order.id],
        )).single['sync_status'],
        'pending',
      );
      expect(
        requests.where((r) => r['function'] == 'createCapacityOrder'),
        isEmpty,
      );
    },
  );

  test(
    'two tills sharing invoice labels import distinct immutable receipts exactly once',
    () async {
      remote = {'sale-A': sale(paid: 2), 'sale-B': sale(paid: 3)};
      for (final name in ['A', 'B', 'A']) {
        await till(name);
        expect((await pull()).success, true);
        expect((await pull()).success, true);
        final db = AppDatabase.instance.db;
        final rows = await db.query('orders');
        expect(rows, hasLength(2));
        expect(rows.map((r) => r['receipt_number']).toSet(), hasLength(2));
        expect(
          rows.map((r) => OrderEntity.fromMap(r).receiptNumber),
          everyElement('SAME-LABEL'),
        );
        expect(await db.query('order_items'), isEmpty);
        for (final row in rows) {
          expect(await OrderService().getItems(row['id'] as int), hasLength(1));
        }
        expect(await db.query('order_tenders'), hasLength(2));
        expect(
          (await OrderService().getItems(rows.first['id'] as int)).single.note,
          'Keep note',
        );
        expect(rows.map((r) => r['currency_decimal_places']), everyElement(2));
      }
    },
  );
  test(
    'two-till settlement overlays only missing local payments and survives lost response plus restart',
    () async {
      remote['sale'] = sale();
      expect((await pull()).success, true);
      final aId = (await order('sale'))['id'] as int;
      final aPayment = await due(aId, 3);
      final historyBefore =
          (await OrderService().getItems(aId)).map((i) => i.toMap()).toList();
      final tendersBefore = await AppDatabase.instance.db.query(
        'order_tenders',
      );
      final staffBefore = await AppDatabase.instance.db.query('users');
      await till('B');
      await pull();
      final bId = (await order('sale'))['id'] as int;
      final bPayment = await due(bId, 4);
      expect(await push(bId, bPayment), true);
      await till('A');
      await pull();
      await pull();
      expect((await order('sale'))['paid_amount'], 7);
      expect((await order('sale'))['due_amount'], 3);
      expect(
        (await AppDatabase.instance.db.query(
          'due_payments',
        )).single['sync_status'],
        'pending',
      );
      losePaymentResponse = true;
      expect(await push(aId, aPayment), false);
      await till('A');
      expect((await pull()).success, false);
      expect((await order('sale'))['paid_amount'], 7);
      expect(
        (await AppDatabase.instance.db.query(
          'due_payments',
        )).single['sync_status'],
        'pending',
      );
      expect(await push(aId, aPayment), true);
      expect(remote['sale']!['payments'] as List, hasLength(2));
      expect(
        (await OrderService().getItems(aId)).map((i) => i.toMap()).toList(),
        historyBefore,
      );
      expect(
        await AppDatabase.instance.db.query('order_tenders'),
        tendersBefore,
      );
      expect(await AppDatabase.instance.db.query('users'), staffBefore);
      await till('B');
      await pull();
      expect((await order('sale'))['paid_amount'], 7);
      final ids =
          (remote['sale']!['payments'] as List)
              .map((p) => (p as Map)['id'])
              .toSet();
      expect(ids, hasLength(2));
    },
  );
  test(
    'remote settlement conflicting with offline money stays pending and blocks further collection',
    () async {
      remote['sale'] = sale();
      await pull();
      final id = (await order('sale'))['id'] as int;
      final paymentId = await due(id, 3);
      remote['sale'] = sale(status: 'paid', paid: 10);
      expect((await pull()).success, false);
      expect((await order('sale'))['paid_amount'], 3);
      expect(await push(id, paymentId), false);
      expect(
        (await AppDatabase.instance.db.query(
          'due_payments',
        )).single['sync_status'],
        'pending',
      );
      expect(await OrderService().listDueOrders(), isEmpty);
      await expectLater(due(id, 1), throwsStateError);
    },
  );
  for (final status in [
    'cancelled',
    'canceled',
    'refunded',
    'voided',
    'void',
  ]) {
    test(
      '$status remains closed on import and rejects local collection',
      () async {
        remote['sale'] = sale(status: status);
        await pull();
        final id = (await order('sale'))['id'] as int;
        expect(await OrderService().listDueOrders(), isEmpty);
        await expectLater(due(id, 1), throwsStateError);
      },
    );
  }
  test(
    'transaction failure cannot leave partial imported receipt history',
    () async {
      final db = AppDatabase.instance.db;
      await db.execute(
        "CREATE TRIGGER fault_tender BEFORE INSERT ON order_tenders BEGIN SELECT RAISE(ABORT, 'synthetic interruption'); END",
      );
      remote['sale'] = sale(paid: 2);
      expect((await pull()).success, false);
      for (final table in [
        'orders',
        'order_items',
        'order_tenders',
        'cloud_order_state',
      ]) {
        expect(await db.query(table), isEmpty);
      }
      await db.execute('DROP TRIGGER fault_tender');
      await till('A');
      expect((await pull()).success, true);
      expect((await pull()).success, true);
      expect(
        await OrderService().getItems((await order('sale'))['id'] as int),
        hasLength(1),
      );
    },
  );
  test(
    'remote deletion quarantines history and pending money instead of deleting it',
    () async {
      remote['sale'] = sale();
      await pull();
      final id = (await order('sale'))['id'] as int;
      await due(id, 3);
      deleted.add('sale');
      remote.clear();
      expect((await pull()).success, false);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(
        await OrderService().getItems((await order('sale'))['id'] as int),
        hasLength(1),
      );
      expect(await AppDatabase.instance.db.query('due_payments'), hasLength(1));
      expect(await OrderService().listDueOrders(), isEmpty);
    },
  );
  test(
    'fully paid named sale must map its customer before upload and quota failure retains it',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Named',
        'sync_status': 'pending',
      });
      final product = await db.insert('products', {
        'name': 'Product',
        'sku': 'P',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 10,
        'cost_price': 0,
      });
      final saleOrder = await OrderService().createOrder(
        items: [
          CartItem(
            product: ProductEntity.fromMap(
              (await db.query(
                'products',
                where: 'id=?',
                whereArgs: [product],
              )).single,
            ),
            qty: 1,
            unitPrice: 10,
          ),
        ],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 10,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      final items = await OrderService().getItems(saleOrder.id);
      denyCustomer = true;
      expect(
        (await http.runWithClient(
          () => cloud.pushOrderToCloud(saleOrder, items),
          () => MockClient(server),
        )).success,
        false,
      );
      expect(remote, isEmpty);
      expect((await order(saleOrder.cloudId!))['sync_status'], 'pending');
      denyCustomer = false;
      // Resolving the customer changes the local snapshot; retry with it fixed.
      await http.runWithClient(
        () => cloud.pushOrderToCloud(saleOrder, items),
        () => MockClient(server),
      );
      expect(
        (await http.runWithClient(
          () => cloud.pushOrderToCloud(saleOrder, items),
          () => MockClient(server),
        )).success,
        true,
      );
      final mapped =
          (await db.query(
            'customers',
            where: 'id=?',
            whereArgs: [customer],
          )).single['cloud_id'];
      expect(remote[saleOrder.cloudId]!['customerId'], mapped);
      expect(remote[saleOrder.cloudId]!['customerName'], 'Named');
    },
  );
  test(
    'missing product snapshot stays immutable through reimport and in-memory receipt rendering',
    () async {
      final db = AppDatabase.instance.db;
      final unrelated = await db.insert('products', {
        'name': 'Different unit',
        'sku': 'OTHER',
        'barcode': '',
        'sell_price': 999,
        'cost_price': 888,
        'stock_qty': 77,
        'currency_code': 'USD',
      });
      final before = await db.query('products');
      remote['sale'] = sale(paid: 2);
      await pull();
      final row = await order('sale');
      final id = row['id'] as int;
      final original = (await OrderService().getItems(id)).single;
      expect(original.productId, 0);
      expect(original.id, isNegative);
      expect(original.productId, isNot(unrelated));
      remote['sale'] = {
        ...sale(paid: 3),
        'items': [
          {
            'productName': 'Changed',
            'quantity': 1,
            'unitPrice': 10,
            'total': 10,
          },
        ],
      };
      await pull();
      final after = (await OrderService().getItems(id)).single;
      expect(after.toMap(), original.toMap());
      final pdf = await PrintService().receiptPdfBytes(
        sale: OrderEntity.fromMap(await order('sale')),
        items: [after],
        shop: ShopProfile.fromMap((await db.query('shop_profile')).single),
      );
      expect(String.fromCharCodes(pdf.take(4)), '%PDF');
      expect(await db.query('products'), before);
    },
  );
  test(
    'stale remote revision cannot undo a settlement and mismatched payment identity stays pending',
    () async {
      remote['sale'] = sale();
      await pull();
      final old = Map<String, Object?>.from(remote['sale']!);
      remote['sale'] = sale(paid: 4);
      await pull();
      remote['sale'] = old;
      await pull();
      expect((await order('sale'))['paid_amount'], 4);
      final id = (await order('sale'))['id'] as int;
      final payment = await due(id, 3);
      final paymentRow =
          (await AppDatabase.instance.db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [payment],
          )).single;
      remote['sale'] = {
        ...sale(paid: 2),
        'payments': [
          {
            'id': paymentRow['cloud_payment_id'],
            'amount': 2.0,
            'method': 'cash',
          },
        ],
      };
      expect((await pull()).success, false);
      expect(
        (await AppDatabase.instance.db.query(
          'due_payments',
        )).single['sync_status'],
        'pending',
      );
      expect((await order('sale'))['paid_amount'], 7);
    },
  );
  test(
    'JOD initial-zero checkout keeps its later due ID and three-decimal history',
    () async {
      final db = AppDatabase.instance.db;
      await db.insert('currencies', {
        'code': 'JOD',
        'name': 'Dinar',
        'symbol': 'JOD',
        'rate_to_base': 1,
        'decimal_places': 3,
      });
      await db.update('shop_profile', {'base_currency': 'JOD'}, where: 'id=1');
      final customer = await db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final productId = await db.insert('products', {
        'name': 'Product',
        'sku': 'JOD',
        'barcode': '',
        'cloud_id': 'product',
        'sell_price': 1.001,
        'cost_price': 0,
        'currency_code': 'JOD',
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      final order = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 1.001)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'due',
        currencyCode: 'JOD',
        exchangeRate: 1,
      );
      final paymentId = await due(order.id, 0.001);
      final payment =
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [paymentId],
          )).single;
      final items = await OrderService().getItems(order.id);
      final result = await http.runWithClient(
        () => cloud.pushOrderToCloud(order, items),
        () => MockClient(server),
      );
      expect(result.success, true);
      expect(remote[order.cloudId]!['currencyDecimalPlaces'], 3);
      expect(
        (remote[order.cloudId]!['payments'] as List).single['id'],
        payment['cloud_payment_id'],
      );
      expect(
        (remote[order.cloudId]!['payments'] as List).single['amount'],
        0.001,
      );
      expect(
        (await db.query(
          'due_payments',
          where: 'id=?',
          whereArgs: [paymentId],
        )).single['sync_status'],
        'synced',
      );
    },
  );
  test(
    'cancelled fulfillment closes unpaid collection and retains an offline payment conflict',
    () async {
      remote['sale'] = sale();
      await pull();
      final id = (await order('sale'))['id'] as int;
      await due(id, 3);
      remote['sale'] = {...sale(), 'fulfillmentStatus': 'cancelled'};
      expect((await pull()).success, false);
      expect((await order('sale'))['status'], 'cancelled');
      expect(
        (await AppDatabase.instance.db.query(
          'due_payments',
        )).single['sync_status'],
        'pending',
      );
      expect(await OrderService().listDueOrders(), isEmpty);
      await expectLater(due(id, 1), throwsStateError);
      await AppDatabase.instance.db.update(
        'orders',
        {'status': 'due'},
        where: 'id=?',
        whereArgs: [id],
      );
      await AppDatabase.instance.db.delete('cloud_order_state');
      expect(await OrderService().listDueOrders(), isEmpty);
      await expectLater(due(id, 1), throwsStateError);
    },
  );
  test(
    'a returned paid receipt retains its financial sale when shipment fulfillment is later cancelled',
    () async {
      remote['sale'] = {
        ...sale(status: 'paid', paid: 10),
        'fulfillmentStatus': 'cancelled',
        'returnSummary': {'version': 1},
      };
      expect((await pull()).success, true);
      expect((await order('sale'))['status'], 'completed');
      expect((await order('sale'))['fulfillment_status'], 'cancelled');
    },
  );

  test(
    'known base currency change blocks new collection and retains already collected money',
    () async {
      remote['sale'] = sale();
      await pull();
      final id = (await order('sale'))['id'] as int;
      await due(id, 2);
      await AppDatabase.instance.db.update('shop_profile', {
        'base_currency': 'JOD',
      }, where: 'id=1');
      await expectLater(due(id, 1), throwsStateError);
      expect(
        (await AppDatabase.instance.db.query('due_payments')).single['amount'],
        2,
      );
      expect((await pull()).success, false);
      expect(
        (await AppDatabase.instance.db.query(
          'cloud_order_state',
        )).single['conflict'],
        'CURRENCY_RECONCILIATION_REQUIRED',
      );
      expect(
        (await AppDatabase.instance.db.query(
          'due_payments',
        )).single['sync_status'],
        'pending',
      );
    },
  );
}
