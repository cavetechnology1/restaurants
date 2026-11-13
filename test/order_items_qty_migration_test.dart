// Verifies the v10->v11 migration that rebuilds order_items with a REAL
// (rather than stale INTEGER) qty column actually preserves existing rows -
// a table rebuild (CREATE + INSERT SELECT + DROP + RENAME) is exactly the
// kind of migration that silently loses data if gotten wrong, so this opens
// a REAL v10-shaped database, inserts real rows, then upgrades it via the
// actual AppDatabase.init() path and checks the data survived intact.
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
    'order_items.qty survives the v10->v11 rebuild with the right values',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cave_restaurants_migration_test_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final dbPath = '${tempDir.path}/cave_restaurants.db';

      // 1. Open a real v10-shaped database directly (bypassing AppDatabase,
      // which always opens at the current version) and seed it with rows a
      // pre-migration install would actually have: a fixed-qty sale (3) and
      // a weight-based sale that was already storing a fractional qty
      // despite the stale INTEGER column declaration (SQLite's lenient
      // affinity already allowed this - see docs/shared-data-contract.md).
      final v10db = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 10,
          onCreate: (db, version) async {
            // Minimal stand-ins for the tables AppDatabase._seedDefaults()
            // (run unconditionally after every init()) touches, so this
            // stub behaves like a real pre-v10 install rather than a blank
            // database - only order_items' shape matters for this test.
            await db.execute('''
            CREATE TABLE currencies (
              code TEXT PRIMARY KEY, name TEXT, symbol TEXT,
              rate_to_base REAL NOT NULL DEFAULT 1.0
            )
          ''');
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
            // order_items_v11's rebuilt CREATE TABLE (see the real
            // migration) declares FOREIGN KEY references to orders/products,
            // and this database runs with PRAGMA foreign_keys=ON - both
            // target tables must exist for that CREATE TABLE to succeed,
            // even though this test never populates them.
            await db.execute(
              "CREATE TABLE orders (id INTEGER PRIMARY KEY, created_at TEXT NOT NULL DEFAULT (datetime('now')))",
            );
            await db.execute('CREATE TABLE products (id INTEGER PRIMARY KEY)');
            await db.execute('''
            CREATE TABLE order_items (
              id           INTEGER PRIMARY KEY AUTOINCREMENT,
              order_id     INTEGER NOT NULL,
              product_id   INTEGER NOT NULL,
              product_name TEXT    NOT NULL,
              qty          INTEGER NOT NULL,
              unit_price   REAL    NOT NULL,
              discount     REAL    NOT NULL DEFAULT 0,
              line_total   REAL    NOT NULL
            )
          ''');
          },
        ),
      );
      await v10db.insert('orders', {'id': 1});
      await v10db.insert('orders', {'id': 2});
      await v10db.insert('products', {'id': 1});
      await v10db.insert('products', {'id': 2});
      await v10db.insert('order_items', {
        'order_id': 1,
        'product_id': 1,
        'product_name': 'Coca-Cola 330ml',
        'qty': 3,
        'unit_price': 35000,
        'discount': 0,
        'line_total': 105000,
      });
      await v10db.insert('order_items', {
        'order_id': 2,
        'product_id': 2,
        'product_name': 'Halloumi Cheese',
        'qty': 0.446,
        'unit_price': 180000,
        'discount': 0,
        'line_total': 80280,
      });
      await v10db.close();

      // 2. Reopen via the real AppDatabase.init() path (current schema version),
      // which runs the actual shipped _onUpgrade migration since it finds
      // oldVersion=10 on this file.
      await AppDatabase.instance.init();
      addTearDown(() => AppDatabase.instance.close());

      // 3. The column itself is now really REAL, not just leniently storing one.
      final columns = await AppDatabase.instance.db.rawQuery(
        'PRAGMA table_info(order_items)',
      );
      final qtyColumn = columns.firstWhere((c) => c['name'] == 'qty');
      expect(qtyColumn['type'], 'REAL');

      // 4. Both rows survived with the correct values - nothing lost, nothing
      // truncated, ids preserved.
      final rows = await AppDatabase.instance.db.query(
        'order_items',
        orderBy: 'id',
      );
      expect(rows, hasLength(2));
      expect(rows[0]['product_name'], 'Coca-Cola 330ml');
      expect((rows[0]['qty'] as num).toDouble(), 3.0);
      expect(rows[1]['product_name'], 'Halloumi Cheese');
      expect((rows[1]['qty'] as num).toDouble(), closeTo(0.446, 1e-9));
    },
  );
}
