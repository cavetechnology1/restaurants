// Synthetic service-level acceptance only: database close/reopen is NOT an
// installer, native UI, OS restart, process crash, or hardware power-cut test.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/shop_service.dart';
import 'package:cave_restaurants/core/services/inventory_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _NoHttp extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Synthetic offline journey forbids HttpClient');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previousPaths;
  late HttpOverrides? previousHttp;
  late _NoHttp noHttp;
  setUp(() async {
    previousPaths = PathProviderPlatform.instance;
    previousHttp = HttpOverrides.current;
    noHttp = _NoHttp();
    HttpOverrides.global = noHttp;
    expect(() => HttpClient(), throwsStateError);
    expect(noHttp.attempts, 1, reason: 'Prove custom override is effective');
    noHttp.attempts = 0;
    root = await Directory.systemTemp.createTemp(
      'synthetic_restaurants_offline_sale_',
    );
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  });
  tearDown(() async {
    try {
      await AppDatabase.instance.close();
    } finally {
      PathProviderPlatform.instance = previousPaths;
      HttpOverrides.global = previousHttp;
      await root.delete(recursive: true);
    }
  });
  Future<void> reopen() async {
    await AppDatabase.instance.close();
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  }

  for (final shopName in [null, 'Synthetic Offline Restaurant']) {
    test(
      'offline setup, DB reopen, first sale and persisted stock; shopName=$shopName',
      () async {
        expect(PosProductBoundary.legacyShopsEnabled, false);
        final auth = AuthService();
        expect(await auth.isFirstRunSetupRequired(), true);
        final owner = await auth.completeFirstRunSetup(
          displayName: 'Synthetic Owner',
          username: 'offline-owner',
          password: '',
          signInMode: 'open',
          shopName: shopName,
        );
        expect(owner.role, 'owner');
        expect(await auth.localSignInMode(), 'open');
        expect(await auth.login('offline-owner', ''), isNull);
        expect((await auth.loginWithoutAuthentication())?.id, owner.id);
        if (shopName != null) {
          expect((await ShopService().getProfile()).name, shopName);
        }
        final profile = await ShopService().getProfile();
        final cloud = CloudSyncService();
        expect(await cloud.getLinkedShopId(), isNull);
        expect(await cloud.getLinkedEmail(), isNull);
        expect(await cloud.isSyncEnabled(), false);
        await reopen();
        final reopenedAuth = AuthService();
        expect(await reopenedAuth.isFirstRunSetupRequired(), false);
        expect(await reopenedAuth.localSignInMode(), 'open');
        expect((await reopenedAuth.loginWithoutAuthentication())?.id, owner.id);
        final users = await AppDatabase.instance.db.query('users');
        expect(users, hasLength(1));
        expect(users.single['username'], 'offline-owner');
        expect((await ShopService().getProfile()).name, profile.name);
        await InventoryService(CloudSyncService()).configureLocalTracking(
          actorId: owner.id,
          enabled: true,
          reviewed: true,
        );
        final products = ProductService(CloudSyncService());
        final created = await products.create(
          ProductEntity(
            id: 0,
            name: 'Synthetic menu item',
            sku: 'SYNTHETIC-ONLY',
            barcode: 'SYNTHETIC-ONLY',
            costPrice: 2,
            sellPrice: 5,
            stockQty: 10,
            lowStockThreshold: 1,
            currencyCode: profile.baseCurrency,
          ),
          actorId: owner.id,
        );
        expect(created.limitReached, false);
        expect(created.id, isNotNull);
        final product = (await products.findBySku('SYNTHETIC-ONLY'))!;
        final sale = await OrderService().createOrder(
          items: [CartItem(product: product, qty: 2, unitPrice: 5)],
          userId: owner.id,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 10,
          paymentMethod: 'cash',
          currencyCode: profile.baseCurrency,
          exchangeRate: 1,
        );
        expect(sale.totalAmount, 10);
        final before = await AppDatabase.instance.db.query('stock_movements');
        expect(before, isNotEmpty);
        await reopen();
        final db = AppDatabase.instance.db;
        final orders = await db.query('orders');
        expect(orders, hasLength(1));
        expect(orders.single['id'], sale.id);
        expect(orders.single['user_id'], owner.id);
        expect(orders.single['total_amount'], 10);
        expect(orders.single['paid_amount'], 10);
        expect(orders.single['due_amount'], 0);
        final stored =
            (await db.query(
              'products',
              where: 'id=?',
              whereArgs: [product.id],
            )).single;
        expect(stored['stock_qty'], 8);
        expect(await db.query('stock_movements'), before);
        await reopen();
        expect(await AppDatabase.instance.db.query('orders'), orders);
        expect(
          (await AppDatabase.instance.db.query(
            'products',
            where: 'id=?',
            whereArgs: [product.id],
          )).single['stock_qty'],
          8,
        );
        expect(await AppDatabase.instance.db.query('stock_movements'), before);
        expect(await CloudSyncService().getLinkedShopId(), isNull);
        expect(await CloudSyncService().getLinkedEmail(), isNull);
        expect(
          noHttp.attempts,
          0,
          reason:
              'No HttpClient created, even if a service catches network exceptions',
        );
      },
    );
  }
}
