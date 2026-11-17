// Real end-to-end coverage of BackupService against a temp SQLite database
// (no prior test file covered this at all): does createBackup() actually
// produce a zip with the real data in it, does the scheduled auto-backup
// actually run and write a usable .db file, does restoreBackup() really
// bring data back, and does previewDatabase() actually work against a real
// backup. Two real bugs were found and fixed while writing these tests
// (both in backup_service.dart): createBackup() didn't checkpoint the WAL
// before copying the live db file, so a lightly-used database's backup
// could be missing whole tables, not just recent rows; and
// previewDatabase() opened its (always-standalone, sidecar-less) copy
// readOnly, which SQLite cannot do for a WAL-mode file at all - every real
// backup would fail to preview.
import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'package:cave_restaurants/core/database/restore_recovery.dart';

import 'package:archive/archive.dart';
import 'package:csv/csv.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:cave_restaurants/core/services/app_info_service.dart';
import 'package:cave_restaurants/core/services/backup_history_service.dart';
import 'package:cave_restaurants/core/services/backup_archive_worker.dart'
    show backupFileChecksum;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  bool unavailable = false;

  @override
  Future<String?> getApplicationSupportPath() async {
    if (unavailable) {
      throw StateError('Platform path lookup is unavailable during quit');
    }
    return basePath;
  }
}

