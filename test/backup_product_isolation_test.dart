import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/backup_archive_worker.dart';
import 'package:cave_restaurants/core/services/backup_history_service.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late BackupService service;
  final own = {
    'format': 'cave-restaurants-backup-metadata',
    'version': 1,
    'appName': 'Cave Restaurants',
    'appId': 'technology.cave.restaurants',
  };
  final foreign = {...own, 'appId': 'technology.cave.pos'};
  setUp(() async {
    root = await Directory.systemTemp.createTemp('restaurants_identity_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    await AppDatabase.instance.db.update('shop_profile', {'name': 'Local'});
    FlutterSecureStorage.setMockInitialValues({
      'restaurants_cloud_sync_id_token': 'synthetic-unchanged',
    });
    service = BackupService();
  });
  tearDown(() async {
    if (AppDatabase.instance.isOpen) await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });

  Future<File> candidate(String name, Object? identity) async {
    final file = File(p.join(root.path, name));
    await AppDatabase.instance.db.execute('VACUUM INTO ?', [file.path]);
    final copy = await databaseFactoryFfi.openDatabase(file.path);
    try {
      await copy.update('shop_profile', {'name': 'Candidate'});
      if (identity != null) {
        await copy.execute(
          'CREATE TABLE backup_metadata(id INTEGER PRIMARY KEY, metadata_json TEXT)',
        );
        await copy.insert('backup_metadata', {
          'id': 1,
          'metadata_json': jsonEncode(identity),
        });
      }
    } finally {
      await copy.close();
    }
    return file;
  }

  Future<File> zip(File db, {Map? metadata, bool bothNames = false}) async {
    final bytes = await db.readAsBytes();
    final archive =
        Archive()..addFile(ArchiveFile.bytes('cave_restaurants.db', bytes));
    if (bothNames) {
      archive.addFile(
        ArchiveFile.bytes('restaurants_legacy_disabled.db', bytes),
      );
    }
    if (metadata != null) {
      archive.addFile(
        ArchiveFile.string(
          'backup-manifest.json',
          jsonEncode({
            'format': 'cave-restaurants-backup',
            'version': 3,
            'metadata': metadata,
            'files': [
              {
                'path': 'cave_restaurants.db',
                'bytes': bytes.length,
                'sha256': await backupFileChecksum(db.path),
              },
            ],
          }),
        ),
      );
    }
    final file = File('${db.path}.zip');
    await file.writeAsBytes(ZipEncoder().encode(archive));
    return file;
  }

  Future<void> checkDenied(File file, {required bool historyDenied}) async {
    final before = await backupFileChecksum(file.path);
    final live = AppDatabase.instance.db;
    final settings = await live.query('app_settings', orderBy: 'key');
    final reject = throwsA(
      predicate((e) => e.toString().contains('BACKUP_PRODUCT_')),
    );
    await expectLater(service.verifyBackup(file.path), reject);
    await expectLater(service.previewDatabase(file.path), reject);
    if (historyDenied) {
      await expectLater(BackupHistorySession.open(file.path), reject);
    }
    await expectLater(service.restoreBackup(file.path), reject);
    expect(identical(AppDatabase.instance.db, live), isTrue);
    expect(await live.query('app_settings', orderBy: 'key'), settings);
    expect(
      await const FlutterSecureStorage().read(
        key: 'restaurants_cloud_sync_id_token',
      ),
      'synthetic-unchanged',
    );
    expect((await live.query('shop_profile')).single['name'], 'Local');
    expect(File(p.join(root.path, '.restore-state.json')).existsSync(), false);
    expect(Directory(p.join(root.path, 'backups')).existsSync(), false);
    expect(await backupFileChecksum(file.path), before);
  }

  test(
    'foreign product raw DB is refused before local data or credentials change',
    () async {
      await checkDenied(
        await candidate('renamed.db', foreign),
        historyDenied: true,
      );
    },
  );
  test(
    'unmarked source cannot be adopted even when ZIP is labeled Restaurants',
    () async {
      final db = await candidate('unmarked.db', null);
      await checkDenied(db, historyDenied: false);
      final history = await BackupHistorySession.open(db.path);
      try {
        expect(history.metadata, isEmpty);
      } finally {
        await history.close();
      }
      await checkDenied(await zip(db, metadata: own), historyDenied: false);
    },
  );
  test(
    'ZIP identity conflicts in either direction or ambiguous DB entries are rejected',
    () async {
      final marked = await candidate('own.db', own);
      await checkDenied(
        await zip(marked, metadata: foreign),
        historyDenied: true,
      );
      await checkDenied(
        await zip(await candidate('pos.db', foreign), metadata: own),
        historyDenied: true,
      );
      await checkDenied(
        await zip(marked, bothNames: true),
        historyDenied: true,
      );
    },
  );
  test('old Restaurants marker without appId remains restorable', () async {
    final fallback = Map.of(own)..remove('appId');
    final source = await candidate('legacy-restaurants.db', fallback);
    await service.verifyBackup(source.path);
    await service.previewDatabase(source.path);
    await service.restoreBackup(source.path);
    expect(
      (await AppDatabase.instance.db.query('shop_profile')).single['name'],
      'Candidate',
    );
  });
  test(
    'restoring an owned ZIP never removes a neighboring retired database',
    () async {
      final marked = await zip(
        await candidate('source.db', {...own, 'appId': 'cave_restaurants'}),
        metadata: own,
      );
      final names = ['restaurants_legacy_disabled.db', 'cave_pos.db'];
      for (final name in names) {
        await File(
          p.join(root.path, name),
        ).writeAsString('Untouched neighbor $name');
      }
      await service.restoreBackup(marked.path);
      expect(
        (await AppDatabase.instance.db.query('shop_profile')).single['name'],
        'Candidate',
      );
      for (final name in names) {
        expect(
          await File(p.join(root.path, name)).readAsString(),
          'Untouched neighbor $name',
        );
      }
    },
  );
  test('identity must be complete, matching, and supported', () async {
    var seq = 0;
    for (final invalid in <Object>[
      {...own, 'appName': 'Cave POS'},
      {...own, 'format': 'cave-pos-backup-metadata'},
      {...own, 'version': 2},
      {...own, 'appId': null},
      <String, Object>{},
      'invalid',
    ]) {
      final db = await candidate('invalid-${seq++}.db', invalid);
      await checkDenied(db, historyDenied: true);
    }
  });
  test(
    'a conflicting embedded identity is not overwritten during export',
    () async {
      final live = AppDatabase.instance.db;
      await live.execute(
        'CREATE TABLE backup_metadata(id INTEGER PRIMARY KEY, metadata_json TEXT)',
      );
      await live.insert('backup_metadata', {
        'id': 1,
        'metadata_json': jsonEncode(foreign),
      });
      await expectLater(
        service.createBackup(),
        throwsA(predicate((e) => e.toString().contains('BACKUP_PRODUCT_'))),
      );
      expect(
        jsonDecode(
          (await live.query('backup_metadata')).single['metadata_json']
              as String,
        ),
        foreign,
      );
    },
  );
}
