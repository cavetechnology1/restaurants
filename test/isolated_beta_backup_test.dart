import 'package:archive/archive.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/app_info_service.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/backup_history_service.dart';
import 'package:cave_restaurants/core/services/backup_archive_worker.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/backup_product_identity.dart';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const canonical = <String, Object?>{
    'format': 'cave-restaurants-backup-metadata',
    'version': 1,
    'appName': 'Cave Restaurants',
    'appId': 'technology.cave.restaurants',
  };
  const beta = <String, Object?>{
    'format': 'cave-restaurants-beta-backup-metadata',
    'version': 1,
    'appName': 'Cave Restaurants Beta',
    'appId': 'technology.cave.restaurants.beta',
  };
  test('compiled channel accepts only its own complete product metadata', () {
    final accepted = IsolatedBetaRuntime.enabled ? beta : canonical;
    final denied = IsolatedBetaRuntime.enabled ? canonical : beta;
    expect(
      () => BackupProductIdentity.requireMatching(accepted),
      returnsNormally,
    );
    expect(
      () => BackupProductIdentity.requireMatching(denied),
      throwsFormatException,
    );
    expect(
      () => BackupProductIdentity.requireMatching({
        'format': 'cave-pos-beta-backup-metadata',
        'version': 1,
        'appName': 'Cave POS Beta',
        'appId': 'technology.cave.pos.beta',
      }),
      throwsFormatException,
    );
    for (final field in ['format', 'version', 'appName', 'appId']) {
      final changed = Map<String, Object?>.of(accepted)..[field] = 'foreign';
      expect(
        () => BackupProductIdentity.requireMatching(changed),
        throwsFormatException,
      );
    }
    if (IsolatedBetaRuntime.enabled) {
      for (final field in ['format', 'version', 'appName', 'appId']) {
        final missing = Map<String, Object?>.of(beta)..remove(field);
        expect(
          () => BackupProductIdentity.requireMatching(missing),
          throwsFormatException,
        );
      }
    } else {
      // Retain existing production metadata compatibility, never beta adoption.
      expect(
        () => BackupProductIdentity.requireMatching(
          Map<String, Object?>.of(canonical)..remove('appId'),
        ),
        returnsNormally,
      );
    }
    expect(
      BackupProductIdentity.archiveFormat,
      IsolatedBetaRuntime.enabled
          ? 'cave-restaurants-beta-backup'
          : 'cave-restaurants-backup',
    );
  });

  test(
    'embedded identity rejects cross-channel and beta unmarked databases',
    () async {
      sqfliteFfiInit();
      final owned = await Directory.systemTemp.createTemp(
        'beta-identity-owned-',
      );
      final db = await databaseFactoryFfi.openDatabase(
        '${owned.path}/owned.db',
      );
      try {
        if (IsolatedBetaRuntime.enabled || 'restaurants' == 'restaurants') {
          await expectLater(
            BackupProductIdentity.readEmbedded(db),
            throwsFormatException,
          );
        } else {
          expect(await BackupProductIdentity.readEmbedded(db), isNull);
        }
        await db.execute(
          'CREATE TABLE backup_metadata(id INTEGER PRIMARY KEY,metadata_json TEXT NOT NULL)',
        );
        await db.insert('backup_metadata', {
          'id': 1,
          'metadata_json': jsonEncode(
            IsolatedBetaRuntime.enabled ? beta : canonical,
          ),
        });
        expect(
          await BackupProductIdentity.readEmbedded(db),
          IsolatedBetaRuntime.enabled ? beta : canonical,
        );
        await db.update('backup_metadata', {
          'metadata_json': jsonEncode(
            IsolatedBetaRuntime.enabled ? canonical : beta,
          ),
        });
        await expectLater(
          BackupProductIdentity.readEmbedded(db),
          throwsFormatException,
        );
      } finally {
        await db.close();
        await owned.delete(recursive: true);
      }
    },
  );
  test(
    'real own-channel backup verifies restores and reopens without identity adoption',
    () async {
      final fixture = await _Fixture.open();
      try {
        final db = AppDatabase.instance.db;
        await db.update('shop_profile', {
          'name': 'Synthetic before backup',
        }, where: 'id=1');
        // Fresh fixture deliberately has no asset files. Empty replacement
        // candidates must be represented structurally, not inferred by recovery.
        for (final name in ['product_images', 'logos', 'archives']) {
          final directory = Directory('${fixture.root.path}/$name');
          if (await directory.exists()) {
            expect(await directory.list().toList(), isEmpty);
          }
        }
        final backup = await BackupService().createBackup();
        expect(
          backup,
          contains(
            IsolatedBetaRuntime.enabled
                ? 'cave-restaurants-beta-backups-v1'
                : 'cave-restaurants-backups-v1',
          ),
        );
        final details = await BackupService().verifyBackup(backup);
        final metadata = (details['manifest'] as Map)['metadata'] as Map;
        expect(metadata['appId'], IsolatedBetaRuntime.appId);
        expect(metadata['appName'], IsolatedBetaRuntime.appName);
        expect(metadata['format'], BackupProductIdentity.metadataFormat);
        expect(
          (details['manifest'] as Map)['format'],
          BackupProductIdentity.archiveFormat,
        );
        await db.update('shop_profile', {
          'name': 'Synthetic after backup',
        }, where: 'id=1');
        await BackupService().restoreBackup(backup);
        if (IsolatedBetaRuntime.enabled) {
          for (final name in ['product_images', 'logos', 'archives']) {
            final directory = Directory('${fixture.root.path}/$name');
            expect(
              await FileSystemEntity.type(directory.path, followLinks: false),
              FileSystemEntityType.directory,
            );
            expect(await directory.list().toList(), isEmpty);
          }
        }
        expect(
          (await AppDatabase.instance.db.query('shop_profile')).single['name'],
          'Synthetic before backup',
        );
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        expect(
          (await AppDatabase.instance.db.query('shop_profile')).single['name'],
          'Synthetic before backup',
        );
        final history = await BackupHistorySession.open(backup);
        try {
          expect(history.metadata['appId'], IsolatedBetaRuntime.appId);
        } finally {
          await history.close();
        }
      } finally {
        await fixture.close();
      }
    },
  );

  test(
    'beta blocks outside linked and unmarked inputs before backup mutation',
    () async {
      final fixture = await _Fixture.open();
      try {
        final service = BackupService();
        final outside = Directory('${fixture.base.path}/outside');
        await outside.create();
        final sentinel = File('${outside.path}/sentinel.db');
        await sentinel.writeAsString('untouched synthetic bytes');
        final before = await sentinel.readAsBytes();
        if (IsolatedBetaRuntime.enabled) {
          await expectLater(
            service.verifyBackup(sentinel.path),
            throwsA(
              isA<FileSystemException>().having(
                (e) => e.message,
                'guard',
                startsWith('BETA_'),
              ),
            ),
          );
          await expectLater(
            service.restoreBackup(sentinel.path),
            throwsA(
              isA<FileSystemException>().having(
                (e) => e.message,
                'guard',
                startsWith('BETA_'),
              ),
            ),
          );
          await expectLater(
            BackupHistorySession.open(sentinel.path),
            throwsA(
              isA<FileSystemException>().having(
                (e) => e.message,
                'guard',
                startsWith('BETA_'),
              ),
            ),
          );
          await expectLater(
            service.createBackup(destinationPath: outside.path),
            throwsA(
              isA<FileSystemException>().having(
                (e) => e.message,
                'guard',
                startsWith('BETA_'),
              ),
            ),
          );
          await expectLater(
            backupFileChecksum(sentinel.path),
            throwsA(
              isA<FileSystemException>().having(
                (e) => e.message,
                'guard',
                startsWith('BETA_'),
              ),
            ),
          );
          final link = Link('${fixture.root.path}/external.db');
          await link.create(sentinel.path);
          await expectLater(
            service.verifyBackup(link.path),
            throwsA(
              isA<FileSystemException>().having(
                (e) => e.message,
                'guard',
                startsWith('BETA_'),
              ),
            ),
          );
          await expectLater(
            runBackupArchiveWorker({
              'action': 'extract',
              'source': sentinel.path,
              'destination': fixture.root.path,
              'betaRoot': outside.path,
            }),
            throwsA(
              isA<FileSystemException>().having(
                (e) => e.message,
                'guard',
                startsWith('BETA_'),
              ),
            ),
          );
          await link.delete();
        } else {
          // Default lane still permits caller-selected destinations.
          expect(
            (await service.resolveBackupDirectory(
              destinationPath: outside.path,
            )).path,
            contains(outside.path),
          );
        }
        expect(await sentinel.readAsBytes(), before);
        final raw = '${fixture.root.path}/unmarked.db';
        await AppDatabase.instance.db.execute('VACUUM INTO ?', [raw]);
        if (IsolatedBetaRuntime.enabled) {
          await expectLater(service.verifyBackup(raw), throwsA(anything));
          await expectLater(BackupHistorySession.open(raw), throwsA(anything));
          await expectLater(
            service.validateDatabaseFile(raw),
            throwsA(anything),
          );
        } else {
          expect(
            BackupProductIdentity.metadataFormat,
            'cave-restaurants-backup-metadata',
          );
        }
        final copy = await databaseFactoryFfi.openDatabase(
          raw,
          options: OpenDatabaseOptions(singleInstance: false),
        );
        try {
          expect(
            await copy.rawQuery(
              "SELECT name FROM sqlite_master WHERE name='backup_metadata'",
            ),
            isEmpty,
          );
        } finally {
          await copy.close();
        }
      } finally {
        await fixture.close();
      }
    },
  );

  test(
    'beta discovery does not adopt flat or canonical legacy backup folders',
    () async {
      final fixture = await _Fixture.open();
      try {
        final base = Directory('${fixture.root.path}/chosen');
        await base.create();
        final flat = File('${base.path}/old.zip');
        await flat.writeAsString('owned synthetic legacy');
        final legacy = Directory('${base.path}/auto');
        await legacy.create();
        await File(
          '${legacy.path}/old.db',
        ).writeAsString('owned synthetic legacy');
        final canonical = Directory(
          '${base.path}/cave-restaurants-backups-v1/manual',
        );
        await canonical.create(recursive: true);
        await File(
          '${canonical.path}/canonical.zip',
        ).writeAsString('owned canonical marker');
        final files = await BackupService().listBackups(
          destinationPath: base.path,
        );
        if (IsolatedBetaRuntime.enabled) {
          expect(files, isEmpty);
        } else {
          expect(files.map((e) => e.path), contains(flat.path));
        }
        expect(await flat.readAsString(), 'owned synthetic legacy');
      } finally {
        await fixture.close();
      }
    },
  );

  test(
    'archive channel mismatch and beta missing manifests are rejected before extraction',
    () async {
      final fixture = await _Fixture.open();
      try {
        final root = fixture.root;
        final destination = Directory('${root.path}/extract');
        await destination.create();
        final foreign =
            Archive()
              ..addFile(
                ArchiveFile.string(
                  'cave_restaurants.db',
                  'synthetic database bytes',
                ),
              )
              ..addFile(
                ArchiveFile.string(
                  'backup-manifest.json',
                  jsonEncode({
                    'format':
                        IsolatedBetaRuntime.enabled
                            ? 'cave-restaurants-backup'
                            : 'cave-restaurants-beta-backup',
                    'version': 3,
                    'metadata': IsolatedBetaRuntime.enabled ? canonical : beta,
                    'files': [],
                  }),
                ),
              );
        final source = File('${root.path}/foreign.zip');
        await source.writeAsBytes(ZipEncoder().encode(foreign));
        await expectLater(
          runBackupArchiveWorker({
            'action': 'extract',
            'source': source.path,
            'destination': destination.path,
          }),
          throwsA(anything),
        );
        expect(await destination.list().toList(), isEmpty);
        if (IsolatedBetaRuntime.enabled) {
          for (final dbName in [
            'cave_restaurants.db',
            'restaurants_legacy_disabled.db',
          ]) {
            final bare =
                Archive()
                  ..addFile(ArchiveFile.string(dbName, 'synthetic bytes'));
            final path = File('${root.path}/bare-$dbName.zip');
            await path.writeAsBytes(ZipEncoder().encode(bare));
            await expectLater(
              runBackupArchiveWorker({
                'action': 'extract',
                'source': path.path,
                'destination': destination.path,
              }),
              throwsA(anything),
            );
            expect(await destination.list().toList(), isEmpty);
          }
        }
      } finally {
        await fixture.close();
      }
    },
  );

  test(
    'beta rejects linked snapshot sidecars before native SQLite validation',
    () async {
      final fixture = await _Fixture.open();
      try {
        final service = BackupService();
        if (!IsolatedBetaRuntime.enabled) {
          expect(
            BackupProductIdentity.metadataFormat,
            'cave-restaurants-backup-metadata',
          );
          return;
        }
        final backup = await service.createBackup();
        final extracted = Directory('${fixture.root.path}/owned-sidecars');
        await extracted.create();
        await runBackupArchiveWorker({
          'action': 'extract',
          'source': backup,
          'destination': extracted.path,
        });
        final database = '${extracted.path}/cave_restaurants.db';
        await service.validateDatabaseFile(
          database,
        ); // Positive own-marker control.
        final outside = File('${fixture.base.path}/outside-sidecar-sentinel');
        await outside.writeAsString('preserve');
        for (final suffix in ['-wal', '-shm', '-journal']) {
          final path = '$database$suffix';
          if (await FileSystemEntity.type(path, followLinks: false) ==
              FileSystemEntityType.file) {
            await File(
              path,
            ).delete(); // Only this fixture's closed-handle artifacts.
          }
          final link = Link(path);
          await link.create(outside.path);
          await expectLater(
            service.validateDatabaseFile(database),
            throwsA(isA<FileSystemException>()),
          );
          expect(await outside.readAsString(), 'preserve');
          expect(
            await FileSystemEntity.type(path, followLinks: false),
            FileSystemEntityType.link,
          );
          await link.delete();
        }
      } finally {
        await fixture.close();
      }
    },
  );

  test(
    'beta refuses a linked temporary restore journal before preparing replacement',
    () async {
      final fixture = await _Fixture.open();
      try {
        if (!IsolatedBetaRuntime.enabled) {
          expect(
            BackupProductIdentity.archiveFormat,
            'cave-restaurants-backup',
          );
          return;
        }
        final service = BackupService();
        final backup = await service.createBackup();
        final db = AppDatabase.instance.db;
        final changes =
            (await db.rawQuery('SELECT total_changes() n')).single['n'];
        final outside = File('${fixture.base.path}/outside-journal-sentinel');
        await outside.writeAsString('preserve');
        final link = Link('${fixture.root.path}/.restore-state.json.tmp');
        await link.create(outside.path);
        await expectLater(
          service.restoreBackup(backup),
          throwsA(isA<FileSystemException>()),
        );
        expect(AppDatabase.instance.isOpen, isTrue);
        expect(
          (await db.rawQuery('SELECT total_changes() n')).single['n'],
          changes,
        );
        expect(await outside.readAsString(), 'preserve');
        expect(
          await FileSystemEntity.type(link.path, followLinks: false),
          FileSystemEntityType.link,
        );
        await link.delete();
      } finally {
        await fixture.close();
      }
    },
  );

  test(
    'preview refuses valid own-channel outside and linked sources without reading them',
    () async {
      final fixture = await _Fixture.open();
      try {
        final service = BackupService();
        final backup = await service.createBackup();
        final extracted = Directory('${fixture.root.path}/preview-source');
        await extracted.create();
        await runBackupArchiveWorker({
          'action': 'extract',
          'source': backup,
          'destination': extracted.path,
        });
        final valid = File('${extracted.path}/cave_restaurants.db');
        await service.validateDatabaseFile(valid.path);
        final outside = await valid.copy(
          '${fixture.base.path}/valid-outside.db',
        );
        final before = await outside.readAsBytes();
        final link = Link('${fixture.root.path}/linked-valid.db');
        await link.create(outside.path);
        if (IsolatedBetaRuntime.enabled) {
          final tmp = Directory('${fixture.root.path}/tmp');
          final beforeTemp =
              (await tmp.list().map((e) => e.path).toList())..sort();
          for (final source in [outside.path, link.path]) {
            await expectLater(
              service.previewDatabase(source),
              throwsA(
                isA<FileSystemException>().having(
                  (e) => e.message,
                  'guard',
                  startsWith('BETA_'),
                ),
              ),
            );
          }
          expect(
            (await tmp.list().map((e) => e.path).toList())..sort(),
            beforeTemp,
          );
        } else {
          final preview = await service.previewDatabase(outside.path);
          expect(preview.tableCounts, contains('shop_profile'));
        }
        expect(await outside.readAsBytes(), before);
        expect(
          await FileSystemEntity.type(link.path, followLinks: false),
          FileSystemEntityType.link,
        );
      } finally {
        await fixture.close();
      }
    },
  );
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _Fixture {
  _Fixture(this.base, this.root, this.previous);
  final Directory base, root;
  final PathProviderPlatform previous;
  static Future<_Fixture> open() async {
    final original = await Directory.systemTemp.createTemp(
      'beta-backup-owned-',
    );
    final base = Directory(await original.resolveSymbolicLinks());
    final root = Directory(
      '${base.path}/Library/Application Support/${IsolatedBetaRuntime.appId}',
    );
    await root.create(recursive: true);
    final previous = PathProviderPlatform.instance;
    final paths = _Paths(root.path);
    PathProviderPlatform.instance = paths;
    PackageInfo.setMockInitialValues(
      appName: IsolatedBetaRuntime.appName,
      packageName: IsolatedBetaRuntime.appId,
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    FlutterSecureStorage.setMockInitialValues({});
    await IsolatedBetaRuntime.prepare(
      identityProbe:
          () async => {
            'appId': IsolatedBetaRuntime.appId,
            'appName': IsolatedBetaRuntime.appName,
            'appVersion': '1.0.0',
            'appBuild': '1',
          },
      supportCandidateProbe: () async => root.path,
      isMacOS: true,
    );
    await AppDatabase.instance.init();
    await AppInfoService.initialize();
    return _Fixture(base, root, previous);
  }

  Future<void> close() async {
    if (AppDatabase.instance.isOpen) await AppDatabase.instance.close();
    IsolatedBetaRuntime.resetForTesting();
    PathProviderPlatform.instance = previous;
    await base.delete(recursive: true);
  }
}
