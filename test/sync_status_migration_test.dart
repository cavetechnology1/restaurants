// Verifies the v11->v12 migration that adds a sync_status column to
// categories/brands/currencies (the three tables that previously had no
// way to track a failed push for retry). Opens a real v11-shaped database,
// seeds rows the way a pre-v12 install would have them, upgrades via the
// real AppDatabase.init() path, and checks every row defaulted to
// 'pending' (never silently 'synced', which would mask a real sync gap).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  test(
    'categories/brands/currencies get a sync_status column defaulted to pending after the v11->v12 upgrade',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cave_restaurants_sync_status_migration_test_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final dbPath = '${tempDir.path}/cave_restaurants.db';

      // 1. Open a real v11-shaped database (no sync_status anywhere on
      // these three tables) and seed rows the way a real pre-v12 install
      // would have them - some already cloud-linked (cloud_id set), some
      // never pushed at all.
      final v11db = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 11,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE shop_profile (
                id INTEGER PRIMARY KEY DEFAULT 1,
                name TEXT NOT NULL DEFAULT 'My Shop',
                address TEXT, phone TEXT, tax_id TEXT, logo_path TEXT,
                receipt_footer TEXT,
                base_currency TEXT NOT NULL DEFAULT 'USD',
                cloud_logo_url TEXT,
                track_stock INTEGER NOT NULL DEFAULT 0,
                scale_barcode_config TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE users (
                id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT,
                display_name TEXT, role TEXT, password_hash TEXT,
                is_active INTEGER NOT NULL DEFAULT 1
              )
            ''');
            await db.execute('''
              CREATE TABLE currencies (
                code TEXT PRIMARY KEY, name TEXT, symbol TEXT,
                rate_to_base REAL NOT NULL DEFAULT 1.0,
                is_base INTEGER NOT NULL DEFAULT 0,
                decimal_places INTEGER NOT NULL DEFAULT 2,
                symbol_position TEXT NOT NULL DEFAULT 'before',
                name_ar TEXT
              )
            ''');
            // The real v11 database also had receipt items.
            // Preserve that schema prerequisite for later index migrations.
            await db.execute('''
              CREATE TABLE order_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                order_id INTEGER NOT NULL,
                product_id INTEGER NOT NULL,
                product_name TEXT NOT NULL,
                qty REAL NOT NULL,
                unit_price REAL NOT NULL,
                discount REAL NOT NULL DEFAULT 0,
                line_total REAL NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL UNIQUE, cloud_id TEXT, image_url TEXT,
                display_order INTEGER NOT NULL DEFAULT 0,
                is_active INTEGER NOT NULL DEFAULT 1,
                parent_id INTEGER, created_at TEXT, updated_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE brands (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL UNIQUE, cloud_id TEXT, image_url TEXT,
                is_active INTEGER NOT NULL DEFAULT 1,
                display_order INTEGER NOT NULL DEFAULT 0,
                created_at TEXT, updated_at TEXT
              )
            ''');
          },
        ),
      );
      await v11db.insert('currencies', {'code': 'USD', 'name': 'US Dollar', 'symbol': '\$'});
      await v11db.insert('categories', {'name': 'Dairy', 'cloud_id': 'cat_123'});
      await v11db.insert('categories', {'name': 'Bakery'}); // never pushed
      await v11db.insert('brands', {'name': 'Almarai', 'cloud_id': 'brand_456'});
      await v11db.close();

      // 2. Reopen via the real AppDatabase.init() path (current version),
      // which runs the actual shipped _onUpgrade migration since it finds
      // oldVersion=11 on this file.
      await AppDatabase.instance.init();
      addTearDown(() => AppDatabase.instance.close());

      // 3. Every affected table really has the column now (not just
      // tolerated via SQLite's loose typing).
      for (final table in ['categories', 'brands', 'currencies']) {
        final columns = await AppDatabase.instance.db.rawQuery(
          'PRAGMA table_info($table)',
        );
        expect(
          columns.any((c) => c['name'] == 'sync_status'),
          isTrue,
          reason: '$table should have a sync_status column after upgrading',
        );
      }

      // 4. Existing rows - including ones that already had a cloud_id from
      // before this migration existed - default to 'pending', not
      // 'synced'. They were never actually confirmed synced under the old
      // schema, so defaulting to 'synced' would silently hide real drift;
      // 'pending' just means the next sync sweep re-pushes them once,
      // which is harmless and self-corrects immediately.
      final categories = await AppDatabase.instance.db.query('categories');
      final brands = await AppDatabase.instance.db.query('brands');
      final currencies = await AppDatabase.instance.db.query('currencies');
      expect(categories, hasLength(2));
      expect(brands, hasLength(1));
      expect(currencies, hasLength(1));
      for (final row in [...categories, ...brands, ...currencies]) {
        expect(row['sync_status'], 'pending');
      }
    },
  );
}