// Deliberately NOT opened readOnly: a standalone copy of a WAL-mode
// database file (no accompanying -wal/-shm sidecars, which is exactly
// what a zip/file-copy backup produces) cannot be opened read-only by
// SQLite at all - see the previewDatabase() fix below, which hit this
// for real. Opening it writable here is fine since these are always
// throwaway extracted copies, never the live database.
Future<bool> _dbFileContainsCurrency(String dbPath, String code) async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(dbPath);
  try {
    final rows = await db.query(
      'currencies',
      where: 'code = ?',
      whereArgs: [code],
    );
    return rows.isNotEmpty;
  } finally {
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late BackupService backups;
  late PreferencesService prefs;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_backup_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    prefs = PreferencesService();
    await prefs.ensureTable();
    backups = BackupService();
  });

  tearDown(() async {
    if (AppDatabase.instance.isOpen) {
      await AppDatabase.instance.close();
    }
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test(
    'versioned ZIP and automatic backups preserve browsable history and portable exports',
    () async {
      PackageInfo.setMockInitialValues(
        appName: 'Cave Restaurants',
        packageName: 'technology.cave.restaurants',
        version: '1.2.0',
        buildNumber: '3',
        buildSignature: '',
      );
      await AppInfoService.initialize();
      final image = File(
        p.join(tempDir.path, 'product_images', 'historic.png'),
      );
      await image.create(recursive: true);
      await image.writeAsBytes(
        await File('assets/images/cave_logo.png').readAsBytes(),
      );
      final db = AppDatabase.instance.db;
      final product = await db.insert('products', {
        'name': 'Historic Tea',
        'sku': 'TEA-1',
        'barcode': '123',
        'sell_price': 5,
        'cost_price': 2,
        'stock_qty': 10,
        'image_path': r'C:\OldTill\product_images\historic.png',
      });
      final order = await db.insert('orders', {
        'receipt_number': 'HISTORY-1',
        'user_id': 1,
        'subtotal': 10,
        'total_amount': 10,
        'paid_amount': 6,
        'due_amount': 4,
        'created_at': '2000-01-01',
      });
      await db.insert('order_items', {
        'order_id': order,
        'product_id': product,
        'product_name': 'Historic Tea',
        'qty': 2,
        'unit_price': 5,
        'line_total': 10,
      });
      final zip = await backups.createBackup();
      final originalChecksum = await backupFileChecksum(zip);
      final archive = ZipDecoder().decodeBytes(await File(zip).readAsBytes());
      final manifest = jsonDecode(
        utf8.decode(
          archive.files
                  .firstWhere((file) => file.name == 'backup-manifest.json')
                  .content
              as List<int>,
        ),
      );
      expect(manifest['version'], 3);
      expect(manifest['metadata']['appVersion'], '1.2.0');
      expect(manifest['metadata']['appBuild'], '3');
      expect(manifest['metadata']['schemaVersion'], AppDatabase.schemaVersion);
      final names = archive.files.map((file) => file.name).toSet();
      expect(
        names,
        containsAll([
          'portable_exports/products.csv',
          'portable_exports/orders.csv',
          'portable_exports/summary.pdf',
          'portable_exports/metadata.json',
          'portable_exports/README.txt',
        ]),
      );
      expect(names, isNot(contains('portable_exports/users.csv')));
      expect(names, isNot(contains('portable_exports/app_settings.csv')));
      expect(
        utf8.decode(
          archive.files
                  .firstWhere(
                    (file) => file.name == 'portable_exports/orders.csv',
                  )
                  .content
              as List<int>,
        ),
        contains('HISTORY-1'),
      );
      await db.update(
        'products',
        {'name': 'Current Tea'},
        where: 'id = ?',
        whereArgs: [product],
      );
      await db.update(
        'orders',
        {'total_amount': 1000},
        where: 'id = ?',
        whereArgs: [order],
      );
      final history = await BackupHistorySession.open(zip);
      final staging = history.root.path;
      try {
        expect(
          (await history.rows('products', search: 'Historic')).single['name'],
          'Historic Tea',
        );
        expect((await history.rows('orders')).single['total_amount'], 10);
        expect((await history.orderItems(order)).single['qty'], 2);
        expect((await history.totals()).single['due'], 4);
        expect(
          history.imagePath(
            (await history.rows('products')).single['image_path'],
          ),
          startsWith(staging),
        );
        expect(await history.rows('app_settings'), isEmpty);
      } finally {
        await history.close();
      }
      expect(await Directory(staging).exists(), isFalse);
      expect(await backupFileChecksum(zip), originalChecksum);
      expect((await db.query('products')).single['name'], 'Current Tea');
      final automatic = await backups.backupOnClose(
        prefs,
        throwOnFailure: true,
      );
      final closeHistory = await BackupHistorySession.open(automatic!);
      try {
        expect(closeHistory.metadata['appVersion'], '1.2.0');
        expect(closeHistory.metadata['appBuild'], '3');
      } finally {
        await closeHistory.close();
      }
    },
  );

  test('version 2 manifests remain supported alongside version 3', () async {
    final current = ZipDecoder().decodeBytes(
      await File(await backups.createBackup()).readAsBytes(),
    );
    final manifest =
        jsonDecode(
              utf8.decode(
                current.files
                        .firstWhere(
                          (file) => file.name == 'backup-manifest.json',
                        )
                        .content
                    as List<int>,
              ),
            )
            as Map<String, dynamic>;
    manifest['version'] = 2;
    manifest.remove('metadata');
    manifest['files'] =
        (manifest['files'] as List)
            .where(
              (row) => !(row['path'] as String).startsWith('portable_exports/'),
            )
            .toList();
    final legacy = Archive();
    for (final file in current.files) {
      if (file.name != 'backup-manifest.json' &&
          !file.name.startsWith('portable_exports/')) {
        legacy.addFile(file);
      }
    }
    legacy.addFile(
      ArchiveFile.string('backup-manifest.json', jsonEncode(manifest)),
    );
    final path = p.join(tempDir.path, 'version2.zip');
    await File(path).writeAsBytes(ZipEncoder().encode(legacy));
    final verified = await backups.verifyBackup(path);
    expect((verified['manifest'] as Map)['version'], 2);
    final history = await BackupHistorySession.open(path);
    try {
      expect(history.tables, contains('orders'));
    } finally {
      await history.close();
    }
  });

  test(
    'portable CSV export keeps every row across batches and escapes spreadsheet formulas',
    () async {
      final batch = AppDatabase.instance.db.batch();
      for (var i = 0; i < 1201; i++) {
        batch.insert('products', {
          'name': i == 1200 ? '=1+1' : 'Tea $i',
          'sku': 'TEA-$i',
          'barcode': '$i',
          'sell_price': 1.5,
        });
      }
      await batch.commit(noResult: true);
      final zip = ZipDecoder().decodeBytes(
        await File(await backups.createBackup()).readAsBytes(),
      );
      final file = zip.files.firstWhere(
        (file) => file.name == 'portable_exports/products.csv',
      );
      final rows = const CsvToListConverter(
        eol: '\n',
      ).convert(utf8.decode(file.content as List<int>));
      expect(rows.length, 1202);
      final name = rows.first.indexOf('name');
      expect(rows.last[name], "'=1+1");
      expect(rows.skip(1).map((row) => row.first).toSet().length, 1201);
    },
  );

  test(
    'older backups without metadata can be browsed without migration',
    () async {
      final path = p.join(tempDir.path, 'legacy.db');
      final legacy = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await legacy.execute(
        'CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, sell_price REAL)',
      );
      await legacy.insert('products', {
        'id': 1,
        'name': 'Old Tea',
        'sell_price': 1.5,
      });
      await legacy.close();
      final before = await backupFileChecksum(path);
      final history = await BackupHistorySession.open(path);
      try {
        expect(history.metadata, isEmpty);
        expect((await history.rows('products')).single['sell_price'], 1.5);
        expect(await history.rows('orders'), isEmpty);
      } finally {
        await history.close();
      }
      expect(await backupFileChecksum(path), before);
      expect(AppDatabase.instance.isOpen, isTrue);
    },
  );

  test(
    'cancelled close queued behind a transaction does not publish a backup',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final transaction = AppDatabase.instance.db.transaction((txn) async {
        await txn.rawQuery('SELECT 1');
        entered.complete();
        await release.future;
      });
      await entered.future;
      final cancellation = BackupCancellation();
      final progress = <BackupProgress>[];
      final pending = backups.backupOnClose(
        prefs,
        throwOnFailure: true,
        cancellation: cancellation,
        onProgress: progress.add,
      );
      final rejected = expectLater(pending, throwsA(isA<BackupCancelled>()));
      try {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(progress.map((value) => value.stage), ['preparing']);
        cancellation.cancel();
      } finally {
        release.complete();
        await transaction;
      }
      await rejected;
      expect(BackupService.isBusy, isFalse);
      expect(
        await Directory(p.join(tempDir.path, 'backups', 'auto')).exists(),
        isFalse,
      );
      final retry = await backups.backupOnClose(prefs, throwOnFailure: true);
      expect(await File(retry!).exists(), isTrue);
    },
  );

  test(
    'createBackup() produces a real zip containing the live database',
    () async {
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'EUR',
        'name': 'Euro',
        'symbol': '€',
        'rate_to_base': 0.9,
      });
      // Force a WAL checkpoint first so this test isolates the zip/archive
      // mechanics - the WAL-gap itself is covered separately below.
      await AppDatabase.instance.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');

      final zipPath = await backups.createBackup();
      expect(await File(zipPath).exists(), isTrue);

      final archive = ZipDecoder().decodeBytes(
        await File(zipPath).readAsBytes(),
      );
      final dbEntry = archive.files.firstWhere(
        (f) => f.name == 'cave_restaurants.db',
      );
      final extractedPath = p.join(tempDir.path, 'extracted.db');
      await File(extractedPath).writeAsBytes(dbEntry.content as List<int>);

      expect(await _dbFileContainsCurrency(extractedPath, 'EUR'), isTrue);
    },
  );

  test(
    'full restore preserves orders, payments, pending stock and portable shop images',
    () async {
      final db = AppDatabase.instance.db;
      final bytes = await File('assets/images/cave_logo.png').readAsBytes();
      final files = [
        'product_images/item.png',
        'logos/shop.png',
        'logos/qr.png',
      ];
      for (final relative in files) {
        final file = File(p.join(tempDir.path, relative));
        await file.create(recursive: true);
        await file.writeAsBytes(bytes);
      }
      final customer = await db.insert('customers', {
        'name': 'Backup customer',
        'total_orders': 1,
        'total_spent': 10,
      });
      final product = await db.insert('products', {
        'name': 'Backup product',
        'sku': 'backup-sku',
        'barcode': 'backup-code',
        'sell_price': 10,
        'stock_qty': 9,
        'image_path': r'C:\Old POS\product_images\item.png',
      });
      final order = await db.insert('orders', {
        'receipt_number': 'BACKUP-1',
        'customer_id': customer,
        'user_id': 1,
        'subtotal': 10,
        'total_amount': 10,
        'paid_amount': 4,
        'due_amount': 6,
        'status': 'partially_paid',
        'sync_status': 'pending',
        'stock_applied': 1,
        'cloud_id': 'pos_backup_unique',
      });
      await db.insert('order_items', {
        'order_id': order,
        'product_id': product,
        'product_name': 'Backup product',
        'qty': 1,
        'unit_price': 10,
        'line_total': 10,
      });
      await db.insert('due_payments', {
        'order_id': order,
        'amount': 2,
        'user_id': 1,
        'sync_status': 'pending',
      });
      await db.update('shop_profile', {
        'logo_path': '/old-computer/logos/shop.png',
      }, where: 'id = 1');
      await const WhishSettings(
        enabled: true,
        qrLocalPath: '/old-computer/logos/qr.png',
      ).save(prefs);
      final backup = await backups.createBackup();
      final archive = ZipDecoder().decodeBytes(
        await File(backup).readAsBytes(),
      );
      for (final relative in files) {
        expect(
          archive.files.any(
            (file) => file.name.replaceAll('\\', '/') == relative,
          ),
          isTrue,
        );
        await File(p.join(tempDir.path, relative)).delete();
      }
      // Also accept older Windows ZIPs when restoring on a different platform.
      final windowsArchive = Archive();
      for (final file in archive.files) {
        if (file.isFile) {
          windowsArchive.addFile(
            ArchiveFile(
              file.name.replaceAll('/', '\\'),
              file.size,
              file.content,
            ),
          );
        }
      }
      await File(backup).writeAsBytes(ZipEncoder().encode(windowsArchive));
      await db.update(
        'products',
        {'stock_qty': 0},
        where: 'id = ?',
        whereArgs: [product],
      );
      await db.update(
        'orders',
        {'due_amount': 0, 'sync_status': 'synced'},
        where: 'id = ?',
        whereArgs: [order],
      );
      await db.delete('due_payments');
      await backups.restoreBackup(backup);
      final restored = AppDatabase.instance.db;
      final sale =
          (await restored.query(
            'orders',
            where: 'id = ?',
            whereArgs: [order],
          )).single;
      expect(sale['due_amount'], 6);
      expect(sale['paid_amount'], 4);
      expect(sale['sync_status'], 'pending');
      expect(sale['stock_applied'], 1);
      expect(sale['cloud_id'], 'pos_backup_unique');
      final item =
          (await restored.query(
            'products',
            where: 'id = ?',
            whereArgs: [product],
          )).single;
      expect(item['stock_qty'], 9);
      expect(
        item['image_path'],
        p.join(tempDir.path, 'product_images', 'item.png'),
      );
      expect((await restored.query('order_items')).single['order_id'], order);
      expect((await restored.query('due_payments')).single['amount'], 2);
      expect(
        (await restored.query('shop_profile')).single['logo_path'],
        p.join(tempDir.path, 'logos', 'shop.png'),
      );
      expect(
        (await WhishSettings.load(prefs)).qrLocalPath,
        p.join(tempDir.path, 'logos', 'qr.png'),
      );
      for (final relative in files) {
        expect(await File(p.join(tempDir.path, relative)).readAsBytes(), bytes);
      }
      expect(await restored.rawQuery('PRAGMA integrity_check'), [
        {'integrity_check': 'ok'},
      ]);
      expect(await restored.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );

  test(
    'a committed WAL write is included in a consistent manual backup snapshot',
    () async {
      // No checkpoint anywhere in this test before or around the insert -
      // on a fresh temp database, even the CREATE TABLE statements from
      // AppDatabase's own onCreate can still be sitting unflushed in the
      // WAL file at this point. Before the fix, this reproduced with
      // "no such table: currencies" - not just a missing row, a missing
      // table, since nothing had ever been checkpointed into the main
      // cave_restaurants.db file createBackup() reads raw bytes from.
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'GBP',
        'name': 'British Pound',
        'symbol': '£',
        'rate_to_base': 0.79,
      });

      final zipPath = await backups.createBackup();
      final archive = ZipDecoder().decodeBytes(
        await File(zipPath).readAsBytes(),
      );
      final dbEntry = archive.files.firstWhere(
        (f) => f.name == 'cave_restaurants.db',
      );
      final extractedPath = p.join(tempDir.path, 'extracted_gbp.db');
      await File(extractedPath).writeAsBytes(dbEntry.content as List<int>);

      expect(await _dbFileContainsCurrency(extractedPath, 'GBP'), isTrue);
    },
  );

  test(
    'previewDatabase() can actually open a real backup zip (it could not before this fix)',
    () async {
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'CHF',
        'name': 'Swiss Franc',
        'symbol': 'CHF',
        'rate_to_base': 0.88,
      });
      final zipPath = await backups.createBackup();

      final preview = await backups.previewDatabase(zipPath);

      expect(preview.missingTables, isEmpty);
      expect(preview.tableCounts['currencies'], greaterThanOrEqualTo(1));
    },
  );

  test(
    'the scheduled auto backup snapshot includes the latest committed data',
    () async {
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'JPY',
        'name': 'Japanese Yen',
        'symbol': '¥',
        'rate_to_base': 150,
      });

      await prefs.setBool(BackupService.autoBackupEnabledKey, true);
      // A time in the past today, so ensureScheduledAutoBackup treats it as due.
      await prefs.setString(BackupService.autoBackupTimeKey, '00:00');

      await backups.ensureScheduledAutoBackup(prefs);

      final autoDir = await backups.resolveAutoBackupDirectory(
        ensureExists: false,
      );
      final files =
          await autoDir.list().where((e) => e.path.endsWith('.db')).toList();
      expect(
        files,
        isNotEmpty,
        reason: 'ensureScheduledAutoBackup should have written a .db file',
      );

      expect(await _dbFileContainsCurrency(files.first.path, 'JPY'), isTrue);
    },
  );

  test(
    'ensureScheduledAutoBackup does not run twice on the same day',
    () async {
      await prefs.setBool(BackupService.autoBackupEnabledKey, true);
      await prefs.setString(BackupService.autoBackupTimeKey, '00:00');

      await backups.ensureScheduledAutoBackup(prefs);
      final autoDir = await backups.resolveAutoBackupDirectory(
        ensureExists: false,
      );
      final firstRun =
          await autoDir.list().where((e) => e.path.endsWith('.db')).toList();
      expect(firstRun, hasLength(1));

      await backups.ensureScheduledAutoBackup(prefs);
      final secondRun =
          await autoDir.list().where((e) => e.path.endsWith('.db')).toList();
      expect(
        secondRun,
        hasLength(1),
        reason: 'already ran today - should be a no-op',
      );
    },
  );

  test(
    'disabling auto backup means ensureScheduledAutoBackup does nothing',
    () async {
      await prefs.setBool(BackupService.autoBackupEnabledKey, false);
      await prefs.setString(BackupService.autoBackupTimeKey, '00:00');

      await backups.ensureScheduledAutoBackup(prefs);

      final autoDir = await backups.resolveAutoBackupDirectory(
        ensureExists: false,
      );
      expect(await autoDir.exists(), isFalse);
    },
  );

  group('backupOnClose', () {
    Future<List<String>> autoFiles() async {
      final dir = await backups.resolveAutoBackupDirectory(ensureExists: false);
      if (!await dir.exists()) return [];
      return (await dir.list().toList()).map((e) => p.basename(e.path)).toList()
        ..sort();
    }

    test(
      'writes a current, openable database snapshot and marks today as backed up',
      () async {
        await AppDatabase.instance.db.insert('currencies', {
          'code': 'AUD',
          'name': 'Australian Dollar',
          'symbol': r'A$',
          'rate_to_base': 1.5,
        });

        final path = await backups.backupOnClose(prefs);

        expect(path, isNotNull);
        expect(p.basename(path!), endsWith('_close.db'));
        expect(await _dbFileContainsCurrency(path, 'AUD'), isTrue);
        expect(
          await prefs.getString(BackupService.lastAutoBackupDateKey),
          isNotNull,
        );
      },
    );

    test(
      'closing several times in one day keeps a single, latest file for that day',
      () async {
        await backups.backupOnClose(prefs);
        await AppDatabase.instance.db.insert('currencies', {
          'code': 'NZD',
          'name': 'NZ Dollar',
          'symbol': r'NZ$',
          'rate_to_base': 1.6,
        });
        final path = await backups.backupOnClose(prefs);

        final files = await autoFiles();
        expect(files.where((f) => f.endsWith('_close.db')), hasLength(1));
        expect(files.where((f) => f.endsWith('.tmp')), isEmpty);
        expect(await _dbFileContainsCurrency(path!, 'NZD'), isTrue);
      },
    );

    test('does nothing when automatic backups are switched off', () async {
      await prefs.setBool(BackupService.autoBackupEnabledKey, false);
      expect(await backups.backupOnClose(prefs), isNull);
      expect(await autoFiles(), isEmpty);
    });

    test(
      'retention counts days, not files - a busy day never pushes out older days',
      () async {
        await prefs.setInt(BackupService.autoBackupRetentionDaysKey, 3);
        await prefs.setString(BackupService.autoBackupTimeKey, '00:00');
        var now = DateTime(2030, 1, 1, 2);
        final clocked = BackupService(now: () => now);
        for (var day = 1; day <= 4; day++) {
          now = DateTime(2030, 1, day, 2);
          await clocked.ensureScheduledAutoBackup(prefs);
          await clocked.backupOnClose(prefs, throwOnFailure: true);
        }
        final files = await autoFiles();
        expect(files, hasLength(6));
        expect(files.where((name) => name.contains('2030-01-01')), isEmpty);
        for (final day in ['02', '03', '04']) {
          final dayFiles = files.where((name) => name.contains('2030-01-$day'));
          expect(
            dayFiles.where((name) => name.endsWith('_0200.db')),
            hasLength(1),
          );
          expect(
            dayFiles.where((name) => name.endsWith('_close.db')),
            hasLength(1),
          );
        }
      },
    );

    test(
      'close-time backups show up in listBackups alongside manual zips',
      () async {
        await backups.createBackup();
        await backups.backupOnClose(prefs);

        final names = (await backups.listBackups()).map(
          (f) => p.basename(f.path),
        );
        expect(names.where((n) => n.endsWith('.zip')), hasLength(1));
        expect(names.where((n) => n.endsWith('_close.db')), hasLength(1));
      },
    );
  });

  group('restoreBackup hardening', () {
    test('restores directly from a close-time .db snapshot', () async {
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'SEK',
        'name': 'Swedish Krona',
        'symbol': 'kr',
        'rate_to_base': 10.5,
      });
      final snapshot = await backups.backupOnClose(prefs);
      await AppDatabase.instance.db.delete(
        'currencies',
        where: 'code = ?',
        whereArgs: ['SEK'],
      );

      await backups.restoreBackup(snapshot!);

      final rows = await AppDatabase.instance.db.query(
        'currencies',
        where: 'code = ?',
        whereArgs: ['SEK'],
      );
      expect(rows, isNotEmpty);
    });

    test(
      'an invalid file is rejected before the live database is touched',
      () async {
        await AppDatabase.instance.db.insert('currencies', {
          'code': 'NOK',
          'name': 'Norwegian Krone',
          'symbol': 'kr',
          'rate_to_base': 10.7,
        });
        final junk = File(p.join(tempDir.path, 'not_a_backup.db'));
        await junk.writeAsString('definitely not sqlite');

        await expectLater(
          backups.restoreBackup(junk.path),
          throwsA(isA<FileSystemException>()),
        );

        expect(AppDatabase.instance.db.isOpen, isTrue);
        final rows = await AppDatabase.instance.db.query(
          'currencies',
          where: 'code = ?',
          whereArgs: ['NOK'],
        );
        expect(rows, isNotEmpty, reason: 'live data must be untouched');
      },
    );

    test(
      'the database being replaced is kept as a pre-restore snapshot (undo)',
      () async {
        final zipPath = await backups.createBackup();
        await AppDatabase.instance.db.insert('currencies', {
          'code': 'DKK',
          'name': 'Danish Krone',
          'symbol': 'kr',
          'rate_to_base': 6.9,
        });

        await backups.restoreBackup(zipPath);

        final autoDir = await backups.resolveAutoBackupDirectory(
          ensureExists: false,
        );
        final undo = (await autoDir.list().toList()).firstWhere(
          (f) => f.path.endsWith('_prerestore.db'),
        );
        expect(await _dbFileContainsCurrency(undo.path, 'DKK'), isTrue);
      },
    );

    test(
      'a zip entry trying to escape the app folder ("../") is not written',
      () async {
        final good = await backups.createBackup();
        final archive = ZipDecoder().decodeBytes(
          await File(good).readAsBytes(),
        );
        const evilName = '../escaped.txt';
        archive.addFile(ArchiveFile(evilName, 4, 'evil'.codeUnits));
        final evilZip = File(p.join(tempDir.path, 'evil.zip'));
        await evilZip.writeAsBytes(ZipEncoder().encode(archive));

        await backups.restoreBackup(evilZip.path);

        final escaped = File(p.normalize(p.join(tempDir.path, evilName)));
        expect(await escaped.exists(), isFalse);
      },
    );
  });

  test(
    'restoreBackup() brings back data that was captured in the backup',
    () async {
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'CAD',
        'name': 'Canadian Dollar',
        'symbol': r'C$',
        'rate_to_base': 1.35,
      });
      await AppDatabase.instance.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      final zipPath = await backups.createBackup();

      // Simulate data changing after the backup was taken.
      await AppDatabase.instance.db.delete(
        'currencies',
        where: 'code = ?',
        whereArgs: ['CAD'],
      );
      expect(
        await AppDatabase.instance.db.query(
          'currencies',
          where: 'code = ?',
          whereArgs: ['CAD'],
        ),
        isEmpty,
      );

      await backups.restoreBackup(zipPath);

      final restored = await AppDatabase.instance.db.query(
        'currencies',
        where: 'code = ?',
        whereArgs: ['CAD'],
      );
      expect(
        restored,
        isNotEmpty,
        reason: 'CAD should be back after restoring the earlier backup',
      );
    },
  );
  test('checksum corruption is rejected before replacing live data', () async {
    final zip = await backups.createBackup();
    final archive = ZipDecoder().decodeBytes(await File(zip).readAsBytes());
    final changed = Archive();
    for (final file in archive) {
      final bytes =
          file.name == 'cave_restaurants.db'
              ? [1, 2, 3]
              : file.content as List<int>;
      changed.addFile(ArchiveFile(file.name, bytes.length, bytes));
    }
    await File(zip).writeAsBytes(ZipEncoder().encode(changed));
    final owner = (await AppDatabase.instance.db.query('users')).first;
    await expectLater(
      backups.restoreBackup(zip),
      throwsA(isA<FileSystemException>()),
    );
    expect((await AppDatabase.instance.db.query('users')).first, owner);
    expect(
      await File(p.join(tempDir.path, '.restore-state.json')).exists(),
      isFalse,
    );
  });

  test(
    'cancelled or inaccessible backups keep the previous verified backup',
    () async {
      final good = await backups.createBackup();
      final bytes = await File(good).readAsBytes();
      final cancel = BackupCancellation()..cancel();
      await expectLater(
        backups.createBackup(cancellation: cancel),
        throwsA(isA<BackupCancelled>()),
      );
      final invalid = File(p.join(tempDir.path, 'not_a_folder'));
      await invalid.writeAsString('occupied');
      await expectLater(
        backups.createBackup(destinationPath: invalid.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        await prefs.getString(BackupService.lastVerifiedBackupPathKey),
        good,
      );
      expect(await File(good).readAsBytes(), bytes);
      expect(BackupService.isBusy, isFalse);
    },
  );

  test(
    'interrupted restore rolls database and image folders back on startup',
    () async {
      final image = File(p.join(tempDir.path, 'logos', 'owner.png'));
      await image.parent.create();
      await image.writeAsString('original logo');
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'CHF',
        'name': 'Franc',
        'symbol': 'F',
        'rate_to_base': 1,
      });
      await AppDatabase.instance.close();
      final work = await tempDir.createTemp('.restore_');
      final previous = Directory(p.join(work.path, 'previous'));
      await previous.create();
      for (final name in ['cave_restaurants.db', 'logos']) {
        await RestoreRecovery.move(
          p.join(tempDir.path, name),
          p.join(previous.path, name),
        );
      }
      await File(
        p.join(tempDir.path, 'cave_restaurants.db'),
      ).writeAsString('interrupted replacement');
      await image.parent.create();
      await image.writeAsString('wrong logo');
      await File(p.join(tempDir.path, '.restore-state.json')).writeAsString(
        jsonEncode({
          'version': 1,
          'work': p.basename(work.path),
          'entries': [
            {'name': 'cave_restaurants.db', 'existed': true},
            {'name': 'logos', 'existed': true},
          ],
        }),
      );
      await AppDatabase.instance.init();
      expect(
        await AppDatabase.instance.db.query(
          'currencies',
          where: 'code = ?',
          whereArgs: ['CHF'],
        ),
        isNotEmpty,
      );
      expect(await image.readAsString(), 'original logo');
      expect(await work.exists(), isFalse);
    },
  );

  test(
    'large image backup reports real progress and keeps the UI isolate responsive',
    () async {
      final image = File(p.join(tempDir.path, 'product_images', 'large.bin'));
      await image.parent.create();
      final sink = image.openWrite();
      for (var i = 0; i < 32; i++) {
        sink.add(List<int>.generate(1024 * 1024, (index) => (index + i) % 251));
      }
      await sink.close();
      final stages = <BackupProgress>[];
      var ticks = 0;
      final timer = Timer.periodic(
        const Duration(milliseconds: 5),
        (_) => ticks++,
      );
      late String zip;
      try {
        zip = await backups.createBackup(onProgress: stages.add);
      } finally {
        timer.cancel();
      }
      final verified = await backups.verifyBackup(zip);
      expect(verified['manifest'], isNotNull);
      expect(
        stages.any(
          (stage) =>
              stage.stage == 'saving' && stage.totalBytes >= 32 * 1024 * 1024,
        ),
        isTrue,
      );
      expect(stages.any((stage) => stage.stage == 'verifying'), isTrue);
      expect(stages.last.stage, 'done');
      expect(ticks, greaterThan(0));
    },
  );
  test(
    'restoring clears the barcode and product caches used by checkout',
    () async {
      ProductService.invalidateGlobalCache();
      final id = await AppDatabase.instance.db.insert('products', {
        'name': 'Original medicine',
        'sku': 'cached',
        'barcode': 'cached',
        'sell_price': 5,
      });
      final backup = await backups.createBackup();
      await AppDatabase.instance.db.update(
        'products',
        {'name': 'Changed medicine', 'sell_price': 99},
        where: 'id = ?',
        whereArgs: [id],
      );
      final products = ProductService(CloudSyncService());
      await products.warmUpCache();
      expect((await products.findByBarcode('cached'))!.sellPrice, 99);
      await backups.restoreBackup(backup);
      expect(
        (await products.findByBarcode('cached'))!.name,
        'Original medicine',
      );
      expect((await products.listProducts()).single.sellPrice, 5);
    },
  );
  test(
    'archive PDF and CSV paths survive a restore from another computer',
    () async {
      final folder = Directory(p.join(tempDir.path, 'archives', 'portable'));
      await folder.create(recursive: true);
      await File(
        p.join(folder.path, 'summary.pdf'),
      ).writeAsString('portable PDF');
      await File(
        p.join(folder.path, 'receipts.csv'),
      ).writeAsString('portable CSV');
      await AppDatabase.instance.db.insert('local_order_archives', {
        'id': 'portable',
        'created_at': '2020-01-01',
        'cutoff': '2020-01-01',
        'order_count': 0,
        'summary_json': '{}',
        'backup_path': 'previous-backup.zip',
        'backup_sha256': 'historical-checksum',
        'report_path': r'C:\Old PC\Cave\archives\portable\summary.pdf',
        'csv_path': r'C:\Old PC\Cave\archives\portable\receipts.csv',
      });
      final zip = await backups.createBackup();
      await folder.delete(recursive: true);
      await backups.restoreBackup(zip);
      final restored =
          (await AppDatabase.instance.db.query('local_order_archives')).single;
      expect(restored['report_path'], p.join(folder.path, 'summary.pdf'));
      expect(restored['csv_path'], p.join(folder.path, 'receipts.csv'));
      expect(
        await File(restored['csv_path'] as String).readAsString(),
        'portable CSV',
      );
    },
  );

  test(
    'empty close backup has definite progress and uses the initialized data path',
    () async {
      final paths = PathProviderPlatform.instance as _FakePathProvider;
      paths.unavailable = true;
      final progress = <BackupProgress>[];
      final clock = Stopwatch()..start();
      final path = await backups
          .backupOnClose(prefs, throwOnFailure: true, onProgress: progress.add)
          .timeout(const Duration(seconds: 5));
      clock.stop();
      expect(path, isNotNull);
      expect(progress.every((event) => event.fraction != null), isTrue);
      expect(progress.first.fraction, 0);
      expect(progress.last.fraction, 1);
      expect(
        progress.map((event) => event.stage),
        containsAllInOrder([
          'preparing',
          'saving',
          'verifying',
          'finishing',
          'done',
        ]),
      );
      final fractions = progress.map((event) => event.fraction!).toList();
      expect(fractions, orderedEquals([...fractions]..sort()));
      expect(await backups.verifyBackup(path!), isNotEmpty);
      debugPrint(
        'Empty close backup completed in ${clock.elapsedMilliseconds} ms',
      );
    },
  );
}
