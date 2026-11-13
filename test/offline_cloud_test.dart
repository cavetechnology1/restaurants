import 'package:flutter_secure_storage/flutter_secure_storage.dart';
// With no internet at all, a signed-in, shop-linked computer keeps
// selling, and every online-only action fails with the one "no internet"
// result the app shows in the owner's language - never a crash or a raw
// socket error.
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/features/shared/cloud_error.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

/// Every connection fails, like a computer with the cable out.
class _Offline extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory =
            (uri, _, _) => Future.error(const SocketException('offline'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late CloudSyncService cloud;

  setUp(() async {
    HttpOverrides.global = _Offline();
    temp = await Directory.systemTemp.createTemp('cave_offline_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    FlutterSecureStorage.setMockInitialValues({
      'cloud_sync_id_token': 'x.eyJ1c2VyX2lkIjoidTEifQ.x',
      'cloud_sync_refresh_token': 'r',
    });
    // Signed in and linked earlier, while online.
    await prefs.setString('cloud_sync_email', 'rita@example.com');
    await prefs.setString('cloud_sync_id_token', 'x.eyJ1c2VyX2lkIjoidTEifQ.x');
    await prefs.setString('cloud_sync_refresh_token', 'r');
    await prefs.setString(
      'cloud_sync_token_expiry',
      DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
    );
    await prefs.setString('cloud_sync_shop_id', 'shop1');
    cloud = CloudSyncService();
  });

  tearDown(() async {
    HttpOverrides.global = null;
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  test('online-only actions fail with NETWORK_UNAVAILABLE', () async {
    expect((await cloud.fetchShopDocument()).error, CloudUnreachable.code);
    expect(
      (await cloud.saveShopDocument({'phoneNumber': '1'})).error,
      CloudUnreachable.code,
    );
    expect((await cloud.fetchAccountDetails()).error, CloudUnreachable.code);
    expect(
      (await cloud.saveAccountDetails(displayName: 'Rita')).error,
      CloudUnreachable.code,
    );
    expect(
      (await cloud.signIn('rita@example.com', 'secret-pass')).error,
      CloudUnreachable.code,
    );
    await expectLater(
      cloud.fetchShopPlans('shop1'),
      throwsA(isA<CloudUnreachable>()),
    );
    await expectLater(
      cloud.fetchShopPayments('shop1'),
      throwsA(isA<CloudUnreachable>()),
    );
    await expectLater(
      cloud.cancelPendingPayment('p1'),
      throwsA(isA<CloudUnreachable>()),
    );
    expect(
      (await cloud.fetchGlobalDiscountCode('WELCOME')).error,
      CloudUnreachable.code,
    );
  });

  test('the owner reads "no internet" in their language', () async {
    final en = AppLocalizations(const Locale('en'));
    final ar = AppLocalizations(const Locale('ar'));
    await en.load();
    await ar.load();
    expect(cloudErrorText(en, CloudUnreachable.code), contains('No internet'));
    expect(cloudErrorText(ar, CloudUnreachable.code), contains('الإنترنت'));
    expect(
      cloudErrorText(en, 'CURRENCY_PRECISION_RECONCILIATION_REQUIRED'),
      contains('stay saved'),
    );
    expect(
      cloudErrorText(ar, 'CURRENCY_PRECISION_RECONCILIATION_REQUIRED'),
      contains('محفوظة'),
    );
    expect(
      cloudErrorText(en, 'Incorrect email or password.'),
      'Incorrect email or password.',
    );
    expect(
      cloudErrorText(ar, 'Please sign in first.'),
      contains('سجّل الدخول'),
    );
    // Raw technical text never reaches the owner.
    expect(
      cloudErrorText(en, 'FormatException: Unexpected character {"a":1}'),
      'Something went wrong. Please try again.',
    );
  });

  for (final linked in [false, true]) {
    test(
      'selling works offline (${linked ? 'linked shop' : 'no account or shop'}) and journals stock',
      () async {
        if (!linked) {
          FlutterSecureStorage.setMockInitialValues({});
          final prefs = PreferencesService();
          for (final key in [
            'cloud_sync_email',
            'cloud_sync_id_token',
            'cloud_sync_refresh_token',
            'cloud_sync_token_expiry',
            'cloud_sync_shop_id',
          ]) {
            await prefs.setString(key, '');
          }
          cloud = CloudSyncService();
          expect(await LicenseService().isRegistered(), isFalse);
          expect(
            await LicenseService().canCreateLocally('products', 100),
            isTrue,
          );
          expect(
            await LicenseService().canCreateLocally('customers', 100),
            isTrue,
          );
        }
        await AppDatabase.instance.db.update('shop_profile', {
          'track_stock': 1,
        }, where: 'id = 1');
        final products = ProductService(cloud);
        final p = await products.create(
          const ProductEntity(
            id: 0,
            name: 'Water',
            sku: 'W',
            barcode: '1',
            costPrice: 0.2,
            sellPrice: 0.5,
            stockQty: 10,
            lowStockThreshold: 1,
            currencyCode: 'USD',
          ),
        );
        final product = (await products.listProducts()).firstWhere(
          (x) => x.id == p.id,
        );
        final userId =
            (await AppDatabase.instance.db.query('users', limit: 1)).first['id']
                as int;
        final sale = await OrderService().createOrder(
          items: [CartItem(product: product, qty: 2, unitPrice: 0.5)],
          userId: userId,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 1,
          paymentMethod: 'cash',
          currencyCode: 'USD',
          exchangeRate: 1,
        );
        expect(sale.id, greaterThan(0));
        expect(sale.cloudId, startsWith('pos_'));
        expect(sale.cloudId, isNotNull);
        final rows = await AppDatabase.instance.db.query(
          'orders',
          where: 'id = ?',
          whereArgs: [sale.id],
        );
        expect(rows.single['sync_status'], 'pending');
        expect(sale.stockApplied, isTrue);
        expect((await cloud.pendingStockQuantities())[product.id], 2);
        expect(
          (await products.listProducts())
              .firstWhere((p) => p.id == product.id)
              .stockQty,
          8,
        );
        await AppDatabase.instance.db.update(
          'orders',
          {'sync_status': 'synced'},
          where: 'id = ?',
          whereArgs: [sale.id],
        );
        expect(await cloud.pendingStockQuantities(), isEmpty);
      },
    );
  }
}
