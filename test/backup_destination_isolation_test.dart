import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/backup_archive_worker.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, shared;
  late PreferencesService prefs;
  late BackupService service;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('restaurants_publish_');
    final support = await Directory(p.join(root.path, 'support')).create();
    shared = await Directory(p.join(root.path, 'selected')).create();
    PathProviderPlatform.instance = _Paths(support.path);
    await AppDatabase.instance.init();
    prefs = PreferencesService();
    await prefs.setString(BackupService.backupDestinationPathKey, shared.path);
    service = BackupService();
  });
  tearDown(() async {
    if (AppDatabase.instance.isOpen) await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });
  test(
    'shared destination never overwrites or prunes another product',
    () async {
      final auto = await Directory(p.join(shared.path, 'auto')).create();
      final today = DateTime.now().toIso8601String().split('T').first;
      final sentinels = <File>[
        File(p.join(auto.path, 'pos_${today}_close.db')),
        File(p.join(auto.path, 'pos_2010-01-01_close.db')),
        for (var i = 0; i < 12; i++) File(p.join(shared.path, 'other_$i.zip')),
      ];
      for (final f in sentinels) {
        await f.writeAsString('Foreign: ${p.basename(f.path)}');
      }
      await prefs.setInt(BackupService.autoBackupRetentionDaysKey, 1);
      final output = await service.backupOnClose(prefs, throwOnFailure: true);
      expect(output, isNotNull);
      expect(output, isNot(sentinels.first.path));
      await service.createBackup(destinationPath: shared.path);
      for (final f in sentinels) {
        expect(await f.readAsString(), 'Foreign: ${p.basename(f.path)}');
      }
    },
  );
  test(
    'retention deletes only unchanged publications, never pinned, replaced or arbitrary files',
    () async {
      Future<String> publish() =>
          service.createBackup(destinationPath: shared.path);
      final pinned = await publish(),
          replaced = await publish(),
          oldest = await publish();
      final outside = File(p.join(root.path, 'outside.zip'));
      await outside.writeAsString('outside');
      final linked = await publish();
      await File(linked).delete();
      await Link(linked).create(outside.path);
      await AppDatabase.instance.db.insert('local_order_archives', {
        'id': 'owned-test',
        'created_at': 'test',
        'cutoff': 'test',
        'order_count': 0,
        'summary_json': '{}',
        'backup_path': pinned,
        'backup_sha256': await backupFileChecksum(pinned),
        'report_path': 'test',
        'csv_path': 'test',
      });
      final changed = File(replaced);
      final bytes = List<int>.filled(await changed.length(), 33);
      await changed.writeAsBytes(bytes);
      final unchecked = File(
        p.join(
          p.dirname(oldest),
          'restaurants_2000-01-01_unchanged_manual.zip',
        ),
      );
      await unchecked.writeAsString('not a managed publication');
      final latest = <String>[];
      for (var i = 0; i < 10; i++) {
        latest.add(await publish());
      }
      expect(await File(pinned).exists(), true);
      expect(await changed.readAsBytes(), bytes);
      expect(await Link(linked).exists(), true);
      expect(await outside.readAsString(), 'outside');
      expect(await unchecked.readAsString(), 'not a managed publication');
      expect(await File(oldest).exists(), false);
      for (final path in latest) {
        expect(await File(path).exists(), true);
      }
    },
  );
  test(
    'a same-size replacement cannot evict a genuinely owned retained ZIP',
    () async {
      final owned = <String>[];
      for (var i = 0; i < 10; i++) {
        owned.add(await service.createBackup(destinationPath: shared.path));
      }
      final changed = File(owned.removeLast());
      await changed.writeAsBytes(List<int>.filled(await changed.length(), 42));
      final newest = await service.createBackup(destinationPath: shared.path);
      for (final path in [...owned, newest]) {
        expect(await File(path).exists(), true);
      }
      expect((await changed.readAsBytes()).first, 42);
    },
  );
  test(
    'same-day changed snapshots survive and immutable names differ',
    () async {
      final first = (await service.backupOnClose(prefs, throwOnFailure: true))!;
      final file = File(first), length = await File(first).length();
      final bytes = List<int>.filled(length, 35);
      await file.writeAsBytes(bytes);
      final second =
          (await service.backupOnClose(prefs, throwOnFailure: true))!;
      expect(second, isNot(first));
      expect(await file.readAsBytes(), bytes);
      final legacyDir = await Directory(p.join(shared.path, 'auto')).create();
      final old = await File(
        second,
      ).copy(p.join(legacyDir.path, 'pos_2020-01-01_close.db'));
      final oldChecksum = await backupFileChecksum(old.path);
      final zip = await service.createBackup(destinationPath: shared.path);
      final oldZip = await File(
        zip,
      ).copy(p.join(shared.path, 'backup_2020.zip'));
      final choices = await service.listBackups(destinationPath: shared.path);
      expect(
        choices.map((f) => p.canonicalize(f.path)),
        containsAll([
          await old.resolveSymbolicLinks(),
          await oldZip.resolveSymbolicLinks(),
        ]),
      );
      await service.verifyBackup(oldZip.path);
      await service.restoreBackup(old.path);
      expect(await backupFileChecksum(old.path), oldChecksum);
      expect(await file.readAsBytes(), bytes);
    },
  );
  test('redirected managed directory does not publish or prune', () async {
    final elsewhere = await Directory(p.join(root.path, 'elsewhere')).create();
    final sentinel = File(p.join(elsewhere.path, 'foreign.zip'));
    await sentinel.writeAsString('preserve');
    await Link(
      p.join(shared.path, 'cave-restaurants-backups-v1'),
    ).create(elsewhere.path);
    await expectLater(
      service.createBackup(destinationPath: shared.path),
      throwsA(isA<FileSystemException>()),
    );
    expect(await elsewhere.list().length, 1);
    expect(await sentinel.readAsString(), 'preserve');
  });
  test(
    'destination inside restored assets is refused before publication',
    () async {
      final path = p.join(
        p.dirname(await AppDatabase.instance.databasePath),
        'archives',
        'chosen',
      );
      await expectLater(
        service.createBackup(destinationPath: path),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        Directory(p.join(path, 'cave-restaurants-backups-v1')).existsSync(),
        false,
      );
    },
  );
  test(
    'date rollback does not prune a just-published backup or the newer dated one',
    () async {
      await prefs.setInt(BackupService.autoBackupRetentionDaysKey, 1);
      var date = DateTime(2035, 1, 4);
      final clocked = BackupService(now: () => date);
      final latest =
          (await clocked.backupOnClose(prefs, throwOnFailure: true))!;
      date = DateTime(2020, 1, 1);
      final current =
          (await clocked.backupOnClose(prefs, throwOnFailure: true))!;
      expect(await File(current).exists(), true);
      expect(await File(latest).exists(), true);
      expect(
        await prefs.getString(BackupService.lastVerifiedBackupPathKey),
        current,
      );
      await service.verifyBackup(current);
    },
  );
  for (final kind in ['zip', 'prerestore']) {
    for (final fail in [false, true]) {
      test(
        'selected $kind stays byte-identical after undo retention (failure=$fail)',
        () async {
          Future<String> publish() =>
              service.createBackup(destinationPath: shared.path);
          late String source;
          if (kind == 'zip') {
            source = await publish();
            for (var i = 1; i < 10; i++) {
              await publish();
            }
          } else {
            final initial =
                (await service.backupOnClose(prefs, throwOnFailure: true))!;
            await service.restoreBackup(initial);
            final entries = await service.listBackups(
              destinationPath: shared.path,
            );
            source =
                entries
                    .singleWhere((f) => f.path.endsWith('_prerestore.db'))
                    .path;
          }
          final before = await backupFileChecksum(source);
          final alias = Link(
            p.join(root.path, 'chosen.${kind == 'zip' ? 'zip' : 'db'}'),
          );
          await alias.create(source);
          final live = AppDatabase.instance.db;
          await live.update('shop_profile', {'name': 'Live before attempt'});
          var reachedSwap = false;
          final future = service.restoreBackup(
            alias.path,
            onProgress: (event) {
              if (event.stage == 'restoring') {
                reachedSwap = true;
                if (fail) throw StateError('synthetic restore interrupted');
              }
            },
          );
          if (fail) {
            await expectLater(future, throwsStateError);
          } else {
            await future;
          }
          expect(reachedSwap, true);
          expect(await File(source).exists(), true);
          expect(await backupFileChecksum(source), before);
          expect(await backupFileChecksum(alias.path), before);
          if (fail) {
            expect(
              (await AppDatabase.instance.db.query(
                'shop_profile',
              )).single['name'],
              'Live before attempt',
            );
          }
        },
      );
    }
  }
  test(
    'selected ZIP inside a replaced asset folder is not silently removed',
    () async {
      final db = AppDatabase.instance.db;
      final file = await service.createBackup(destinationPath: shared.path);
      final folder = await Directory(
        p.join(p.dirname(await AppDatabase.instance.databasePath), 'archives'),
      ).create(recursive: true);
      final selected = await File(
        file,
      ).copy(p.join(folder.path, 'recover.zip'));
      final before = await backupFileChecksum(selected.path);
      final outputs =
          (await service.listBackups(
            destinationPath: shared.path,
          )).map((f) => f.path).toList();
      await expectLater(
        service.restoreBackup(selected.path),
        throwsA(isA<FormatException>()),
      );
      expect(await backupFileChecksum(selected.path), before);
      expect(
        (await service.listBackups(
          destinationPath: shared.path,
        )).map((f) => f.path).toList(),
        outputs,
      );
      expect(identical(db, AppDatabase.instance.db), true);
    },
  );
  test(
    'active WAL database and its alias cannot be selected as a backup',
    () async {
      final live = AppDatabase.instance.db,
          path = await AppDatabase.instance.databasePath;
      final alias = Link(p.join(root.path, 'live-alias.db'));
      await alias.create(path);
      for (final selected in [path, alias.path]) {
        await expectLater(
          service.restoreBackup(selected),
          throwsA(
            predicate(
              (e) => e.toString().contains('active database is not a backup'),
            ),
          ),
        );
        expect(identical(live, AppDatabase.instance.db), true);
        expect(await shared.list().isEmpty, true);
      }
      final genuine =
          (await service.backupOnClose(prefs, throwOnFailure: true))!;
      final independent = await File(
        genuine,
      ).copy(p.join(root.path, 'cave_restaurants.db'));
      final fingerprint = await backupFileChecksum(independent.path);
      await service.restoreBackup(independent.path);
      expect(await backupFileChecksum(independent.path), fingerprint);
    },
  );
  test('preflight rejection leaves a closed database closed', () async {
    final dbpath = await AppDatabase.instance.databasePath;
    await AppDatabase.instance.close();
    final before = await backupFileChecksum(dbpath);
    final broken = File(p.join(root.path, 'unidentified.db'));
    await broken.writeAsString('not a database');
    await expectLater(service.restoreBackup(broken.path), throwsA(anything));
    expect(AppDatabase.instance.isOpen, false);
    expect(await backupFileChecksum(dbpath), before);
    expect(await shared.list().isEmpty, true);
    expect(
      await File(
        p.join(p.dirname(dbpath), 'restaurants-backup-publications-v1.sqlite'),
      ).exists(),
      false,
    );
    expect(
      await Directory(
        p.dirname(dbpath),
      ).list().where((f) => p.basename(f.path).startsWith('.restore_')).isEmpty,
      true,
    );
  });
  test('blocked managed folder does not hide a valid legacy sibling', () async {
    final separate = await Directory(p.join(root.path, 'separate')).create();
    final published = await service.createBackup(
      destinationPath: separate.path,
    );
    final legacy = await File(
      published,
    ).copy(p.join(shared.path, 'legacy.zip'));
    final hash = await backupFileChecksum(legacy.path);
    final outside =
        await Directory(p.join(root.path, 'outside-folder')).create();
    await File(
      p.join(outside.path, 'foreign.zip'),
    ).writeAsString('not traversed');
    await Link(
      p.join(shared.path, 'cave-restaurants-backups-v1'),
    ).create(outside.path);
    final choices = await service.listBackups(destinationPath: shared.path);
    expect(
      choices.map((f) => p.canonicalize(f.path)),
      contains(await legacy.resolveSymbolicLinks()),
    );
    expect(choices, hasLength(1));
    expect(await backupFileChecksum(legacy.path), hash);
    await service.verifyBackup(legacy.path);
  });

  test(
    'empty publication reservations are preserved but never listed',
    () async {
      final valid = await service.createBackup(destinationPath: shared.path);
      final manual = await service.resolveBackupDirectory(
        destinationPath: shared.path,
      );
      final auto = await service.resolveAutoBackupDirectory(
        destinationPath: shared.path,
      );
      final empty = [
        File(p.join(manual.path, 'interrupted_manual.zip')),
        File(p.join(auto.path, 'interrupted_close.db')),
      ];
      for (final f in empty) {
        await f.create();
      }
      final paths =
          (await service.listBackups(
            destinationPath: shared.path,
          )).map((f) => f.path).toSet();
      expect(paths, contains(valid));
      for (final f in empty) {
        expect(paths, isNot(contains(f.path)));
        expect(await f.exists(), true);
        expect(await f.length(), 0);
      }
    },
  );
}
