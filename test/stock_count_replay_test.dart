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
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/exact_wire_intent.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Offline extends CloudSyncService {
  @override
  Future<bool> isSyncEnabled() async => false;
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
  late Directory dir;
  late int productId;
  late bool branchMode;
  late double remoteQuantity;
  late bool loseResponse;
  late List<Map<String, dynamic>> operations;
  late Map<String, double> ledger;
  final cloud = CloudSyncService();
  Future<ProductEntity> product() async => ProductEntity.fromMap(
    (await AppDatabase.instance.db.query(
      'products',
      where: 'id=?',
      whereArgs: [productId],
    )).single,
  );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cave_stock_count_');
    PathProviderPlatform.instance = _Paths(dir.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    await prefs.setString('cloud_sync_shop_id', 'shop');
    await prefs.setString(
      'cloud_sync_token_expiry',
      DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
    );
    final encoded = base64Url
        .encode(utf8.encode('{"user_id":"owner"}'))
        .replaceAll('=', '');
    FlutterSecureStorage.setMockInitialValues({
      'cloud_sync_id_token': 'header.$encoded.signature',
    });
    productId = await AppDatabase.instance.db.insert('products', {
      'name': 'Product',
      'sku': 'P',
      'barcode': '',
      'cloud_id': 'product',
      'sell_price': 1,
      'cost_price': 0,
      'stock_qty': 10,
      'sync_status': 'synced',
    });
    remoteQuantity = 10;
    branchMode = false;
    loseResponse = false;
    operations = [];
    ledger = {};
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await dir.delete(recursive: true);
  });
  Future<void> mode(bool branch) async {
    branchMode = branch;
    await StockPerBranch.save(branch);
    await ThisBranch.save(
      branch ? const ShopBranch(id: 'branch-A', nameEn: 'A') : null,
    );
  }

  Future<http.Response> server(http.Request req) async {
    if (req.method == 'GET' && req.url.path.contains('/shops/')) {
      return http.Response(
        jsonEncode({
          'fields': encodeFirestoreFields({
            'currencyConfig': {'baseCurrency': 'USD'},
          }),
        }),
        200,
      );
    }

    if (req.url.path.endsWith(':runQuery')) {
      final query = (jsonDecode(req.body) as Map)['structuredQuery'] as Map;
      final collection = (query['from'] as List).first['collectionId'];
      return http.Response(
        jsonEncode(
          collection == 'products'
              ? [
                {
                  'document': {
                    'name':
                        'projects/test/databases/(default)/documents/products/product',
                    'fields': encodeFirestoreFields({
                      'shopId': 'shop',
                      'name': 'Product',
                      'sku': 'P',
                      'price': 1.0,
                      'currency': 'USD',
                      'stockQuantity': remoteQuantity,
                      if (branchMode)
                        'branchStock': {'branch-A': remoteQuantity},
                    }),
                  },
                },
              ]
              : [],
        ),
        200,
      );
    }
    if (req.method == 'GET' && req.url.path.contains('/products/')) {
      return http.Response(
        jsonEncode({
          'fields': encodeFirestoreFields({'shopId': 'shop', 'price': 1.0}),
        }),
        200,
      );
    }
    if (req.method == 'PATCH') {
      final fields = (jsonDecode(req.body) as Map)['fields'] as Map;
      expect(fields.containsKey('stockQuantity'), false);
      expect(fields.containsKey('branchStock'), false);
      expect(fields.containsKey('stockRevision'), false);
      return http.Response('{}', 200);
    }
    final data = Map<String, dynamic>.from(
      (jsonDecode(req.body) as Map)['data'] as Map,
    );
    operations.add(data);
    final bearer =
        req.headers.entries
            .firstWhere((e) => e.key.toLowerCase() == 'authorization')
            .value
            .split(' ')
            .last;
    if (data['expectedActorUid'] != CloudSyncService.uidFromIdToken(bearer)) {
      return http.Response('{"error":{"message":"ACCOUNT_CHANGED"}}', 400);
    }
    expect(
      req.url.pathSegments.last,
      branchMode ? 'setBranchStockCount' : 'setProductStockCount',
    );
    if (branchMode) expect(data['branchId'], 'branch-A');
    final operation = data['operationId'] as String;
    if (!ledger.containsKey(operation)) {
      if (data['expectedQuantity'] != remoteQuantity) {
        return http.Response(
          '{"error":{"message":"stock_count_changed","details":{"reason":"stock_count_changed"}}}',
          400,
        );
      }
      remoteQuantity = (data['quantity'] as num).toDouble();
      ledger[operation] = remoteQuantity;
    }
    if (loseResponse) {
      loseResponse = false;
      throw http.ClientException('synthetic lost count response');
    }
    return http.Response(
      jsonEncode({
        'result': {
          'quantity': ledger[operation],
          'stockQuantity': remoteQuantity,
          'stockRevision': ledger.length,
          'operationId': operation,
          'alreadyApplied': operations.length > 1,
        },
      }),
      200,
    );
  }

  Future<void> pull() async {
    final result = await http.runWithClient(
      cloud.syncProductsFromCloud,
      () => MockClient(server),
    );
    expect(result.success, true, reason: result.error);
  }

  Future<CloudPushResult> push() => http.runWithClient(
    () => cloud.pushProductToCloud(productId),
    () => MockClient(server),
  );
  Future<void> count(double quantity) async => ProductService(
    _Offline(),
  ).update((await product()).copyWith(stockQty: quantity));
  for (final branch in [false, true]) {
    test(
      '${branch ? 'branch' : 'global'} count keeps original baseline and stable ID through lost response and restart',
      () async {
        await mode(branch);
        await pull();
        await count(12);
        final original =
            (await AppDatabase.instance.db.query('stock_count_intents')).single;
        expect(original['expected_quantity'], 10);
        expect(original['quantity'], 12);
        loseResponse = true;
        expect((await push()).success, false);
        expect(
          (await AppDatabase.instance.db.query(
            'stock_count_intents',
          )).single['error'],
          'STOCK_SYNC_RETRY_REQUIRED',
        );
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        await pull();
        expect(
          (await AppDatabase.instance.db.query(
            'stock_count_intents',
          )).single['expected_quantity'],
          10,
        );
        expect((await push()).success, true);
        expect(ledger, hasLength(1));
        expect(remoteQuantity, 12);
        expect(operations.map((r) => r['operationId']).toSet(), {
          original['operation_id'],
        });
        expect(
          (await AppDatabase.instance.db.query(
            'stock_count_intents',
          )).single['status'],
          'applied',
        );
        expect((await product()).stockQty, 12);
      },
    );
    test(
      '${branch ? 'branch' : 'global'} concurrent remote change quarantines count while metadata remains acknowledged',
      () async {
        await mode(branch);
        await pull();
        await count(12);
        remoteQuantity = 9;
        expect((await push()).success, false);
        expect(remoteQuantity, 9);
        expect(
          (await AppDatabase.instance.db.query(
            'stock_count_intents',
          )).single['status'],
          'conflict',
        );
        expect(
          (await AppDatabase.instance.db.query(
            'products',
          )).single['sync_status'],
          'synced',
        );
        expect(await cloud.getTotalPendingCount(), greaterThan(0));
        await pull();
        expect(
          (await AppDatabase.instance.db.query(
            'stock_count_intents',
          )).single['expected_quantity'],
          10,
        );
        expect((await product()).stockQty, 12);
        expect((await push()).success, false);
        expect(operations, hasLength(1));
      },
    );
  }
  test(
    'unknown baseline and unresolved local sale never become guessed absolute counts',
    () async {
      await mode(false);
      await count(12);
      expect(
        (await AppDatabase.instance.db.query(
          'stock_count_intents',
        )).single['status'],
        'conflict',
      );
      expect((await push()).success, false);
      expect(operations, isEmpty);
      await AppDatabase.instance.db.delete('stock_count_intents');
      await pull();
      await AppDatabase.instance.db.update('shop_profile', {
        'track_stock': 1,
      }, where: 'id=1');
      final sale = await OrderService().createOrder(
        items: [CartItem(product: await product(), qty: 1, unitPrice: 1)],
        userId: 1,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 1,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      await count(12);
      final intent =
          (await AppDatabase.instance.db.query('stock_count_intents')).single;
      expect(intent['status'], 'conflict');
      expect(intent['quantity'], 12);
      expect(intent['baseline_known'], 0);
      expect((await OrderService().getById(sale.id))!.syncStatus, 'pending');
    },
  );
  test('a changed cloud actor cannot replay another owner count', () async {
    await mode(false);
    await pull();
    await count(12);
    final encoded = base64Url
        .encode(utf8.encode('{"user_id":"another-owner"}'))
        .replaceAll('=', '');
    FlutterSecureStorage.setMockInitialValues({
      'cloud_sync_id_token': 'header.$encoded.signature',
    });
    expect((await push()).success, false);
    expect(remoteQuantity, 10);
    expect(
      (await AppDatabase.instance.db.query(
        'stock_count_intents',
      )).single['status'],
      'conflict',
    );
  });
  test(
    'a new count cannot chain onto another actor or an unbound legacy intent',
    () async {
      await mode(false);
      await pull();
      await count(12);
      final encoded = base64Url
          .encode(utf8.encode('{"user_id":"another-owner"}'))
          .replaceAll('=', '');
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': 'header.$encoded.signature',
      });
      await count(14);
      var rows = await AppDatabase.instance.db.query(
        'stock_count_intents',
        orderBy: 'rowid',
      );
      expect(rows, hasLength(2));
      expect(rows[0]['expected_actor_uid'], 'owner');
      expect(rows[0]['status'], 'pending');
      expect(rows[1]['expected_actor_uid'], 'another-owner');
      expect(rows[1]['status'], 'conflict');
      expect(rows[1]['baseline_known'], 0);
      await AppDatabase.instance.db.delete(
        'stock_count_intents',
        where: 'operation_id=?',
        whereArgs: [rows[1]['operation_id']],
      );
      await AppDatabase.instance.db.update('stock_count_intents', {
        'expected_actor_uid': null,
      });
      await count(16);
      rows = await AppDatabase.instance.db.query(
        'stock_count_intents',
        orderBy: 'rowid',
      );
      expect(rows, hasLength(2));
      expect(rows[0]['expected_actor_uid'], isNull);
      expect(rows[0]['status'], 'pending');
      expect(rows[1]['status'], 'conflict');
      expect(rows[1]['baseline_known'], 0);
    },
  );
  test(
    'sale branch snapshot survives selection change; unknown legacy branch is not adopted',
    () async {
      await mode(true);
      final customer = await AppDatabase.instance.db.insert('customers', {
        'name': 'Named',
        'cloud_id': 'customer',
        'sync_status': 'synced',
      });
      final sale = await OrderService().createOrder(
        items: [CartItem(product: await product(), qty: 1, unitPrice: 1)],
        userId: 1,
        customerId: customer,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 1,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      await ThisBranch.save(const ShopBranch(id: 'branch-B', nameEn: 'B'));
      Map? sent;
      final fake = MockClient((req) async {
        if (req.method == 'GET') return http.Response('{}', 404);
        final envelope = (jsonDecode(req.body) as Map)['data'] as Map;
        final payload = envelope['payload'] as String;
        sent = jsonDecode(payload) as Map;
        final fingerprint = ExactWireIntentStore.fingerprint(
          'order-create',
          sent!['expectedActorUid'] as String,
          payload,
        );
        return http.Response(
          jsonEncode({
            'result': {
              'created': true,
              'intentCurrentChanged': false,
              'intentOutcome': syntheticOrderOutcome(sent!),
              'intentReceipt': {
                'protocol': 'exact-wire-v2',
                'fingerprint': fingerprint,
              },
            },
          }),
          200,
        );
      });
      final items = await OrderService().getItems(sale.id);
      expect(
        (await http.runWithClient(
          () => cloud.pushOrderToCloud(sale, items),
          () => fake,
        )).success,
        true,
      );
      expect(sent!['order']['branchId'], 'branch-A');
      expect((await OrderService().getById(sale.id))!.branchName, 'A');
      await AppDatabase.instance.db.update(
        'orders',
        {'branch_id': null, 'branch_name': null, 'sync_status': 'pending'},
        where: 'id=?',
        whereArgs: [sale.id],
      );
      final result = await http.runWithClient(
        () => cloud.pushOrderToCloud(sale, items),
        () => fake,
      );
      expect(result.success, false);
      expect(result.error, 'ORDER_RECONCILIATION_REQUIRED');
      expect(
        (await AppDatabase.instance.db.query('orders')).single['branch_id'],
        isNull,
      );
      await ThisBranch.save(null);
      await expectLater(
        OrderService().createOrder(
          items: [CartItem(product: await product(), qty: 1, unitPrice: 1)],
          userId: 1,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 1,
          paymentMethod: 'cash',
          currencyCode: 'USD',
          exchangeRate: 1,
        ),
        throwsStateError,
      );
      await StockPerBranch.save(false);
      expect(
        (await OrderService().createOrder(
          items: [CartItem(product: await product(), qty: 1, unitPrice: 1)],
          userId: 1,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 1,
          paymentMethod: 'cash',
          currencyCode: 'USD',
          exchangeRate: 1,
        )).totalAmount,
        1,
      );
    },
  );
  test(
    'new product uses its original branch and total after selection changes',
    () async {
      await mode(true);
      final result = await ProductService(_Offline()).create(
        const ProductEntity(
          id: 0,
          name: 'New',
          sku: 'NEW',
          barcode: '',
          costPrice: 0,
          sellPrice: 1,
          stockQty: 5,
          lowStockThreshold: 1,
          currencyCode: 'USD',
        ),
      );
      await ThisBranch.save(const ShopBranch(id: 'branch-B', nameEn: 'B'));
      Map? request;
      final pushed = await http.runWithClient(
        () => cloud.pushProductToCloud(result.id!),
        () => MockClient((req) async {
          if (req.method == 'GET' && req.url.path.contains('/shops/')) {
            return http.Response(
              jsonEncode({
                'fields': encodeFirestoreFields({
                  'currencyConfig': {'baseCurrency': 'USD'},
                }),
              }),
              200,
            );
          }
          if (req.url.path.endsWith('mutateCatalogRecord') &&
              (jsonDecode(req.body) as Map)['data']['action'] ==
                  'pricing-policy') {
            return http.Response(
              '{"result":{"pricingProtocol":"shop-default-v1","baseCurrency":"USD"}}',
              200,
            );
          }
          if (req.method == 'PATCH') return http.Response('{}', 200);
          request = (jsonDecode(req.body) as Map)['data'] as Map;
          return http.Response('{"result":{"created":true}}', 200);
        }),
      );
      expect(pushed.success, true);
      expect(request!['record']['stockQuantity'], 5);
      expect(request!['record']['branchStock'], {'branch-A': 5});
    },
  );
  test(
    'observed missing global stock sends an explicit null baseline, never guessed zero',
    () async {
      await mode(false);
      final observed = MockClient((req) async {
        if (req.method == 'GET' && req.url.path.contains('/products/')) {
          return http.Response(
            jsonEncode({
              'fields': encodeFirestoreFields({'shopId': 'shop', 'price': 1.0}),
            }),
            200,
          );
        }
        if (req.method == 'GET' && req.url.path.contains('/shops/')) {
          return http.Response(
            jsonEncode({
              'fields': encodeFirestoreFields({
                'currencyConfig': {'baseCurrency': 'USD'},
              }),
            }),
            200,
          );
        }

        if (req.url.path.endsWith(':runQuery')) {
          final query = (jsonDecode(req.body) as Map)['structuredQuery'] as Map;
          final collection = (query['from'] as List).first['collectionId'];
          return http.Response(
            jsonEncode(
              collection == 'products'
                  ? [
                    {
                      'document': {
                        'name':
                            'projects/test/databases/(default)/documents/products/product',
                        'fields': encodeFirestoreFields({
                          'shopId': 'shop',
                          'name': 'Product',
                          'sku': 'P',
                          'price': 1.0,
                          'currency': 'USD',
                        }),
                      },
                    },
                  ]
                  : [],
            ),
            200,
          );
        }
        if (req.method == 'PATCH') return http.Response('{}', 200);
        final data = (jsonDecode(req.body) as Map)['data'] as Map;
        expect(data['expectedQuantity'], isNull);
        expect(data['quantity'], 12);
        return http.Response(
          jsonEncode({
            'result': {'quantity': 12, 'operationId': data['operationId']},
          }),
          200,
        );
      });
      expect(
        (await http.runWithClient(
          cloud.syncProductsFromCloud,
          () => observed,
        )).success,
        true,
      );
      await count(12);
      final intent =
          (await AppDatabase.instance.db.query('stock_count_intents')).single;
      expect(intent['baseline_known'], 1);
      expect(intent['expected_quantity'], isNull);
      expect(
        (await http.runWithClient(
          () => cloud.pushProductToCloud(productId),
          () => observed,
        )).success,
        true,
      );
    },
  );
  test(
    'a count acknowledgement for another operation cannot retire local work',
    () async {
      await mode(false);
      await pull();
      await ProductService(
        _Offline(),
      ).update((await product()).copyWith(stockQty: 12));
      final result = await http.runWithClient(
        () => cloud.pushProductToCloud(productId),
        () => MockClient((req) async {
          final response = await server(req);
          if (req.url.path.endsWith('setProductStockCount')) {
            final body = jsonDecode(response.body) as Map<String, dynamic>;
            (body['result'] as Map)['operationId'] = 'another-operation';
            return http.Response(jsonEncode(body), 200);
          }
          return response;
        }),
      );
      expect(result.success, false);
      expect(
        (await AppDatabase.instance.db.query(
          'stock_count_intents',
        )).single['status'],
        'conflict',
      );
    },
  );
  test(
    'a pending received purchase quarantines an absolute count before receipt replay',
    () async {
      await mode(false);
      await pull();
      await AppDatabase.instance.db.insert('purchases', {
        'cloud_id': 'pending-receipt',
        'status': 'received',
        'sync_status': 'pending',
        'items': jsonEncode([
          {
            'productId': 'product',
            'localId': productId,
            'name': 'Product',
            'qty': 4,
            'unitCost': 1,
          },
        ]),
        'created_at': DateTime.now().toIso8601String(),
      });
      await ProductService(
        _Offline(),
      ).update((await product()).copyWith(stockQty: 14));
      final intent =
          (await AppDatabase.instance.db.query('stock_count_intents')).single;
      expect(intent['status'], 'conflict');
      expect(intent['baseline_known'], 0);
      await http.runWithClient(() async {
        expect((await cloud.pushProductToCloud(productId)).success, false);
      }, () => MockClient(server));
      expect(operations, isEmpty);
      expect((await product()).stockQty, 14);
      expect(remoteQuantity, 10);
    },
  );
}
