import 'dart:io';
import 'package:path/path.dart' as p;
import '../services/isolated_beta_runtime.dart';
import 'restore_recovery.dart';
import 'pre_upgrade_snapshot.dart';
import 'inventory_schema.dart';
import '../services/exact_wire_intent.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Singleton SQLite database for the entire POS app.
class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();
  static const schemaVersion = 33;
  static const _receiptItemsIndex =
      'CREATE INDEX IF NOT EXISTS idx_order_items_receipt ON order_items(order_id, id)';

  static const cloudOrderRefreshVersionSql = '''
    CREATE TABLE IF NOT EXISTS cloud_order_refresh_versions (
      cloud_id TEXT PRIMARY KEY, seconds INTEGER, nanos INTEGER,
      must_refresh INTEGER NOT NULL DEFAULT 0
    )
  ''';

  static const cloudOrderStateTableSql = '''
    CREATE TABLE IF NOT EXISTS cloud_order_state (
      cloud_id TEXT PRIMARY KEY,
      order_id INTEGER,
      snapshot_json TEXT NOT NULL,
      receipt_json TEXT,
      remote_updated_at TEXT,
      conflict TEXT
    )
  ''';
  static const stockCountBaselineSql = '''
    CREATE TABLE IF NOT EXISTS stock_count_baselines (
      product_id INTEGER NOT NULL, shop_id TEXT NOT NULL, branch_id TEXT NOT NULL,
      quantity REAL, PRIMARY KEY(product_id, shop_id, branch_id)
    )
  ''';
  static const stockCountIntentsSql = '''
    CREATE TABLE IF NOT EXISTS stock_count_intents (
      operation_id TEXT PRIMARY KEY, product_id INTEGER NOT NULL,
      shop_id TEXT NOT NULL, branch_id TEXT NOT NULL,
      inventory_mode TEXT NOT NULL DEFAULT 'branch',
      expected_actor_uid TEXT,
      quantity REAL NOT NULL, expected_quantity REAL,
      baseline_known INTEGER NOT NULL DEFAULT 0,
      status TEXT NOT NULL DEFAULT 'pending', error TEXT,
      created_at TEXT NOT NULL DEFAULT (datetime('now'))
    )
  ''';

  Database? _db;
  Database get db => _db!;
  String? _databaseFilePath;
  bool get isOpen => _db?.isOpen ?? false;

  static const archiveChangeTriggerSql = """
    CREATE TRIGGER IF NOT EXISTS orders_archive_financial_change
    AFTER UPDATE OF status, paid_amount, due_amount, total_amount, fulfillment_status ON orders
    WHEN OLD.is_archived = 1 AND (
      OLD.status IS NOT NEW.status OR OLD.paid_amount IS NOT NEW.paid_amount OR
      OLD.due_amount IS NOT NEW.due_amount OR OLD.total_amount IS NOT NEW.total_amount OR
      OLD.fulfillment_status IS NOT NEW.fulfillment_status)
    BEGIN
      UPDATE orders SET is_archived = 0, archive_id = NULL WHERE id = NEW.id;
    END
  """;

  /// Phone on the seeded placeholder shop; first-run setup clears it so a
  /// new shop never prints Cave's number on its receipts.
  static const seedPlaceholderPhone = '+96181804403';

  // New product: never migrate or open legacy POS databases.

  Future<void> init({bool skipRestoreRecovery = false}) async {
    IsolatedBetaRuntime.requireReady();
    await IsolatedBetaRuntime.guardDataFiles();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final dir =
        IsolatedBetaRuntime.enabled
            ? Directory(IsolatedBetaRuntime.rootPath)
            : await getApplicationSupportDirectory();
    if (!skipRestoreRecovery) await RestoreRecovery.recover(dir.path);
    final dbPath = p.join(dir.path, 'cave_restaurants.db');
    _databaseFilePath = dbPath;

    _db = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onCreate: _onCreate,
        onUpgrade: (db, previous, current) async {
          await _onUpgrade(db, previous, current);
          await validateSQLiteStructure(db);
        },
        onDowngrade: (_, newer, supported) {
          throw StateError(
            'This database requires a newer app (schema $newer, supported $supported).',
          );
        },
        onConfigure: (db) async {
          if (!skipRestoreRecovery) {
            await snapshotBeforeSchemaUpgrade(
              db,
              directory: dir.path,
              databaseName: p.basename(dbPath),
              targetVersion: schemaVersion,
            );
          }
          await db.execute('PRAGMA foreign_keys = ON');
          await db.execute('PRAGMA journal_mode = WAL');
          // FULL: with WAL, NORMAL can drop the last committed sales on a
          // power cut. A till's write volume makes FULL's cost negligible,
          // and losing a paid sale is not acceptable.
          await db.execute('PRAGMA synchronous = FULL');
          await db.execute('PRAGMA temp_store = MEMORY');
          await db.execute('PRAGMA busy_timeout = 5000');
        },
      ),
    );

    // Offline services can run before the settings UI has ever opened.
    await _db!.execute(
      'CREATE TABLE IF NOT EXISTS app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    // Ensure default owner account exists
    await _seedDefaults();
  }

  /// Shop expenses. cloud_id is the cloud document id, made here when an
  /// expense is added offline. sync_status: pending (to push), synced, or
  /// deleted (to delete online, then here).
  static const expensesTableSql = '''
      CREATE TABLE IF NOT EXISTS expenses (
        id                INTEGER PRIMARY KEY AUTOINCREMENT,
        cloud_id          TEXT    NOT NULL UNIQUE,
        date              TEXT    NOT NULL,
        category          TEXT    NOT NULL DEFAULT 'other',
        amount            REAL    NOT NULL,
        currency_code     TEXT,
        currency_decimal_places INTEGER,
        note              TEXT    NOT NULL DEFAULT '',
        branch_id         TEXT,
        recurring         INTEGER NOT NULL DEFAULT 0,
        recurring_of      TEXT,
        last_copied_month TEXT,
        sync_status       TEXT    NOT NULL DEFAULT 'pending',
        updated_at        TEXT    NOT NULL DEFAULT (datetime('now'))
      )
  ''';

  /// Orders to suppliers and stock received. items is JSON
  /// [{productId (cloud), localId, name, qty, unitCost}]. status: ordered,
  /// received or cancelled. sync_status: pending (to push) or synced.
  static const purchasesTableSql = '''
      CREATE TABLE IF NOT EXISTS purchases (
        id             INTEGER PRIMARY KEY AUTOINCREMENT,
        cloud_id       TEXT    NOT NULL UNIQUE,
        status         TEXT    NOT NULL DEFAULT 'ordered',
        supplier_name  TEXT    NOT NULL DEFAULT '',
        supplier_phone TEXT    NOT NULL DEFAULT '',
        branch_id      TEXT,
        currency_code TEXT,
        currency_decimal_places INTEGER,
        shop_id TEXT,
        actor_uid TEXT,
        inventory_mode TEXT,
        items          TEXT    NOT NULL DEFAULT '[]',
        total          REAL    NOT NULL DEFAULT 0,
        note           TEXT    NOT NULL DEFAULT '',
        source         TEXT    NOT NULL DEFAULT 'desktop',
        created_at     TEXT    NOT NULL,
        received_at    TEXT,
        sync_status    TEXT    NOT NULL DEFAULT 'pending'
      )
  ''';

  Future<void> _onCreate(Database db, int version) async {
    final batch = db.batch();

    // ── Users ──
    batch.execute('''
      CREATE TABLE users (
        id            INTEGER PRIMARY KEY AUTOINCREMENT,
        username      TEXT    NOT NULL UNIQUE,
        display_name  TEXT    NOT NULL,
        role          TEXT    NOT NULL DEFAULT 'cashier',
        password_hash TEXT    NOT NULL,
        pin_hash      TEXT,
        is_active     INTEGER NOT NULL DEFAULT 1,
        created_at    TEXT    NOT NULL DEFAULT (datetime('now'))
      )
    ''');

    // ── Shop Profile ──
    batch.execute('''
      CREATE TABLE shop_profile (
        id              INTEGER PRIMARY KEY DEFAULT 1,
        name            TEXT NOT NULL DEFAULT 'My Shop',
        name_ar         TEXT,
        address         TEXT,
        phone           TEXT,
        tax_id          TEXT,
        logo_path       TEXT,
        receipt_footer  TEXT,
        base_currency   TEXT NOT NULL DEFAULT 'USD',
        cloud_logo_url  TEXT,
        track_stock     INTEGER NOT NULL DEFAULT 0,
        scale_barcode_config TEXT
      )
    ''');

    // ── Currencies ──
    batch.execute('''
      CREATE TABLE currencies (
        code            TEXT PRIMARY KEY,
        name            TEXT NOT NULL,
        symbol          TEXT NOT NULL,
        rate_to_base    REAL NOT NULL DEFAULT 1.0,
        is_base         INTEGER NOT NULL DEFAULT 0,
        decimal_places  INTEGER NOT NULL DEFAULT 2,
        symbol_position TEXT NOT NULL DEFAULT 'before',
        name_ar         TEXT,
        sync_status     TEXT NOT NULL DEFAULT 'pending'
      )
    ''');

    // ── Categories ──
    batch.execute('''
      CREATE TABLE categories (
        id            INTEGER PRIMARY KEY AUTOINCREMENT,
        name          TEXT NOT NULL UNIQUE,
        cloud_id      TEXT,
        image_url     TEXT,
        display_order INTEGER NOT NULL DEFAULT 0,
        is_active     INTEGER NOT NULL DEFAULT 1,
        parent_id     INTEGER,
        created_at    TEXT,
        updated_at    TEXT,
        sync_status   TEXT NOT NULL DEFAULT 'pending'
      )
    ''');
    batch.execute(
      'CREATE INDEX idx_categories_cloud_id ON categories(cloud_id)',
    );

    // ── Brands ──
    batch.execute('''
      CREATE TABLE brands (
        id            INTEGER PRIMARY KEY AUTOINCREMENT,
        name          TEXT NOT NULL UNIQUE,
        cloud_id      TEXT,
        image_url     TEXT,
        is_active     INTEGER NOT NULL DEFAULT 1,
        display_order INTEGER NOT NULL DEFAULT 0,
        created_at    TEXT,
        updated_at    TEXT,
        sync_status   TEXT NOT NULL DEFAULT 'pending'
      )
    ''');
    batch.execute('CREATE INDEX idx_brands_cloud_id ON brands(cloud_id)');

    // ── Products ──
    batch.execute('''
      CREATE TABLE products (
        id                  INTEGER PRIMARY KEY AUTOINCREMENT,
        name                TEXT    NOT NULL,
        sku                 TEXT    NOT NULL UNIQUE,
        barcode             TEXT    NOT NULL,
        cost_price          REAL    NOT NULL DEFAULT 0,
        sell_price          REAL    NOT NULL,
        stock_qty           INTEGER NOT NULL DEFAULT 0,
        initial_stock_mode TEXT,
        initial_stock_shop_id TEXT,
        initial_stock_branch_id TEXT,
        initial_stock_quantity REAL,
        low_stock_threshold INTEGER NOT NULL DEFAULT 5,
        pricing_method      TEXT    NOT NULL DEFAULT 'fixed',
        unit                TEXT,
        currency_code       TEXT    NOT NULL DEFAULT 'USD',
        category_id         INTEGER,
        brand_id            INTEGER,
        image_path          TEXT,
        discount_price      REAL,
        description         TEXT,
        is_active           INTEGER NOT NULL DEFAULT 1,
        cloud_id            TEXT,
        sync_status         TEXT    NOT NULL DEFAULT 'synced',
        updated_at          TEXT,
        FOREIGN KEY (currency_code) REFERENCES currencies(code),
        FOREIGN KEY (category_id)   REFERENCES categories(id),
        FOREIGN KEY (brand_id)      REFERENCES brands(id)
      )
    ''');
    batch.execute('CREATE INDEX idx_products_barcode ON products(barcode)');
    batch.execute('CREATE INDEX idx_products_sku ON products(sku)');
    batch.execute('CREATE INDEX idx_products_cloud_id ON products(cloud_id)');

    // ── Customers ──
    batch.execute('''
      CREATE TABLE customers (
        id           INTEGER PRIMARY KEY AUTOINCREMENT,
        name         TEXT    NOT NULL,
        phone        TEXT,
        email        TEXT,
        address      TEXT,
        city         TEXT,
        image_url    TEXT,
        credit_limit REAL,
        total_spent  REAL    NOT NULL DEFAULT 0,
        total_orders INTEGER NOT NULL DEFAULT 0,
        notes        TEXT,
        cloud_id     TEXT,
        sync_status  TEXT    NOT NULL DEFAULT 'synced',
        updated_at   TEXT
      )
    ''');
    batch.execute('CREATE INDEX idx_customers_cloud_id ON customers(cloud_id)');

    // ── Orders ──
    batch.execute('''
      CREATE TABLE orders (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        receipt_number  TEXT    NOT NULL UNIQUE,
        remote_receipt_number TEXT,
        branch_id TEXT,
        branch_name TEXT,
        branch_address TEXT,
        branch_phone TEXT,
        customer_id     INTEGER,
        user_id         INTEGER NOT NULL,
        subtotal        REAL    NOT NULL,
        discount_amount REAL    NOT NULL DEFAULT 0,
        tax_amount      REAL    NOT NULL DEFAULT 0,
        total_amount    REAL    NOT NULL,
        paid_amount     REAL    NOT NULL DEFAULT 0,
        due_amount      REAL    NOT NULL DEFAULT 0,
        currency_code   TEXT    NOT NULL DEFAULT 'USD',
        currency_decimal_places INTEGER,
        exchange_rate   REAL    NOT NULL DEFAULT 1.0,
        payment_method  TEXT    NOT NULL DEFAULT 'cash',
        status          TEXT    NOT NULL DEFAULT 'completed',
        notes           TEXT,
        customer_name   TEXT,
        sync_status     TEXT    NOT NULL DEFAULT 'pending',
        stock_applied   INTEGER NOT NULL DEFAULT 0,
        is_archived     INTEGER NOT NULL DEFAULT 0,
        archive_id      TEXT,
        cloud_id        TEXT,
        cloud_actor_uid TEXT,
        cloud_shop_id TEXT,
        source          TEXT    NOT NULL DEFAULT 'pos',
        updated_at      TEXT,
        loyalty_redeemed INTEGER NOT NULL DEFAULT 0,
        table_number    TEXT,
        service_charge  REAL    NOT NULL DEFAULT 0,
        service_charge_percent REAL NOT NULL DEFAULT 0,
        fulfillment_status TEXT,
        order_type      TEXT,
        origin          TEXT,
        customer_phone  TEXT,
        review_token    TEXT,
        created_at      TEXT    NOT NULL DEFAULT (datetime('now')),
        FOREIGN KEY (customer_id) REFERENCES customers(id),
        FOREIGN KEY (user_id)     REFERENCES users(id)
      )
    ''');
    batch.execute(archiveChangeTriggerSql);
    batch.execute(cloudOrderStateTableSql);
    batch.execute(stockCountBaselineSql);
    batch.execute(stockCountIntentsSql);
    batch.execute('CREATE INDEX idx_orders_date ON orders(created_at)');
    batch.execute('CREATE INDEX idx_orders_customer ON orders(customer_id)');
    batch.execute('CREATE INDEX idx_orders_cloud_id ON orders(cloud_id)');
    batch.execute(
      'CREATE INDEX idx_orders_active_date ON orders(is_archived, created_at)',
    );
    batch.execute(
      'CREATE INDEX idx_orders_archive ON orders(archive_id, created_at)',
    );
    batch.execute(
      "CREATE TABLE local_order_archives (id TEXT PRIMARY KEY, created_at TEXT NOT NULL, cutoff TEXT NOT NULL, order_count INTEGER NOT NULL, summary_json TEXT NOT NULL, backup_path TEXT NOT NULL, backup_sha256 TEXT NOT NULL, report_path TEXT NOT NULL, csv_path TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'archived')",
    );

    // ── Order Items ──
    batch.execute('''
      CREATE TABLE order_items (
        id           INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id     INTEGER NOT NULL,
        product_id   INTEGER NOT NULL,
        product_name TEXT    NOT NULL,
        qty          REAL    NOT NULL,
        unit_price   REAL    NOT NULL,
        discount     REAL    NOT NULL DEFAULT 0,
        line_total   REAL    NOT NULL,
        unit_cost    REAL    NOT NULL DEFAULT 0,
        note         TEXT,
        FOREIGN KEY (order_id)   REFERENCES orders(id),
        FOREIGN KEY (product_id) REFERENCES products(id)
      )
    ''');

    batch.execute(_receiptItemsIndex);

    // ── Order Tenders (cash handed over / change given, per currency) ──
    // Optional, additive detail on top of orders.paid_amount/currency_code -
    // an order with no rows here is a plain single-currency sale exactly as
    // before. Lets a cashier take e.g. USD and give change in LBP: each
    // physical hand-over is one row, 'tender' (money received) or 'change'
    // (money given back), always a positive amount in its own currency plus
    // a base-currency snapshot (so a later exchange-rate edit never
    // rewrites sale history). orders.paid_amount stays defined exactly as
    // today: sum(tender.amount_in_base) - sum(change.amount_in_base).
    batch.execute('''
      CREATE TABLE order_tenders (
        id             INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id       INTEGER NOT NULL,
        kind           TEXT    NOT NULL,
        currency_code  TEXT    NOT NULL,
        amount         REAL    NOT NULL,
        amount_in_base REAL    NOT NULL,
        FOREIGN KEY (order_id) REFERENCES orders(id)
      )
    ''');

    // ── Table bills (restaurants) ──
    await db.execute('''
      CREATE TABLE IF NOT EXISTS table_tabs (
          table_name TEXT PRIMARY KEY,
          items      TEXT NOT NULL DEFAULT '[]',
          sent       TEXT NOT NULL DEFAULT '{}',
          note       TEXT,
          opened_at  TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT
        )
    ''');
    batch.execute(
      'CREATE INDEX idx_order_tenders_order ON order_tenders(order_id)',
    );

    // ── Expenses ──
    await db.execute(expensesTableSql);

    // ── Purchases (stock receiving) ──
    await db.execute(purchasesTableSql);

    // ── Due Payments ──
    batch.execute('''
      CREATE TABLE due_payments (
        id       INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id INTEGER NOT NULL,
        operation_id TEXT,
        cloud_payment_id TEXT,
        cloud_actor_uid TEXT,
        cloud_shop_id TEXT,
        amount   REAL    NOT NULL,
        method   TEXT    NOT NULL DEFAULT 'cash',
        paid_at  TEXT    NOT NULL DEFAULT (datetime('now')),
        user_id  INTEGER NOT NULL,
        sync_status TEXT NOT NULL DEFAULT 'pending',
        FOREIGN KEY (order_id) REFERENCES orders(id),
        FOREIGN KEY (user_id)  REFERENCES users(id)
      )
    ''');

    batch.execute(
      'CREATE UNIQUE INDEX idx_due_payment_operation ON due_payments(operation_id) WHERE operation_id IS NOT NULL',
    );

    // ── Audit Log ──
    batch.execute('''
      CREATE TABLE audit_log (
        id         INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id    INTEGER NOT NULL,
        action     TEXT    NOT NULL,
        detail     TEXT    NOT NULL DEFAULT '',
        created_at TEXT    NOT NULL DEFAULT (datetime('now')),
        FOREIGN KEY (user_id) REFERENCES users(id)
      )
    ''');

    // ── Shift Sessions ──
    batch.execute('''
      CREATE TABLE shift_sessions (
        id            INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id       INTEGER NOT NULL,
        opening_cash  REAL    NOT NULL DEFAULT 0,
        expected_cash REAL,
        actual_cash   REAL,
        difference    REAL,
        notes         TEXT,
        status        TEXT    NOT NULL DEFAULT 'open',
        opened_at     TEXT    NOT NULL DEFAULT (datetime('now')),
        closed_at     TEXT,
        FOREIGN KEY (user_id) REFERENCES users(id)
      )
    ''');
    batch.execute(
      'CREATE INDEX idx_shift_user_status ON shift_sessions(user_id, status)',
    );
    batch.execute(
      'CREATE INDEX idx_shift_opened_at ON shift_sessions(opened_at)',
    );

    batch.execute(ExactWireIntentStore.schema);
    batch.execute(cloudOrderRefreshVersionSql);
    await batch.commit(noResult: true);
    await installInventorySchema(db, baseline: false);
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 5) {
      // Major rename: sales → orders, sale_items → order_items.
      // Project is pre-deployment so we can drop and recreate.
      await db.execute('DROP TABLE IF EXISTS sale_items');
      await db.execute('DROP TABLE IF EXISTS due_payments');
      await db.execute('DROP TABLE IF EXISTS sales');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS orders (
          id              INTEGER PRIMARY KEY AUTOINCREMENT,
          receipt_number  TEXT    NOT NULL UNIQUE,
          customer_id     INTEGER,
          user_id         INTEGER NOT NULL,
          subtotal        REAL    NOT NULL,
          discount_amount REAL    NOT NULL DEFAULT 0,
          tax_amount      REAL    NOT NULL DEFAULT 0,
          total_amount    REAL    NOT NULL,
          paid_amount     REAL    NOT NULL DEFAULT 0,
          due_amount      REAL    NOT NULL DEFAULT 0,
          currency_code   TEXT    NOT NULL DEFAULT 'USD',
          exchange_rate   REAL    NOT NULL DEFAULT 1.0,
          payment_method  TEXT    NOT NULL DEFAULT 'cash',
          status          TEXT    NOT NULL DEFAULT 'completed',
          sync_status     TEXT    NOT NULL DEFAULT 'pending',
          created_at      TEXT    NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (customer_id) REFERENCES customers(id),
          FOREIGN KEY (user_id)     REFERENCES users(id)
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_orders_date ON orders(created_at)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_orders_customer ON orders(customer_id)',
      );

      await db.execute('''
        CREATE TABLE IF NOT EXISTS order_items (
          id           INTEGER PRIMARY KEY AUTOINCREMENT,
          order_id     INTEGER NOT NULL,
          product_id   INTEGER NOT NULL,
          product_name TEXT    NOT NULL,
          qty          INTEGER NOT NULL,
          unit_price   REAL    NOT NULL,
          discount     REAL    NOT NULL DEFAULT 0,
          line_total   REAL    NOT NULL,
          FOREIGN KEY (order_id)   REFERENCES orders(id),
          FOREIGN KEY (product_id) REFERENCES products(id)
        )
      ''');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS due_payments (
          id       INTEGER PRIMARY KEY AUTOINCREMENT,
          order_id INTEGER NOT NULL,
          amount   REAL    NOT NULL,
          method   TEXT    NOT NULL DEFAULT 'cash',
          paid_at  TEXT    NOT NULL DEFAULT (datetime('now')),
          user_id  INTEGER NOT NULL,
          FOREIGN KEY (order_id) REFERENCES orders(id),
          FOREIGN KEY (user_id)  REFERENCES users(id)
        )
      ''');

      // Add cloud_id to categories if missing
      try {
        await db.execute('ALTER TABLE categories ADD COLUMN cloud_id TEXT');
      } catch (_) {
        // Column may already exist
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_categories_cloud_id ON categories(cloud_id)',
      );

      // Add cloud_logo_url to shop_profile if missing
      try {
        await db.execute(
          'ALTER TABLE shop_profile ADD COLUMN cloud_logo_url TEXT',
        );
      } catch (_) {}

      // Add cloud_id to products if missing
      try {
        await db.execute('ALTER TABLE products ADD COLUMN cloud_id TEXT');
      } catch (_) {}
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_products_cloud_id ON products(cloud_id)',
      );

      // Add cloud_id to customers if missing
      try {
        await db.execute('ALTER TABLE customers ADD COLUMN cloud_id TEXT');
      } catch (_) {}
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_customers_cloud_id ON customers(cloud_id)',
      );
    }

    if (oldVersion < 6) {
      // Add sync columns to orders
      try {
        await db.execute('ALTER TABLE orders ADD COLUMN cloud_id TEXT');
      } catch (_) {}
      try {
        await db.execute(
          "ALTER TABLE orders ADD COLUMN source TEXT NOT NULL DEFAULT 'pos'",
        );
      } catch (_) {}
      try {
        await db.execute('ALTER TABLE orders ADD COLUMN updated_at TEXT');
      } catch (_) {}
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_orders_cloud_id ON orders(cloud_id)',
      );

      // Add sync columns to products
      try {
        await db.execute(
          "ALTER TABLE products ADD COLUMN sync_status TEXT NOT NULL DEFAULT 'synced'",
        );
      } catch (_) {}
      try {
        await db.execute('ALTER TABLE products ADD COLUMN updated_at TEXT');
      } catch (_) {}

      // Add sync columns to customers
      try {
        await db.execute(
          "ALTER TABLE customers ADD COLUMN sync_status TEXT NOT NULL DEFAULT 'synced'",
        );
      } catch (_) {}
      try {
        await db.execute('ALTER TABLE customers ADD COLUMN updated_at TEXT');
      } catch (_) {}
    }

    if (oldVersion < 7) {
      // Add brands table
      await db.execute('''
        CREATE TABLE IF NOT EXISTS brands (
          id       INTEGER PRIMARY KEY AUTOINCREMENT,
          name     TEXT NOT NULL UNIQUE,
          cloud_id TEXT
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_brands_cloud_id ON brands(cloud_id)',
      );

      // Add brand_id to products
      try {
        await db.execute('ALTER TABLE products ADD COLUMN brand_id INTEGER');
      } catch (_) {}
    }

    if (oldVersion < 8) {
      // ── Brands table new columns ──
      for (final stmt in [
        'ALTER TABLE brands ADD COLUMN image_url TEXT',
        'ALTER TABLE brands ADD COLUMN is_active INTEGER NOT NULL DEFAULT 1',
        'ALTER TABLE brands ADD COLUMN display_order INTEGER NOT NULL DEFAULT 0',
        'ALTER TABLE brands ADD COLUMN created_at TEXT',
        'ALTER TABLE brands ADD COLUMN updated_at TEXT',
      ]) {
        try {
          await db.execute(stmt);
        } catch (_) {}
      }

      // ── Categories table new columns ──
      for (final stmt in [
        'ALTER TABLE categories ADD COLUMN image_url TEXT',
        'ALTER TABLE categories ADD COLUMN display_order INTEGER NOT NULL DEFAULT 0',
        'ALTER TABLE categories ADD COLUMN is_active INTEGER NOT NULL DEFAULT 1',
        'ALTER TABLE categories ADD COLUMN parent_id INTEGER',
        'ALTER TABLE categories ADD COLUMN created_at TEXT',
        'ALTER TABLE categories ADD COLUMN updated_at TEXT',
      ]) {
        try {
          await db.execute(stmt);
        } catch (_) {}
      }

      // ── Products table new columns ──
      for (final stmt in [
        'ALTER TABLE products ADD COLUMN discount_price REAL',
        'ALTER TABLE products ADD COLUMN description TEXT',
      ]) {
        try {
          await db.execute(stmt);
        } catch (_) {}
      }

      // ── Customers table new columns ──
      for (final stmt in [
        'ALTER TABLE customers ADD COLUMN city TEXT',
        'ALTER TABLE customers ADD COLUMN image_url TEXT',
        'ALTER TABLE customers ADD COLUMN total_spent REAL NOT NULL DEFAULT 0',
        'ALTER TABLE customers ADD COLUMN total_orders INTEGER NOT NULL DEFAULT 0',
      ]) {
        try {
          await db.execute(stmt);
        } catch (_) {}
      }

      // ── Currencies table new columns ──
      for (final stmt in [
        'ALTER TABLE currencies ADD COLUMN is_base INTEGER NOT NULL DEFAULT 0',
        'ALTER TABLE currencies ADD COLUMN decimal_places INTEGER NOT NULL DEFAULT 2',
        "ALTER TABLE currencies ADD COLUMN symbol_position TEXT NOT NULL DEFAULT 'before'",
        'ALTER TABLE currencies ADD COLUMN name_ar TEXT',
      ]) {
        try {
          await db.execute(stmt);
        } catch (_) {}
      }

      // ── Orders table new columns ──
      for (final stmt in [
        'ALTER TABLE orders ADD COLUMN notes TEXT',
        'ALTER TABLE orders ADD COLUMN customer_name TEXT',
      ]) {
        try {
          await db.execute(stmt);
        } catch (_) {}
      }
    }

    if (oldVersion < 9) {
      // Shop's own opt-in for whether sales deduct stock (synced down from
      // Firestore shops/{shopId}.stockTrackingEnabled) - defaults off, same
      // as the cloud field's own default, so an existing linked shop that
      // hasn't touched this setting keeps today's behavior until synced.
      try {
        await db.execute(
          'ALTER TABLE shop_profile ADD COLUMN track_stock INTEGER NOT NULL DEFAULT 0',
        );
      } catch (_) {}
    }

    if (oldVersion < 10) {
      // Weight-based products (scale-printed barcodes for items like
      // cheese/meat sold by weight) - see docs/shared-data-contract.md's
      // "Weight-based products" subsection. `barcode`/`sku` on a weight
      // product holds the short PLU the scale is configured with, not the
      // full scale-printed barcode.
      try {
        await db.execute(
          "ALTER TABLE products ADD COLUMN pricing_method TEXT NOT NULL DEFAULT 'fixed'",
        );
      } catch (_) {}
      try {
        await db.execute('ALTER TABLE products ADD COLUMN unit TEXT');
      } catch (_) {}

      // Shop's own scale-barcode decode config, synced down (read-only)
      // from Firestore shops/{shopId}.scaleBarcodeConfig - same pull-only
      // pattern as track_stock above. Stored as a JSON string.
      try {
        await db.execute(
          'ALTER TABLE shop_profile ADD COLUMN scale_barcode_config TEXT',
        );
      } catch (_) {}
    }

    if (oldVersion < 11) {
      // order_items.qty was declared INTEGER from before weight-based
      // products existed - SQLite's lenient INTEGER-affinity storage means
      // fractional values already round-tripped correctly (confirmed by
      // this app's own test suite), but the declared type no longer
      // describes reality. SQLite has no ALTER COLUMN TYPE, so this
      // rebuilds the table - wrapped in a transaction so a partial
      // failure can't leave order history half-migrated.
      try {
        await db.transaction((txn) async {
          await txn.execute('''
            CREATE TABLE order_items_v11 (
              id           INTEGER PRIMARY KEY AUTOINCREMENT,
              order_id     INTEGER NOT NULL,
              product_id   INTEGER NOT NULL,
              product_name TEXT    NOT NULL,
              qty          REAL    NOT NULL,
              unit_price   REAL    NOT NULL,
              discount     REAL    NOT NULL DEFAULT 0,
              line_total   REAL    NOT NULL,
              FOREIGN KEY (order_id)   REFERENCES orders(id),
              FOREIGN KEY (product_id) REFERENCES products(id)
            )
          ''');
          await txn.execute('''
            INSERT INTO order_items_v11
              (id, order_id, product_id, product_name, qty, unit_price, discount, line_total)
            SELECT id, order_id, product_id, product_name, qty, unit_price, discount, line_total
            FROM order_items
          ''');
          await txn.execute('DROP TABLE order_items');
          await txn.execute(
            'ALTER TABLE order_items_v11 RENAME TO order_items',
          );
        });
      } catch (_) {}
    }

    if (oldVersion < 12) {
      // categories/brands/currencies never got a sync_status column, unlike
      // products/customers/orders - meaning a failed push for any of them
      // (e.g. while offline) had no way to ever be retried; the edit was
      // just silently lost. Matches every other table's 'pending'/'synced'
      // convention.
      for (final table in ['categories', 'brands', 'currencies']) {
        try {
          await db.execute(
            "ALTER TABLE $table ADD COLUMN sync_status TEXT NOT NULL DEFAULT 'pending'",
          );
        } catch (_) {}
      }
    }

    if (oldVersion < 13) {
      // Mixed-currency tender (see the table's own doc comment above in
      // _onCreate). Wrapped in try/catch like every other migration here -
      // a second run against an already-migrated database must not crash
      // the app on launch.
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS order_tenders (
            id             INTEGER PRIMARY KEY AUTOINCREMENT,
            order_id       INTEGER NOT NULL,
            kind           TEXT    NOT NULL,
            currency_code  TEXT    NOT NULL,
            amount         REAL    NOT NULL,
            amount_in_base REAL    NOT NULL,
            FOREIGN KEY (order_id) REFERENCES orders(id)
          )
        ''');
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_order_tenders_order ON order_tenders(order_id)',
        );
      } catch (_) {}
    }

    if (oldVersion < 14) {
      // The shop's Arabic name, shown in the app and on receipts when the
      // app or receipt is in Arabic (the Cave shop has one per language).
      try {
        await db.execute('ALTER TABLE shop_profile ADD COLUMN name_ar TEXT');
      } catch (_) {}
    }

    if (oldVersion < 16) {
      // Restaurants: open bills per table (kept on this computer, so they
      // work offline) and the table a sale was for.
      try {
        await db.execute('''
        CREATE TABLE IF NOT EXISTS table_tabs (
          table_name TEXT PRIMARY KEY,
          items      TEXT NOT NULL DEFAULT '[]',
          sent       TEXT NOT NULL DEFAULT '{}',
          note       TEXT,
          opened_at  TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT
        )
        ''');
      } catch (_) {}
      try {
        await db.execute('ALTER TABLE orders ADD COLUMN table_number TEXT');
      } catch (_) {}
    }

    if (oldVersion < 22) {
      final columns = await db.rawQuery('PRAGMA table_info(orders)');
      if (columns.isNotEmpty &&
          !columns.any((column) => column['name'] == 'stock_applied')) {
        await db.execute(
          'ALTER TABLE orders ADD COLUMN stock_applied INTEGER NOT NULL DEFAULT 0',
        );
        // Older versions did not record this per sale. Preserve the previous
        // tracked shop's pending local deductions when upgrading.
        if (columns.any((column) => column['name'] == 'source') &&
            columns.any((column) => column['name'] == 'sync_status')) {
          await db.execute(
            "UPDATE orders SET stock_applied = 1 WHERE source = 'pos' AND sync_status = 'pending' AND (SELECT track_stock FROM shop_profile WHERE id = 1) = 1",
          );
        }
      }
    }

    if (oldVersion < 23) {
      final columns = await db.rawQuery('PRAGMA table_info(orders)');
      if (columns.isNotEmpty) {
        if (!columns.any((column) => column['name'] == 'is_archived')) {
          await db.execute(
            'ALTER TABLE orders ADD COLUMN is_archived INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (!columns.any((column) => column['name'] == 'archive_id')) {
          await db.execute('ALTER TABLE orders ADD COLUMN archive_id TEXT');
        }
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_orders_active_date ON orders(is_archived, created_at)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_orders_archive ON orders(archive_id, created_at)',
        );
      }
      await db.execute(
        "CREATE TABLE IF NOT EXISTS local_order_archives (id TEXT PRIMARY KEY, created_at TEXT NOT NULL, cutoff TEXT NOT NULL, order_count INTEGER NOT NULL, summary_json TEXT NOT NULL, backup_path TEXT NOT NULL, backup_sha256 TEXT NOT NULL, report_path TEXT NOT NULL, csv_path TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'archived')",
      );
    }

    if (oldVersion < 21) {
      // Online orders kept with their progress (received -> delivered),
      // type, where they came from, the customer's phone and tracking
      // code; and payments on any order retried until they reach the
      // cloud (they used to be tried once).
      for (final sql in [
        'ALTER TABLE orders ADD COLUMN fulfillment_status TEXT',
        'ALTER TABLE orders ADD COLUMN order_type TEXT',
        'ALTER TABLE orders ADD COLUMN origin TEXT',
        'ALTER TABLE orders ADD COLUMN customer_phone TEXT',
        'ALTER TABLE orders ADD COLUMN review_token TEXT',
        "ALTER TABLE due_payments ADD COLUMN sync_status TEXT NOT NULL DEFAULT 'pending'",
      ]) {
        try {
          await db.execute(sql);
        } catch (_) {}
      }
    }

    if (oldVersion < 20) {
      // Restaurants: a note per line ("no onions") and the dine-in
      // service charge on a sale.
      for (final sql in [
        'ALTER TABLE order_items ADD COLUMN note TEXT',
        'ALTER TABLE orders ADD COLUMN service_charge REAL NOT NULL DEFAULT 0',
        'ALTER TABLE orders ADD COLUMN service_charge_percent REAL NOT NULL DEFAULT 0',
      ]) {
        try {
          await db.execute(sql);
        } catch (_) {}
      }
    }

    if (oldVersion < 19) {
      // Orders to suppliers and stock received, synced with the cloud.
      try {
        await db.execute(purchasesTableSql);
      } catch (_) {}
    }

    if (oldVersion < 18) {
      // Shop expenses (rent, salaries, bills), synced with the cloud.
      try {
        await db.execute(expensesTableSql);
      } catch (_) {}
    }

    if (oldVersion < 17) {
      // A short PIN per person, to switch users quickly at the till.
      try {
        await db.execute('ALTER TABLE users ADD COLUMN pin_hash TEXT');
      } catch (_) {}
    }

    if (oldVersion < 15) {
      // What each sold item cost the shop at sale time, for profit reports.
      // Older sales get today's product cost as the best estimate.
      try {
        await db.execute(
          'ALTER TABLE order_items ADD COLUMN unit_cost REAL NOT NULL DEFAULT 0',
        );
      } catch (_) {}
      try {
        // A loyalty reward used on this sale (pushed as loyaltyRedeemed).
        await db.execute(
          'ALTER TABLE orders ADD COLUMN loyalty_redeemed INTEGER NOT NULL DEFAULT 0',
        );
      } catch (_) {}
      try {
        await db.execute(
          'UPDATE order_items SET unit_cost = COALESCE((SELECT cost_price '
          'FROM products WHERE products.id = order_items.product_id), 0)',
        );
      } catch (_) {}
    }
    if (oldVersion < 25) {
      final orderColumns = await db.rawQuery('PRAGMA table_info(orders)');
      if (orderColumns.isNotEmpty &&
          !orderColumns.any(
            (row) => row['name'] == 'currency_decimal_places',
          )) {
        // Existing monetary rows are deliberately not relabeled or recalculated.
        await db.execute(
          'ALTER TABLE orders ADD COLUMN currency_decimal_places INTEGER',
        );
      }
      final paymentColumns = await db.rawQuery(
        'PRAGMA table_info(due_payments)',
      );
      if (paymentColumns.isNotEmpty) {
        if (!paymentColumns.any((row) => row['name'] == 'operation_id')) {
          await db.execute(
            'ALTER TABLE due_payments ADD COLUMN operation_id TEXT',
          );
        }
        await db.execute(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_due_payment_operation ON due_payments(operation_id) WHERE operation_id IS NOT NULL',
        );
      }
    }
    if (oldVersion < 26) {
      final orderColumns = await db.rawQuery('PRAGMA table_info(orders)');
      if (orderColumns.isNotEmpty &&
          !orderColumns.any((row) => row['name'] == 'remote_receipt_number')) {
        await db.execute(
          'ALTER TABLE orders ADD COLUMN remote_receipt_number TEXT',
        );
      }
      final paymentColumns = await db.rawQuery(
        'PRAGMA table_info(due_payments)',
      );
      if (paymentColumns.isNotEmpty &&
          !paymentColumns.any((row) => row['name'] == 'cloud_payment_id')) {
        await db.execute(
          'ALTER TABLE due_payments ADD COLUMN cloud_payment_id TEXT',
        );
      }
      await db.execute(cloudOrderStateTableSql);
      for (final name in [
        'branch_id',
        'branch_name',
        'branch_address',
        'branch_phone',
      ]) {
        if (orderColumns.isNotEmpty &&
            !orderColumns.any((row) => row['name'] == name)) {
          await db.execute('ALTER TABLE orders ADD COLUMN $name TEXT');
        }
      }
      await db.execute(stockCountBaselineSql);
      await db.execute(stockCountIntentsSql);
      final purchaseColumns = await db.rawQuery('PRAGMA table_info(purchases)');
      for (final entry
          in {
            'currency_code': 'TEXT',
            'currency_decimal_places': 'INTEGER',
            'shop_id': 'TEXT',
            'actor_uid': 'TEXT',
            'inventory_mode': 'TEXT',
          }.entries) {
        if (purchaseColumns.isNotEmpty &&
            !purchaseColumns.any((row) => row['name'] == entry.key)) {
          await db.execute(
            'ALTER TABLE purchases ADD COLUMN ${entry.key} ${entry.value}',
          );
        }
      }
      final productColumns = await db.rawQuery('PRAGMA table_info(products)');
      for (final name in [
        'initial_stock_mode',
        'initial_stock_shop_id',
        'initial_stock_branch_id',
      ]) {
        if (productColumns.isNotEmpty &&
            !productColumns.any((row) => row['name'] == name)) {
          await db.execute('ALTER TABLE products ADD COLUMN $name TEXT');
        }
      }
      if (productColumns.isNotEmpty &&
          !productColumns.any(
            (row) => row['name'] == 'initial_stock_quantity',
          )) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN initial_stock_quantity REAL',
        );
      }
    }
    if (oldVersion < 29) {
      for (final table in ['orders', 'due_payments']) {
        final columns = await db.rawQuery('PRAGMA table_info($table)');
        for (final name in ['cloud_actor_uid', 'cloud_shop_id']) {
          if (columns.isNotEmpty &&
              !columns.any((row) => row['name'] == name)) {
            await db.execute('ALTER TABLE $table ADD COLUMN $name TEXT');
          }
        }
      }
    }
    if (oldVersion < 30) await db.execute(ExactWireIntentStore.schema);
    if (oldVersion < 31) {
      await db.execute(cloudOrderRefreshVersionSql);
      // Previous generic conflicts cannot be distinguished from an old
      // post-ack refresh fence; do not silently clear them without a watermark.
      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='cloud_order_state'",
      );
      if (tables.isNotEmpty) {
        await db.execute(
          "INSERT OR IGNORE INTO cloud_order_refresh_versions (cloud_id,seconds,nanos,must_refresh) SELECT cloud_id,NULL,NULL,1 FROM cloud_order_state WHERE conflict='ORDER_RECONCILIATION_REQUIRED'",
        );
      }
    }
    if (oldVersion < 32) {
      final columns =
          (await db.rawQuery(
            'PRAGMA table_info(expenses)',
          )).map((r) => r['name']).toSet();
      if (columns.isNotEmpty) {
        if (!columns.contains('currency_code')) {
          await db.execute(
            'ALTER TABLE expenses ADD COLUMN currency_code TEXT',
          );
        }
        if (!columns.contains('currency_decimal_places')) {
          await db.execute(
            'ALTER TABLE expenses ADD COLUMN currency_decimal_places INTEGER',
          );
        }
      }
    }
    // Minimal migration fixtures may omit money fields; real supported schemas include them.
    final archiveColumns =
        (await db.rawQuery(
          'PRAGMA table_info(orders)',
        )).map((row) => row['name']).toSet();
    if (archiveColumns.containsAll([
      'is_archived',
      'archive_id',
      'status',
      'paid_amount',
      'due_amount',
      'total_amount',
      'fulfillment_status',
    ])) {
      await db.execute(archiveChangeTriggerSql);
    }
    if (oldVersion < 27) await installInventorySchema(db, baseline: true);
    if (oldVersion == 27) await installInventorySchema(db, baseline: false);
    if (oldVersion < 33) await db.execute(_receiptItemsIndex);
  }

  /// Seeds the database with a default owner and base currency.
  Future<void> _seedDefaults() async {
    // Default currency
    final currencies = await _db!.query('currencies');
    if (currencies.isEmpty) {
      await _db!.insert('currencies', {
        'code': 'USD',
        'name': 'US Dollar',
        'symbol': '\$',
        'rate_to_base': 1.0,
      });
    }

    // Default shop profile
    final shop = await _db!.query('shop_profile');
    if (shop.isEmpty) {
      await _db!.insert('shop_profile', {
        'id': 1,
        'name': 'Cave',
        'phone': seedPlaceholderPhone,
        'receipt_footer': 'www.cave.technology | info@cave.technology',
        'base_currency': 'USD',
      });
    }

    // Default owner account (username: admin) - only for a database with no
    // users at all. Keyed on "no users" rather than "no user named admin"
    // because the owner renames admin during first-run setup; re-seeding on
    // the missing name would resurrect a second owner with the factory
    // password on the next launch.
    final userCount =
        (await _db!.rawQuery('SELECT COUNT(*) AS c FROM users')).first['c']
            as int;
    if (userCount == 0) {
      const defaultHash =
          'a179aeaf886e49b93a1dce43372b40c3ae27411ba07e4aa6a076dff2bd65eae2';
      await _db!.insert('users', {
        'username': 'admin',
        'display_name': 'Admin',
        'role': 'owner',
        'password_hash': defaultHash,
        'is_active': 1,
      });
    } else {
      final adminRows = await _db!.query(
        'users',
        where: 'username = ?',
        whereArgs: ['admin'],
      );
      if (adminRows.isNotEmpty) {
        final displayName = adminRows.first['display_name'] as String?;
        final updates = <String, Object?>{'role': 'owner', 'is_active': 1};
        if (displayName == null || displayName.trim().isEmpty) {
          updates['display_name'] = 'Admin';
        }
        await _db!.update(
          'users',
          updates,
          where: 'username = ?',
          whereArgs: ['admin'],
        );
      }
    }
  }

  /// Returns the path of the current database file.
  Future<String> get databasePath async {
    final path = _databaseFilePath;
    if (path == null) throw StateError('Database has not been initialized.');
    return path;
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}
