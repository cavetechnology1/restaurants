import 'support/isolated_legacy_shops_fixture.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:cave_restaurants/core/models/entities.dart';

class Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late IsolatedLegacyShopsProtocol cloud;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_review_sync_');
    PathProviderPlatform.instance = Paths(temp.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    seedLegacySecrets({
      'cloud_sync_id_token':
          'h.${base64Url.encode(utf8.encode("{\"user_id\":\"owner\"}")).replaceAll("=", "")}.s',
    });
    await prefs.setString('cloud_sync_shop_id', 'review-shop');
    await prefs.setString(
      'cloud_sync_token_expiry',
      DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
    );
    cloud = IsolatedLegacyShopsProtocol();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });
  Future<void> pull({
    required String source,
    required String status,
    double paid = 0,
    double due = 10,
    Map<String, Object?> extra = const {},
    bool expectedSuccess = true,
  }) async {
    await http.runWithClient(
      () async {
        final r = await cloud.syncOrdersFromCloud();
        expect(r.success, expectedSuccess);
      },
      () => MockClient((req) async {
        final q = (jsonDecode(req.body) as Map)['structuredQuery'] as Map;
        final collection = (q['from'] as List).first['collectionId'];
        return http.Response(
          jsonEncode(
            collection == 'deletedOrders'
                ? []
                : [
                  {
                    'document': {
                      'name':
                          'projects/demo/databases/(default)/documents/orders/remote-sale',
                      'fields': encodeFirestoreFields({
                        'shopId': 'review-shop',
                        'source': source,
                        'status': status,
                        'invoiceId': 'review-invoice',
                        'subtotal': 10.0,
                        'totalAmount': 10.0,
                        'paidAmount': paid,
                        'dueAmount': due,
                        'currency': 'USD',
                        'createdAt': DateTime.now().toUtc().toIso8601String(),
                        'items': <Object>[],
                        ...extra,
                      }),
                    },
                  },
                ],
          ),
          200,
        );
      }),
    );
  }

  test(
    'misrouted projection never creates or overwrites economic order',
    () async {
      final db = AppDatabase.instance.db;
      for (final marker in <Map<String, Object?>>[
        {'protocol': 'cave-restaurants-web-order-projection-v1'},
        {'protocol': 'cave-restaurants-web-order-projection-v999'},
        {'economicOwner': 'shops-original-order'},
        {'bookkeepingAction': 'none'},
      ]) {
        await pull(
          source: 'web-whatsapp',
          status: 'paid',
          extra: marker,
          expectedSuccess: false,
        );
        expect(await db.query('orders'), isEmpty);
      }
      await db.insert('orders', {
        'receipt_number': 'pending-local',
        'user_id': 1,
        'subtotal': 8.0,
        'total_amount': 8.0,
        'paid_amount': 3.0,
        'due_amount': 5.0,
        'currency_code': 'USD',
        'payment_method': 'cash',
        'status': 'due',
        'cloud_id': 'remote-sale',
        'source': 'pos',
        'sync_status': 'pending',
      });
      final before = await db.query('orders');
      await pull(
        source: 'web-whatsapp',
        status: 'paid',
        paid: 10,
        due: 0,
        extra: {'protocol': 'cave-restaurants-web-order-projection-v1'},
        expectedSuccess: false,
      );
      expect(await db.query('orders'), before);
      expect(await db.query('cloud_order_state'), isEmpty);
    },
  );

  test('a sale from another till is imported', () async {
    await pull(source: 'pos', status: 'unpaid');
    expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
  });
  test('cancelled cloud order stays closed locally', () async {
    await pull(source: 'web-whatsapp', status: 'cancelled');
    final row = (await AppDatabase.instance.db.query('orders')).single;
    expect(row['status'], 'cancelled');
  });
  test('remote settlement updates native till sale', () async {
    await AppDatabase.instance.db.insert('orders', {
      'receipt_number': 'local-receipt',
      'user_id': 1,
      'subtotal': 10.0,
      'total_amount': 10.0,
      'paid_amount': 0.0,
      'due_amount': 10.0,
      'currency_code': 'USD',
      'payment_method': 'due',
      'status': 'due',
      'cloud_id': 'remote-sale',
      'source': 'pos',
      'sync_status': 'synced',
    });
    await pull(source: 'pos', status: 'paid', paid: 10, due: 0);
    final row = (await AppDatabase.instance.db.query('orders')).single;
    expect(row['due_amount'], 0);
    expect(row['paid_amount'], 10);
  });
  test('product updates leave existing currency labels untouched', () async {
    final db = AppDatabase.instance.db;
    for (final label in <String?>[null, '', 'USD']) {
      final id = await db.insert('products', {
        'name': 'Currency fixture',
        'sku': 'SKU-$label',
        'barcode': '',
        'cloud_id': 'currency-product-$label',
        'sell_price': 12.5,
        'cost_price': 1.0,
        'stock_qty': 0.0,
        'currency_code': 'USD',
        'sync_status': 'pending',
      });
      var observed = false;
      await http.runWithClient(
        () => cloud.pushProductToCloud(id),
        () => MockClient((request) async {
          if (request.method == 'GET' && request.url.path.contains('/shops/')) {
            return http.Response(
              jsonEncode({
                'fields': encodeFirestoreFields({
                  'currencyConfig': {'baseCurrency': 'USD'},
                }),
              }),
              200,
            );
          }
          if (request.method == 'GET' &&
              request.url.path.contains('/products/')) {
            return http.Response(
              jsonEncode({
                'fields': encodeFirestoreFields({
                  'shopId': 'review-shop',
                  if (label != null) 'currency': label,
                }),
              }),
              200,
            );
          }
          if (request.method == 'PATCH' &&
              request.url.path.contains('/products/')) {
            final fields = (jsonDecode(request.body) as Map)['fields'] as Map;
            expect(fields.containsKey('currency'), isFalse);
            expect(
              request.url.queryParametersAll['updateMask.fieldPaths'],
              isNot(contains('currency')),
            );
            expect((fields['price'] as Map)['doubleValue'], 12.5);
            observed = true;
          }
          return http.Response('{}', 200);
        }),
      );
      expect(observed, isTrue);
    }
  });

  test('catalog edit during upload remains pending', () async {
    final db = AppDatabase.instance.db;
    final id = await db.insert('products', {
      'name': 'Review product',
      'sku': 'REVIEW',
      'barcode': '',
      'cloud_id': 'review-product',
      'sell_price': 10.0,
      'cost_price': 1.0,
      'stock_qty': 10.0,
      'currency_code': 'USD',
      'sync_status': 'pending',
    });
    var changed = false;
    await http.runWithClient(
      () async {
        await cloud.pushProductToCloud(id);
      },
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
        if (req.method == 'GET' && req.url.path.contains('/products/')) {
          return http.Response('{"fields":{}}', 200);
        }
        if (!changed &&
            req.method == 'PATCH' &&
            req.url.path.endsWith('/products/review-product')) {
          changed = true;
          await db.update(
            'products',
            {'sell_price': 20.0, 'sync_status': 'pending'},
            where: 'id=?',
            whereArgs: [id],
          );
        }
        return http.Response('{}', 200);
      }),
    );
    final row =
        (await db.query('products', where: 'id=?', whereArgs: [id])).single;
    expect(changed, true);
    expect(row['sell_price'], 20.0);
    expect(row['sync_status'], 'pending');
  });
  for (final table in ['customers', 'categories', 'brands']) {
    test(
      '$table acknowledgement cannot clear an edit made during upload',
      () async {
        final db = AppDatabase.instance.db;
        final id = await db.insert(table, {
          'name': 'Original',
          'cloud_id': 'mapped',
          'sync_status': 'pending',
        });
        var changed = false;
        Future<void> upload() async {
          if (table == 'customers') {
            await cloud.pushCustomerToCloud(id);
          } else if (table == 'categories') {
            await cloud.pushCategoryToCloud(id);
          } else {
            await cloud.pushBrandToCloud(id);
          }
        }

        final fake = MockClient((request) async {
          if (!changed) {
            changed = true;
            await db.update(
              table,
              {'name': 'New edit', 'sync_status': 'pending'},
              where: 'id=?',
              whereArgs: [id],
            );
          }
          return http.Response('{}', 200);
        });
        await http.runWithClient(upload, () => fake);
        expect((await db.query(table)).single['sync_status'], 'pending');
        await http.runWithClient(
          upload,
          () => MockClient((_) async => http.Response('{}', 200)),
        );
        expect((await db.query(table)).single['sync_status'], 'synced');
        expect((await db.query(table)).single['name'], 'New edit');
      },
    );
  }
  test('currency acknowledgement preserves an in-flight rate edit', () async {
    final db = AppDatabase.instance.db;
    await db.insert('currencies', {
      'code': 'EUR',
      'name': 'Euro',
      'symbol': 'EUR',
      'rate_to_base': 0.92,
      'sync_status': 'pending',
    });
    var changed = false;
    Future<http.Response> handler(http.Request req) async {
      if (req.url.path.endsWith(':runQuery')) {
        return http.Response(
          '[{"document":{"name":"documents/currencies/eur","fields":{"code":{"stringValue":"EUR"}}}}]',
          200,
        );
      }
      if (!changed) {
        changed = true;
        await db.update('currencies', {
          'rate_to_base': 0.93,
          'sync_status': 'pending',
        }, where: "code='EUR'");
      }
      return http.Response('{}', 200);
    }

    Future<bool> upload() async => cloud.pushCurrencyToCloud(
      CurrencyEntity.fromMap(
        (await db.query('currencies', where: "code='EUR'")).single,
      ),
    );
    expect(await http.runWithClient(upload, () => MockClient(handler)), false);
    expect(
      (await db.query('currencies', where: "code='EUR'")).single['sync_status'],
      'pending',
    );
    expect(await http.runWithClient(upload, () => MockClient(handler)), true);
  });
  test(
    'lost catalog create response plus a newer local edit requires a mapped update before acknowledgement',
    () async {
      final db = AppDatabase.instance.db;
      final id = await db.insert('products', {
        'name': 'Product',
        'sku': 'NEW',
        'barcode': '',
        'sell_price': 10,
        'cost_price': 1,
        'stock_qty': 10,
        'sync_status': 'pending',
      });
      String? remoteId;
      double? remotePrice;
      var created = 0;
      Future<http.Response> handler(http.Request request) async {
        if (request.method == 'GET' && request.url.path.contains('/shops/')) {
          return http.Response(
            jsonEncode({
              'fields': encodeFirestoreFields({
                'currencyConfig': {'baseCurrency': 'USD'},
              }),
            }),
            200,
          );
        }
        if (request.method == 'GET' &&
            request.url.path.contains('/products/')) {
          return http.Response(
            jsonEncode({
              'fields': encodeFirestoreFields({
                'shopId': 'review-shop',
                'price': remotePrice,
              }),
            }),
            200,
          );
        }
        if (request.url.path.endsWith('mutateCatalogRecord')) {
          final data = (jsonDecode(request.body) as Map)['data'] as Map;
          if (data['action'] == 'pricing-policy') {
            return http.Response(
              '{"result":{"pricingProtocol":"shop-default-v1","baseCurrency":"USD"}}',
              200,
            );
          }
          expect(data['pricingProtocol'], 'shop-default-v1');
          expect(data['expectedBaseCurrency'], 'USD');
          expect((data['record'] as Map).containsKey('currency'), false);
          if (remoteId == null) {
            remoteId = data['id'] as String;
            remotePrice = (data['record']['price'] as num).toDouble();
            created++;
            await db.update(
              'products',
              {'sell_price': 20, 'sync_status': 'pending'},
              where: 'id=?',
              whereArgs: [id],
            );
            throw http.ClientException('synthetic lost response');
          }
          expect(data['id'], remoteId);
          return http.Response('{"result":{"created":false}}', 200);
        }
        final fields = (jsonDecode(request.body) as Map)['fields'] as Map;
        if (request.url.path.contains('/products/')) {
          remotePrice = (fields['price']['doubleValue'] as num).toDouble();
        }
        return http.Response('{}', 200);
      }

      Future<CloudPushResult> upload() => http.runWithClient(
        () => cloud.pushProductToCloud(id),
        () => MockClient(handler),
      );
      expect((await upload()).success, false);
      expect((await upload()).success, false);
      expect((await db.query('products')).single['sync_status'], 'pending');
      expect((await upload()).success, true);
      expect(created, 1);
      expect(remotePrice, 20);
    },
  );
}
