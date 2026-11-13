import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/local_storage_health.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/customer_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';

class _FullCloud extends CloudSyncService {
  @override
  Future<bool> isSyncEnabled() async => true;
  @override
  Future<CloudPushResult> pushProductToCloud(int id) async =>
      const CloudPushResult.limitReached();
  @override
  Future<CloudPushResult> pushCustomerToCloud(int id) async =>
      const CloudPushResult.limitReached();
}

class _RegisteredLicense extends LicenseService {
  @override
  Future<Map<String, int?>> localLimits() async =>
      LicenseService.registeredFreeLimits;
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('cave_local_capacity_');
    PathProviderPlatform.instance = _Paths(directory.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await directory.delete(recursive: true);
  });

  ProductEntity product(String sku) => ProductEntity(
    id: 0,
    name: sku,
    sku: sku,
    barcode: sku,
    costPrice: 1,
    sellPrice: 2,
    stockQty: 10,
    lowStockThreshold: 1,
    currencyCode: 'USD',
  );

  test(
    'cloud catalog limits keep registered products and customers saved locally',
    () async {
      final cloud = _FullCloud(), license = _RegisteredLicense();
      final created = await ProductService(
        cloud,
        license,
      ).create(product('local-only'));
      final customer = await CustomerService(
        cloud,
        license,
      ).create(const CustomerEntity(id: 0, name: 'Local customer'));
      expect(created.limitReached, isFalse);
      expect(created.cloudPending, isTrue);
      expect(customer.limitReached, isFalse);
      expect(customer.cloudPending, isTrue);
      expect(
        (await AppDatabase.instance.db.query('products')).single['sync_status'],
        'pending',
      );
      expect(
        (await AppDatabase.instance.db.query(
          'customers',
        )).single['sync_status'],
        'pending',
      );
    },
  );

  test(
    'standalone catalog accepts concurrent additions across the old guest cap',
    () async {
      final db = AppDatabase.instance.db;
      final batch = db.batch();
      for (var i = 0; i < 99; i++) {
        final row = product('seed-$i').toMap()..remove('id');
        batch.insert('products', row);
      }
      await batch.commit(noResult: true);
      final service = ProductService(CloudSyncService());
      final results = await Future.wait([
        service.create(product('a')),
        service.create(product('b')),
      ]);
      expect(results.where((result) => result.limitReached).length, 0);
      expect(
        (await db.rawQuery('SELECT COUNT(*) AS c FROM products')).first['c'],
        101,
      );
      // Existing records remain editable and deactivation does not gate creation.
      final first = (await service.listProducts()).first;
      await service.update(first.copyWith(name: 'Updated at capacity'));
      await service.update(first.copyWith(isActive: false));
      expect(
        (await service.create(product('replacement'))).limitReached,
        isFalse,
      );
      await expectLater(
        service.update(first.copyWith(isActive: true)),
        completes,
      );
    },
  );
  test(
    'a cashier seat is atomic, deactivation frees it, and reactivation respects the cap',
    () async {
      final auth = AuthService();
      Future<bool> create(String name) async {
        try {
          await auth.createUser(
            username: name,
            displayName: name,
            role: 'cashier',
            password: '1234',
          );
          return true;
        } on StateError {
          return false;
        }
      }

      final results = await Future.wait([create('a'), create('b')]);
      expect(results.where((created) => created).length, 1);
      final cashier = (await auth.listUsers()).firstWhere(
        (user) => user.role == 'cashier',
      );
      await auth.updateUser(cashier.id, isActive: false);
      expect(await create('replacement'), isTrue);
      await expectLater(
        auth.updateUser(cashier.id, isActive: true),
        throwsStateError,
      );
    },
  );
  test(
    'local storage inspection measures the real isolated database',
    () async {
      final service = LocalStorageHealthService();
      final health = await service.inspect();
      expect(health.databaseBytes, greaterThan(0));
      expect(health.products, 0);
      expect(health.orders, 0);
      service.dispose();
    },
  );

  test(
    'disk checks report unknown output honestly and warn only for low free space',
    () {
      expect(
        LocalStorageHealthService.parseDfFreeBytes(
          'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/disk3 10000 2000 8000 20% /',
        ),
        8000 * 1024,
      );
      expect(
        LocalStorageHealthService.parseDfFreeBytes('not a disk report'),
        isNull,
      );
      expect(
        const LocalStorageHealth(
          databaseBytes: 1,
          imageBytes: 0,
          products: 0,
          customers: 0,
          orders: 0,
        ).lowSpace,
        isFalse,
      );
      expect(
        const LocalStorageHealth(
          databaseBytes: 1,
          imageBytes: 0,
          products: 0,
          customers: 0,
          orders: 0,
          freeBytes: 100,
        ).lowSpace,
        isTrue,
      );
    },
  );
}
