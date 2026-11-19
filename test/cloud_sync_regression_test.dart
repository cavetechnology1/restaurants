import 'support/isolated_legacy_shops_fixture.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Cloud extends IsolatedLegacyShopsProtocol {
  @override
  Future<bool> isSyncEnabled() async => true;
  @override
  Future<void> verifySyncClock() async {}
}

class _RecoveredUpload extends _Cloud {
  int attempts = 0;
  @override
  Future<CloudSyncResult> pushAllLocalProductEdits({
    SyncProgressCallback? onProgress,
  }) async {
    return CloudSyncResult(
      success: ++attempts > 1,
      error: attempts == 1 ? 'SYNC_INCOMPLETE' : null,
    );
  }
}

Map<String, Object?> _doc(
  String collection,
  String id,
  Map<String, Object?> fields,
) => {
  'document': {
    'name': 'projects/test/databases/(default)/documents/$collection/$id',
    'fields': encodeFirestoreFields(fields),
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late _Cloud cloud;
  late Map<String, List<Map<String, Object?>>> docs;
  late List<String> queries;
  Map<String, Object?> currencyConfig = {};
  List<Map<String, Object?>> globalCurrencies = [];
  Map<String, Object?> shopSettings = {};
  String? failing;
  Completer<void>? productGate;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_sync_regression_');
    PathProviderPlatform.instance = _Paths(temp.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    seedLegacySecrets({
      'cloud_sync_id_token': 'h.eyJ1c2VyX2lkIjoib3duZXIifQ.s',
    });
    await prefs.setString('cloud_sync_shop_id', 's1');
    await prefs.setString('cloud_sync_id_token', 'token');
    await prefs.setString(
      'cloud_sync_token_expiry',
      DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
    );
    cloud = _Cloud();
    queries = [];
    failing = null;
    productGate = null;
    currencyConfig = {};
    globalCurrencies = [];
    shopSettings = {};
    docs = {
      'currencies': [
        _doc('currencies', 'usd', {
          'code': 'USD',
          'isActive': true,
          'isBase': true,
          'exchangeRate': 1.0,
        }),
        // Still referenced by existing products, despite being inactive.
        _doc('currencies', 'lbp', {
          'code': 'LBP',
          'isActive': false,
          'isBase': false,
          'exchangeRate': 89500.0,
        }),
      ],
      'categories': [
        _doc('categories', 'c1', {'name': 'Tobacco'}),
      ],
      'products': [
        _doc('products', 'p1', {
          'name': 'معسل تفاحتين',
          'price': 7.0,
          'currency': 'LBP',
          'categoryId': 'c1',
          'isAvailable': true,
        }),
      ],
    };
    // Imported data should not appear as edits waiting to upload.
    await AppDatabase.instance.db.update('currencies', {
      'sync_status': 'synced',
    });
  });

  tearDown(() async {
    CloudSyncService.activity.value = const CloudSyncActivity();
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  MockClient client() => MockClient((request) async {
    if (request.url.host == 'images.example.test') {
      return http.Response('', 503);
    }
    if (request.method == 'GET' &&
        request.url.path.endsWith('/globalCurrencies')) {
      return http.Response(
        jsonEncode({
          'documents': [for (final row in globalCurrencies) row['document']],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    if (request.method == 'GET' && request.url.path.endsWith('/shops/s1')) {
      return http.Response(
        jsonEncode({
          'fields': encodeFirestoreFields({
            if (currencyConfig.isNotEmpty) 'currencyConfig': currencyConfig,
            ...shopSettings,
          }),
        }),
        200,
      );
    }
    if (request.url.path.endsWith(':runQuery')) {
      final query = (jsonDecode(request.body) as Map)['structuredQuery'] as Map;
      final collection =
          (query['from'] as List).first['collectionId'] as String;
      queries.add(collection);
      if (collection == 'products' && productGate != null) {
        await productGate!.future;
      }
      if (collection == failing) return http.Response('{}', 503);
      if (collection == 'currencies') {
        // A single shop filter also retrieves inactive referenced currencies.
        expect(query['where']['fieldFilter']['field']['fieldPath'], 'shopId');
      }
      return http.Response(
        jsonEncode(
          (docs[collection] ?? [])
              .take((query['limit'] as int?) ?? (docs[collection]?.length ?? 0))
              .toList(),
        ),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    if (request.method == 'PATCH' || request.method == 'POST') {
      return http.Response(jsonEncode({'name': 'documents/test'}), 200);
    }
    return http.Response(jsonEncode({'fields': {}}), 200);
  });

  test(
    'shop settings pull explicit false and retain absent local options',
    () async {
      final prefs = PreferencesService();
      await prefs.setBool('stock_validation_enabled', true);
      await prefs.setBool('shift_feature_enabled', true);
      shopSettings = {
        'posSettings': {
          'stockValidationEnabled': false,
          'productCodeMode': 'optional',
        },
      };
      final result = await http.runWithClient(
        () => cloud.syncShopProfile(),
        client,
      );
      expect(result.success, isTrue);
      expect(await prefs.getBool('stock_validation_enabled'), isFalse);
      expect(await prefs.getBool('shift_feature_enabled'), isTrue);
      expect(await prefs.getString('product_code_mode'), 'optional');
    },
  );
  test('common USD-anchor rates normalize to a non-USD shop base', () async {
    docs['currencies'] = [];
    currencyConfig = {
      'baseCurrency': 'JOD',
      'activeCurrencies': ['JOD', 'USD', 'EUR'],
      'customRates': {'JOD': 0.71, 'EUR': 0.92},
    };
    globalCurrencies = [
      _doc('globalCurrencies', 'USD', {
        'code': 'USD',
        'name': 'Dollar',
        'defaultExchangeRate': 1.0,
      }),
      _doc('globalCurrencies', 'JOD', {
        'code': 'JOD',
        'name': 'Dinar',
        'defaultExchangeRate': 0.709,
        'decimalPlaces': 3,
      }),
      _doc('globalCurrencies', 'EUR', {
        'code': 'EUR',
        'name': 'Euro',
        'defaultExchangeRate': 0.9,
      }),
    ];
    final result = await http.runWithClient(
      cloud.syncCurrenciesFromCloud,
      client,
    );
    expect(result.success, true, reason: result.error);
    final rows = await AppDatabase.instance.db.query('currencies');
    final rates = {
      for (final row in rows)
        row['code']: (row['rate_to_base'] as num).toDouble(),
    };
    expect(rates['JOD'], 1);
    expect(rates['USD'], closeTo(1 / 0.71, 1e-12));
    expect(rates['EUR'], closeTo(0.92 / 0.71, 1e-12));
    final currencies = rows.map(CurrencyEntity.fromMap).toList();
    expect(
      convertAmountStrict(
        amount: 1,
        fromCode: 'USD',
        toCode: 'JOD',
        currencies: currencies,
      ),
      closeTo(0.71, 1e-12),
    );
    expect(
      convertAmountStrict(
        amount: 1,
        fromCode: 'USD',
        toCode: 'EUR',
        currencies: currencies,
      ),
      closeTo(0.92, 1e-12),
    );
  });
  test(
    'missing common-anchor base rate rejects atomically without changing saved currency basis',
    () async {
      docs['currencies'] = [];
      currencyConfig = {
        'baseCurrency': 'JOD',
        'activeCurrencies': ['USD', 'JOD'],
        'customRates': {'JOD': 0},
      };
      globalCurrencies = [
        _doc('globalCurrencies', 'USD', {
          'code': 'USD',
          'defaultExchangeRate': 1,
        }),
      ];
      final before = await AppDatabase.instance.db.query('currencies');
      final profile = await AppDatabase.instance.db.query('shop_profile');
      final result = await http.runWithClient(
        cloud.syncCurrenciesFromCloud,
        client,
      );
      expect(result.success, false);
      expect(result.error, startsWith('MISSING_CURRENCY:'));
      expect(await AppDatabase.instance.db.query('currencies'), before);
      expect(await AppDatabase.instance.db.query('shop_profile'), profile);
    },
  );

  test('profile upload does not read or write shop currency', () async {
    final requests = <http.Request>[];
    final result = await http.runWithClient(
      cloud.pushShopProfileToCloud,
      () => MockClient((request) async {
        requests.add(request);
        return http.Response('{}', 200);
      }),
    );
    expect(result, isTrue);
    expect(requests, hasLength(1));
    final request = requests.single;
    expect(request.method, 'PATCH');
    expect(request.url.path, endsWith('/shops/s1'));
    final mask = request.url.queryParametersAll['updateMask.fieldPaths']!;
    expect(
      mask.any(
        (path) =>
            path == 'currencyConfig' || path.startsWith('currencyConfig.'),
      ),
      isFalse,
    );
    final fields = (jsonDecode(request.body) as Map)['fields'] as Map;
    expect(fields.containsKey('currencyConfig'), isFalse);
  });

  test(
    'a local edit during profile download survives the cloud response',
    () async {
      final result = await http.runWithClient(
        () => cloud.syncShopProfile(),
        () => MockClient((request) async {
          await cloud.saveShopPosSetting('stockValidationEnabled', false);
          return http.Response(
            jsonEncode({
              'fields': encodeFirestoreFields({
                'posSettings': {'stockValidationEnabled': true},
              }),
            }),
            200,
          );
        }),
      );
      expect(result.success, isTrue);
      expect(
        await PreferencesService().getBool('stock_validation_enabled'),
        isFalse,
      );
      expect(await cloud.getTotalPendingCount(), 1);
    },
  );

  test(
    'offline settings remain pending on failure and masked upload retries',
    () async {
      await cloud.saveShopPosSetting('stockValidationEnabled', false);
      final prefs = PreferencesService();
      expect(await prefs.getBool('stock_validation_enabled'), isFalse);
      expect(await cloud.getTotalPendingCount(), 1);
      final failed = await http.runWithClient(
        () => cloud.syncShopProfile(),
        () => MockClient((_) async => http.Response('{}', 503)),
      );
      expect(failed.success, isFalse);
      expect(await cloud.getTotalPendingCount(), 1);
      final sent = await http.runWithClient(
        () => cloud.pushPendingShopSettings(),
        () => MockClient((request) async {
          expect(request.method, 'PATCH');
          expect(request.url.queryParametersAll['updateMask.fieldPaths'], [
            'posSettings.stockValidationEnabled',
          ]);
          final fields =
              (jsonDecode(request.body) as Map)['fields']
                  as Map<String, dynamic>;
          expect(decodeFirestoreFields(fields), {
            'posSettings': {'stockValidationEnabled': false},
          });
          return http.Response('{}', 200);
        }),
      );
      expect(sent.success, isTrue);
      expect(await cloud.getTotalPendingCount(), 0);
    },
  );

  test(
    'failed product images report incomplete sync while records still import',
    () async {
      final fields =
          docs['products']!.single['document'] as Map<String, Object?>;
      (fields['fields'] as Map<String, dynamic>)['imageUrl'] = {
        'stringValue': 'https://images.example.test/product.png',
      };
      final result = await http.runWithClient(() => cloud.fullSync(), client);
      expect(result.success, isFalse);
      expect(result.failures['products'], contains('product image'));
      expect(await AppDatabase.instance.db.query('products'), hasLength(1));
      expect(await cloud.getSyncFailures(), isNotEmpty);
      (fields['fields'] as Map<String, dynamic>).remove('imageUrl');
      final retry = await http.runWithClient(() => cloud.fullSync(), client);
      expect(retry.success, isTrue);
      expect(await cloud.getSyncFailures(), isEmpty);
    },
  );

  test(
    'Full Sync imports currency and category dependencies before the LBP product',
    () async {
      final result = await http.runWithClient(() => cloud.fullSync(), client);
      expect(
        result.success,
        isTrue,
        reason: '${result.failures} ${result.error}',
      );
      expect(
        queries.indexOf('currencies'),
        lessThan(queries.indexOf('products')),
      );
      expect(
        queries.indexOf('categories'),
        lessThan(queries.indexOf('products')),
      );
      final products = await AppDatabase.instance.db.query('products');
      expect(products.single['currency_code'], 'LBP');
      expect(products.single['category_id'], isNotNull);
      expect(await cloud.getTotalPendingCount(), 0);
      expect(await cloud.getLastFullSync(), isNotNull);
    },
  );

  test(
    'standalone product sync fetches a missing currency before inserting',
    () async {
      final result = await http.runWithClient(
        () => cloud.syncProductsFromCloud(),
        client,
      );
      expect(result.success, isTrue);
      expect(result.count, 1);
      expect(
        (await AppDatabase.instance.db.query(
          'products',
        )).single['currency_code'],
        'LBP',
      );
    },
  );

  test(
    'unknown currency reports an incomplete pull and imports other products',
    () async {
      docs['currencies'] = [];
      docs['products']!.add(
        _doc('products', 'p2', {
          'name': 'Water',
          'price': 1.0,
          'currency': 'USD',
          'isAvailable': true,
        }),
      );
      final result = await http.runWithClient(
        () => cloud.syncProductsFromCloud(),
        client,
      );
      expect(result.success, isFalse);
      expect(result.error, 'MISSING_CURRENCY:LBP');
      expect(result.count, 1);
      expect(
        (await AppDatabase.instance.db.query('products')).single['name'],
        'Water',
      );
      expect(await cloud.getLastProductSync(), isNull);
    },
  );

  test(
    'failed product pull is persisted and never reported as full success',
    () async {
      failing = 'products';
      final result = await http.runWithClient(() => cloud.fullSync(), client);
      expect(result.success, isFalse);
      expect(result.failures.keys, contains('products'));
      expect(result.pendingCount, 0); // Failed downloads must also be visible.
      expect(await cloud.getLastFullSync(), isNull);
      expect((await cloud.getSyncFailures()).keys, contains('products'));
      expect(queries, contains('customers')); // Other operations still run.
    },
  );

  test(
    'overlapping manual and background sync share a run and progress',
    () async {
      productGate = Completer<void>();
      await http.runWithClient(() async {
        final first = cloud.fullSync();
        while (!queries.contains('products')) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        final progress = <String>[];
        final second = _Cloud().fullSync(
          onStepProgress: (_, __, label) => progress.add(label),
        );
        expect(CloudSyncService.fullSyncRunning, isTrue);
        productGate!.complete();
        final results = await Future.wait([first, second]);
        expect(results.every((result) => result.success), isTrue);
        expect(queries.where((query) => query == 'products'), hasLength(2));
        expect(progress, contains('products'));
        expect(CloudSyncService.activity.value.running, isFalse);
      }, client);
    },
  );
  test(
    'local product edits survive a failed upload followed by a pull',
    () async {
      await AppDatabase.instance.db.insert('products', {
        'name': 'Local edit',
        'sku': 'P1',
        'barcode': '',
        'sell_price': 12.0,
        'currency_code': 'USD',
        'cloud_id': 'p1',
        'sync_status': 'pending',
      });
      final result = await http.runWithClient(
        () => cloud.syncProductsFromCloud(),
        client,
      );
      expect(result.success, isTrue);
      final local = (await AppDatabase.instance.db.query('products')).single;
      expect(local['name'], 'Local edit');
      expect(local['sell_price'], 12.0);
      expect(local['sync_status'], 'pending');
    },
  );

  test('private cost upload failure keeps the product pending', () async {
    await AppDatabase.instance.db.insert('products', {
      'name': 'Water',
      'sku': 'P1',
      'barcode': '',
      'sell_price': 1.0,
      'currency_code': 'USD',
      'cloud_id': 'p1',
      'sync_status': 'pending',
    });
    final result = await http.runWithClient(
      () => cloud.pushAllLocalProductEdits(),
      () => MockClient(
        (request) async => http.Response(
          '{}',
          request.url.path.contains('/productCosts/') ? 503 : 200,
        ),
      ),
    );
    expect(result.success, isFalse);
    expect(await cloud.getTotalPendingCount(), 1);
  });

  test(
    'a recovered upload in the same pass does not leave a false warning',
    () async {
      final result = await http.runWithClient(
        () => _RecoveredUpload().fullSync(),
        client,
      );
      expect(result.success, isTrue);
      expect(result.failures, isEmpty);
      expect(await cloud.getSyncFailures(), isEmpty);
    },
  );

  test('a successful retry clears persisted download failures', () async {
    failing = 'products';
    await http.runWithClient(() => cloud.fullSync(), client);
    failing = null;
    final result = await http.runWithClient(() => cloud.fullSync(), client);
    expect(result.success, isTrue);
    expect(await cloud.getSyncFailures(), isEmpty);
  });

  test(
    'product currencies automatically import from the global catalog',
    () async {
      docs['currencies'] = [];
      currencyConfig = {
        'baseCurrency': 'USD',
        'activeCurrencies': ['USD'],
      };
      globalCurrencies = [
        _doc('globalCurrencies', 'USD', {
          'code': 'USD',
          'defaultExchangeRate': 1,
        }),
        _doc('globalCurrencies', 'LBP', {
          'code': 'LBP',
          'name': 'Lebanese Pound',
          'defaultExchangeRate': 89500,
          'decimalPlaces': 0,
          'symbolPosition': 'after',
        }),
      ];
      final result = await http.runWithClient(() => cloud.fullSync(), client);
      expect(result.success, isTrue, reason: '${result.failures}');
      final lbp =
          (await AppDatabase.instance.db.query(
            'currencies',
            where: 'code = ?',
            whereArgs: ['LBP'],
          )).single;
      expect(lbp['rate_to_base'], 89500.0);
      expect(lbp['decimal_places'], 0);
      expect(lbp['sync_status'], 'synced');
      expect(
        (await AppDatabase.instance.db.query(
          'products',
        )).single['currency_code'],
        'LBP',
      );
    },
  );

  test(
    'explicit shop-relative currency records take precedence over common-anchor defaults',
    () async {
      currencyConfig = {
        'baseCurrency': 'USD',
        'activeCurrencies': ['USD', 'LBP'],
        'customRates': {'LBP': 90000.0},
      };
      globalCurrencies = [
        _doc('globalCurrencies', 'LBP', {
          'code': 'LBP',
          'defaultExchangeRate': 89500,
        }),
      ];
      final result = await http.runWithClient(
        () => cloud.syncCurrenciesFromCloud(),
        client,
      );
      expect(result.success, isTrue);
      expect(
        (await AppDatabase.instance.db.query(
          'currencies',
          where: 'code = ?',
          whereArgs: ['LBP'],
        )).single['rate_to_base'],
        89500.0,
      );
    },
  );
  test(
    'the catalog imports all currencies but only selected codes appear at the till',
    () async {
      currencyConfig = {
        'baseCurrency': 'USD',
        'activeCurrencies': ['USD'],
      };
      globalCurrencies = [
        _doc('globalCurrencies', 'USD', {
          'code': 'USD',
          'defaultExchangeRate': 1,
        }),
        _doc('globalCurrencies', 'LBP', {
          'code': 'LBP',
          'defaultExchangeRate': 89500,
        }),
        _doc('globalCurrencies', 'EUR', {
          'code': 'EUR',
          'defaultExchangeRate': 0.92,
        }),
      ];
      await http.runWithClient(() => cloud.syncCurrenciesFromCloud(), client);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(
        (await container.read(
          currencyListProvider.future,
        )).map((currency) => currency.code),
        containsAll(['USD', 'LBP', 'EUR']),
      );
      expect(
        (await container.read(
          activeCurrencyListProvider.future,
        )).map((currency) => currency.code),
        ['USD'],
      );
      await PreferencesService().setString('pos_display_currency', 'EUR');
      expect(await container.read(posDisplayCurrencyProvider.future), isNull);
    },
  );

  test(
    'orders older than the previous sync and beyond 200 still import when missing locally',
    () async {
      final old = DateTime.utc(2026, 1, 1);
      docs['orders'] = [
        for (var i = 0; i < 205; i++)
          _doc('orders', 'o$i', {
            'shopId': 's1',
            'source': 'web',
            'invoiceId': 'WEB$i',
            'createdAt': old,
            'updatedAt': old,
            'status': 'completed',
            'totalAmount': 1.0,
            'subtotal': 1.0,
            'paidAmount': 1.0,
            'items': [],
          }),
      ];
      await PreferencesService().setString(
        'cloud_sync_last_order_sync',
        DateTime.now().toIso8601String(),
      );
      final result = await http.runWithClient(
        () => cloud.syncOrdersFromCloud(),
        client,
      );
      expect(result.success, isTrue, reason: result.error);
      expect(result.count, 205);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(205));
    },
  );

  test('purchases beyond the old 200 row limit all import', () async {
    docs['purchases'] = [
      for (var i = 0; i < 205; i++)
        _doc('purchases', 'p$i', {
          'status': 'ordered',
          'supplierName': 'Supplier',
          'createdAt': DateTime.utc(2026, 1, 1),
          'items': [],
          'total': 0.0,
        }),
    ];
    final result = await http.runWithClient(
      () => cloud.syncPurchasesFromCloud(),
      client,
    );
    expect(result.success, isTrue, reason: result.error);
    expect(result.count, 205);
    expect(await AppDatabase.instance.db.query('purchases'), hasLength(205));
  });
  test(
    'customer edits never upload local credit limit as financial balance',
    () async {
      final db = AppDatabase.instance.db;
      final id = await db.insert('customers', {
        'name': 'Synthetic local',
        'credit_limit': 500,
        'cloud_id': 'audit-customer',
        'sync_status': 'pending',
      });
      Map<String, dynamic>? sent;
      Uri? uri;
      final result = await http.runWithClient(
        () => cloud.pushCustomerToCloud(id),
        () => MockClient((request) async {
          sent = jsonDecode(request.body) as Map<String, dynamic>;
          uri = request.url;
          return http.Response('{}', 200);
        }),
      );
      expect(result.success, true);
      expect((sent!['fields'] as Map).containsKey('balance'), false);
      expect((sent!['fields'] as Map).containsKey('creditLimit'), false);
      expect(uri!.query, isNot(contains('balance')));
      expect(
        (await db.query(
          'customers',
          where: 'id=?',
          whereArgs: [id],
        )).single['credit_limit'],
        500,
      );
    },
  );
  test('customer debt pull never becomes local credit limit', () async {
    final db = AppDatabase.instance.db;
    final id = await db.insert('customers', {
      'name': 'Synthetic local',
      'credit_limit': 500,
      'cloud_id': 'audit-customer',
      'sync_status': 'synced',
    });
    docs['customers'] = [
      _doc('customers', 'audit-customer', {
        'name': 'Synthetic updated',
        'balance': 123,
        'totalSpent': 77,
        'totalOrders': 2,
      }),
      _doc('customers', 'audit-new', {'name': 'Synthetic new', 'balance': 999}),
    ];
    final result = await http.runWithClient(
      () => cloud.syncCustomersFromCloud(),
      client,
    );
    expect(result.success, true);
    expect(
      (await db.query(
        'customers',
        where: 'id=?',
        whereArgs: [id],
      )).single['credit_limit'],
      500,
    );
    expect(
      (await db.query(
        'customers',
        where: 'cloud_id=?',
        whereArgs: ['audit-new'],
      )).single['credit_limit'],
      isNull,
    );
  });
  test('pulled order keeps immutable currency precision', () async {
    docs['orders'] = [
      _doc('orders', 'audit-order', {
        'shopId': 's1',
        'invoiceId': 'AUDIT-1',
        'source': 'web-whatsapp',
        'currency': 'JOD',
        'currencyDecimalPlaces': 3,
        'totalAmount': 1.001,
        'paidAmount': 1,
        'dueAmount': 0.001,
        'status': 'partially_paid',
      }),
    ];
    final result = await http.runWithClient(
      () => cloud.syncOrdersFromCloud(),
      client,
    );
    expect(result.success, true);
    expect(
      (await AppDatabase.instance.db.query(
        'orders',
        where: 'cloud_id=?',
        whereArgs: ['audit-order'],
      )).single['currency_decimal_places'],
      3,
    );
  });
  test(
    'legacy offline due without a journal is never embedded or resent',
    () async {
      final db = AppDatabase.instance.db;
      final customerId = await db.insert('customers', {
        'name': 'Synthetic Customer',
        'cloud_id': 'audit-customer',
      });
      final productId = await db.insert('products', {
        'name': 'Synthetic Product',
        'sku': 'AUDIT',
        'barcode': 'AUDIT',
        'sell_price': 1,
        'cost_price': 0,
        'stock_qty': 10,
        'currency_code': 'USD',
        'cloud_id': 'audit-product',
      });
      final product = ProductEntity.fromMap(
        (await db.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).single,
      );
      // This NEW fixture sale uses an explicit known physical currency.
      await db.insert('currencies', {
        'code': 'LBP',
        'name': 'Fictional LBP',
        'symbol': 'LBP',
        'rate_to_base': 90000.0,
        'decimal_places': 0,
      });
      final orders = OrderService();
      final stale = await orders.createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 1)],
        userId: 1,
        customerId: customerId,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0.2,
        paymentMethod: 'card',
        currencyCode: 'USD',
        exchangeRate: 1,
        tenderRows: const [
          OrderTenderEntity(
            id: 0,
            orderId: 0,
            kind: 'tender',
            currencyCode: 'USD',
            amount: 0.1,
            amountInBase: 0.1,
          ),
          OrderTenderEntity(
            id: 0,
            orderId: 0,
            kind: 'tender',
            currencyCode: 'LBP',
            amount: 9000,
            amountInBase: 0.1,
          ),
        ],
      );
      final paymentId = await orders.recordDuePayment(
        orderId: stale.id,
        amount: 0.8,
        method: 'cash',
        userId: 1,
        operationId: 'offline-first-upload',
      );
      await db.delete(
        'exact_wire_intents',
        where: 'kind=? AND local_id=?',
        whereArgs: ['order-payment', paymentId],
      );
      var networkWrites = 0;
      final items = await orders.getItems(stale.id);
      final tenders = await orders.getTenders(stale.id);
      final result = await http.runWithClient(
        () => cloud.pushOrderToCloud(stale, items, tenders),
        () => MockClient((request) async {
          if (request.method != 'GET') networkWrites++;
          return http.Response('{}', 404);
        }),
      );
      expect(result.success, false);
      expect(result.error, 'ORDER_RECONCILIATION_REQUIRED');
      expect(networkWrites, 0);
      expect((await orders.getById(stale.id))!.paidAmount, 1);
      expect(
        (await db.query(
          'orders',
          where: 'id=?',
          whereArgs: [stale.id],
        )).single['sync_status'],
        'pending',
      );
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
  test('due remains pending when the cloud order does not yet exist', () async {
    final db = AppDatabase.instance.db;
    final orderId = await db.insert('orders', {
      'receipt_number': 'AUDIT-PENDING',
      'user_id': 1,
      'subtotal': 1,
      'total_amount': 1,
      'paid_amount': 1,
      'due_amount': 0,
      'cloud_id': 'audit-order',
    });
    final paymentId = await db.insert('due_payments', {
      'order_id': orderId,
      'amount': 1,
      'method': 'cash',
      'user_id': 1,
    });
    final sent = await http.runWithClient(
      () => cloud.pushDuePaymentToCloud(
        orderId: orderId,
        localPaymentId: paymentId,
        amount: 1,
        method: 'cash',
        userId: 1,
      ),
      () => MockClient((_) async => http.Response('{}', 404)),
    );
    expect(sent, false);
    expect(
      (await db.query(
        'due_payments',
        where: 'id=?',
        whereArgs: [paymentId],
      )).single['sync_status'],
      'pending',
    );
  });
}
