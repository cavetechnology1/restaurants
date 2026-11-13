import 'dart:convert';
import 'dart:io';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/purchase_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/utils/purchases.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late int product;
  final cloud = CloudSyncService();
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_receipt_');
    PathProviderPlatform.instance = _Paths(temp.path);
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
      'cloud_sync_id_token': 'h.$encoded.s',
    });
    product = await AppDatabase.instance.db.insert('products', {
      'name': 'Flour',
      'sku': 'F',
      'barcode': 'barcode',
      'cloud_id': 'flour',
      'sell_price': 2,
      'stock_qty': 10,
      'sync_status': 'synced',
    });
    ProductService.invalidateGlobalCache();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
    ProductService.invalidateGlobalCache();
  });
  Future<int> receive() => PurchaseService()
      .receive(
        items: [
          PurchaseItem(
            productId: '',
            localId: product,
            name: 'Flour',
            qty: 4,
            unitCost: 1.005,
          ),
        ],
      )
      .then((id) => id!);
  Map<String, dynamic> receipt(Map data) => {
    'protocol': 'idempotent-purchase-receipts-v1',
    'receiptVersion': 1,
    'purchaseId': data['purchaseId'],
    'shopId': data['shopId'],
    'currency': data['expectedCurrency'],
    'currencyDecimalPlaces': data['purchase']['currencyDecimalPlaces'],
    'branchId': data['purchase']['branchId'],
    'items': data['items'],
    'total': data['purchase']['total'],
  };
  test(
    'unbound or different-actor purchase remains pending without reassignment',
    () async {
      for (final changes in [
        <String, Object?>{'actor_uid': null},
        <String, Object?>{'shop_id': null},
        <String, Object?>{'actor_uid': 'another-owner'},
        <String, Object?>{'shop_id': 'another-shop'},
      ]) {
        final id = await receive();
        await AppDatabase.instance.db.update(
          'purchases',
          changes,
          where: 'id=?',
          whereArgs: [id],
        );
        final before =
            (await AppDatabase.instance.db.query(
              'purchases',
              where: 'id=?',
              whereArgs: [id],
            )).single;
        var calls = 0;
        final result = await http.runWithClient(
          () => cloud.pushPurchaseToCloud(id),
          () => MockClient((request) async {
            calls++;
            return http.Response('{}', 500);
          }),
        );
        final after =
            (await AppDatabase.instance.db.query(
              'purchases',
              where: 'id=?',
              whereArgs: [id],
            )).single;
        expect(result, false);
        expect(calls, 0);
        expect(after['sync_status'], 'pending');
        expect(after['sync_error'], 'conflict');
        expect(after['actor_uid'], before['actor_uid']);
        expect(after['shop_id'], before['shop_id']);
        expect(after['items'], before['items']);
      }
    },
  );
  test(
    'purchase recorded by one actor is not sent under a later actor',
    () async {
      final id = await receive();
      final encoded = base64Url
          .encode(utf8.encode('{"user_id":"another-owner"}'))
          .replaceAll('=', '');
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': 'h.$encoded.s',
      });
      var calls = 0;
      final result = await http.runWithClient(
        () => cloud.pushPurchaseToCloud(id),
        () => MockClient((request) async {
          calls++;
          return http.Response('{}', 500);
        }),
      );
      final row =
          (await AppDatabase.instance.db.query(
            'purchases',
            where: 'id=?',
            whereArgs: [id],
          )).single;
      expect(result, false);
      expect(calls, 0);
      expect(row['actor_uid'], 'owner');
      expect(row['shop_id'], 'shop');
      expect(row['sync_status'], 'pending');
      expect(row['sync_error'], 'conflict');
    },
  );
  test(
    'received purchase lost response restart uses frozen receipt and never raw stock writes',
    () async {
      final id = await receive();
      var applied = 0;
      var drop = true;
      String? original;
      final seen = <String>{};
      Future<http.Response> server(http.Request req) async {
        expect(req.url.path.endsWith(':commit'), false);
        expect(req.method, 'POST');
        if (req.url.path.endsWith('getShopCapacity')) {
          return http.Response(
            '{"result":{"supportedStockProtocols":["idempotent-purchase-receipts-v1"]}}',
            200,
          );
        }
        expect(req.url.path.endsWith('receivePurchase'), true);
        final data = (jsonDecode(req.body) as Map)['data'] as Map;
        final encoded = jsonEncode(data);
        original ??= encoded;
        expect(encoded, original);
        if (seen.add(data['purchaseId'] as String)) applied++;
        if (drop) {
          drop = false;
          throw http.ClientException('lost response');
        }
        return http.Response(jsonEncode({'result': receipt(data)}), 200);
      }

      expect(
        await http.runWithClient(
          () => cloud.pushPurchaseToCloud(id),
          () => MockClient(server),
        ),
        false,
      );
      expect(
        (await AppDatabase.instance.db.query(
          'purchases',
          where: 'id=?',
          whereArgs: [id],
        )).single['sync_error'],
        'failed',
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      await ThisBranch.save(
        const ShopBranch(id: 'different', nameEn: 'Different'),
      );
      expect(
        await http.runWithClient(
          () => cloud.pushPurchaseToCloud(id),
          () => MockClient(server),
        ),
        true,
      );
      expect(applied, 1);
      expect((await PurchaseService().byId(id))!.syncStatus, 'synced');
      expect(
        (await AppDatabase.instance.db.query(
          'purchases',
          where: 'id=?',
          whereArgs: [id],
        )).single['sync_error'],
        isNull,
      );
      expect(
        (await AppDatabase.instance.db.query('products')).single['stock_qty'],
        14,
      );
    },
  );
  test(
    'wrong ACK and missing server protocol preserve pending receipt',
    () async {
      final id = await receive();
      var calls = 0;
      Future<http.Response> server(http.Request req) async {
        if (req.url.path.endsWith('getShopCapacity')) {
          return http.Response('{"result":{}}', 200);
        }
        calls++;
        return http.Response('{}', 200);
      }

      expect(
        await http.runWithClient(
          () => cloud.pushPurchaseToCloud(id),
          () => MockClient(server),
        ),
        false,
      );
      expect(calls, 0);
      expect((await PurchaseService().byId(id))!.syncStatus, 'pending');
      await http.runWithClient(
        () async {
          expect(await cloud.pushPurchaseToCloud(id), false);
        },
        () => MockClient((req) async {
          if (req.url.path.endsWith('getShopCapacity')) {
            return http.Response(
              '{"result":{"supportedStockProtocols":["idempotent-purchase-receipts-v1"]}}',
              200,
            );
          }
          final data = (jsonDecode(req.body) as Map)['data'] as Map;
          return http.Response(
            jsonEncode({
              'result': {...receipt(data), 'currency': 'JOD'},
            }),
            200,
          );
        }),
      );
      expect((await PurchaseService().byId(id))!.syncStatus, 'pending');
    },
  );
  test(
    'known deleted SKU patch cannot recreate; full catalogue quarantines scan while retaining history and edits',
    () async {
      await AppDatabase.instance.db.update(
        'products',
        {'sync_status': 'pending', 'name': 'Unsynced edit'},
        where: 'id=?',
        whereArgs: [product],
      );
      final products = ProductService(cloud);
      expect(await products.findByBarcode('barcode'), isNotNull);
      await http.runWithClient(
        () async {
          expect((await cloud.pushProductToCloud(product)).success, false);
        },
        () => MockClient((req) async {
    if (req.method == 'GET' && req.url.path.contains('/shops/')) {
      return http.Response(jsonEncode({'fields': encodeFirestoreFields({'currencyConfig': {'baseCurrency': 'USD'}})}), 200);
    }
          expect(req.method, 'GET');
          expect(req.url.path.endsWith('/products/flour'), true);
          return http.Response('{}', 404);
        }),
      );
      expect(await products.findByBarcode('barcode'), isNull);
      expect(
        (await AppDatabase.instance.db.query('products')).single['name'],
        'Unsynced edit',
      );
      await http.runWithClient(() async {
        expect((await cloud.syncProductsFromCloud()).success, true);
      }, () => MockClient((req) async => req.method == 'GET' && req.url.path.contains('/shops/') ? http.Response(jsonEncode({'fields': encodeFirestoreFields({'currencyConfig': {'baseCurrency':'USD'}})}),200) : http.Response('[]', 200)));
      expect(
        (await AppDatabase.instance.db.query('products')).single['sync_status'],
        'pending',
      );
      expect(await products.listProducts(), isEmpty);
    },
  );
  test(
    'purchase decimal products sum before currency rounding and keep raw costs',
    () {
      expect(
        purchaseTotal([
          const PurchaseItem(
            productId: 'x',
            name: 'x',
            qty: 1.005,
            unitCost: 2,
          ),
        ], decimalPlaces: 2),
        2.01,
      );
      expect(
        purchaseTotal([
          const PurchaseItem(
            productId: 'x',
            name: 'x',
            qty: 0.1,
            unitCost: 0.005,
          ),
          const PurchaseItem(
            productId: 'y',
            name: 'y',
            qty: 0.1,
            unitCost: 0.005,
          ),
        ], decimalPlaces: 3),
        0.001,
      );
    },
  );
  test(
    'global inventory ignores a saved location and unknown historical currency cannot mutate local stock',
    () async {
      await ThisBranch.save(
        const ShopBranch(id: 'location', nameEn: 'Location'),
      );
      final id = await receive();
      final receipt = (await PurchaseService().byId(id))!;
      expect(receipt.branchId, isNull);
      expect(receipt.inventoryMode, 'global');
      await AppDatabase.instance.db.insert('purchases', {
        'cloud_id': 'historic',
        'status': 'ordered',
        'created_at': DateTime.now().toIso8601String(),
        'items': '[]',
      });
      final old =
          (await AppDatabase.instance.db.query(
            'purchases',
            where: 'cloud_id=?',
            whereArgs: ['historic'],
          )).single;
      await expectLater(
        PurchaseService().receive(id: old['id'] as int, items: receipt.items),
        throwsStateError,
      );
      expect(
        (await AppDatabase.instance.db.query('products')).single['stock_qty'],
        14,
      );
    },
  );
  test(
    'receipt response cannot acknowledge an edit made while the request was in flight',
    () async {
      final id = await receive();
      await http.runWithClient(
        () async {
          expect(await cloud.pushPurchaseToCloud(id), false);
        },
        () => MockClient((req) async {
          if (req.url.path.endsWith('getShopCapacity')) {
            return http.Response(
              '{"result":{"supportedStockProtocols":["idempotent-purchase-receipts-v1"]}}',
              200,
            );
          }
          final data = (jsonDecode(req.body) as Map)['data'] as Map;
          await AppDatabase.instance.db.update(
            'purchases',
            {'note': 'concurrent edit'},
            where: 'id=?',
            whereArgs: [id],
          );
          return http.Response(jsonEncode({'result': receipt(data)}), 200);
        }),
      );
      final pending = (await PurchaseService().byId(id))!;
      expect(pending.syncStatus, 'pending');
      expect(pending.note, 'concurrent edit');
    },
  );
  test(
    'prelink absolute stock edit preserves a safe new SKU baseline',
    () async {
      await PreferencesService().setString('cloud_sync_shop_id', '');
      final id = await AppDatabase.instance.db.insert('products', {
        'name': 'Offline',
        'sell_price': 1,
        'sku': 'OFF',
        'barcode': '',
        'stock_qty': 5,
        'initial_stock_quantity': 5,
        'initial_stock_mode': 'global',
        'sync_status': 'pending',
      });
      final row =
          (await AppDatabase.instance.db.query(
            'products',
            where: 'id=?',
            whereArgs: [id],
          )).single;
      await ProductService(
        CloudSyncService(),
      ).update(ProductEntity.fromMap(row).copyWith(stockQty: 7));
      final updated =
          (await AppDatabase.instance.db.query(
            'products',
            where: 'id=?',
            whereArgs: [id],
          )).single;
      expect(updated['initial_stock_quantity'], 7);
      expect(updated['stock_qty'], 7);
    },
  );
}
