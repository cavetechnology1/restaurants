// Real owned SQLite forward-state rollback; malformed/ambiguous journals are
// preservation refusals, not a claim of crash-during-rollback availability.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/database/restore_recovery.dart';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Fixture {
  _Fixture(this.base, this.root, this.previous);
  final Directory base, root;
  final PathProviderPlatform previous;
  String get db => p.join(root.path, IsolatedBetaRuntime.databaseFileName);
  String get work => p.join(root.path, '.restore_owned');
  String get old => p.join(base.path, 'old.db');
  String get fresh => p.join(base.path, 'new.db');
  File get journal => File(p.join(root.path, '.restore-state.json'));
  Future<void> bootstrap() => IsolatedBetaRuntime.prepare(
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
  static Future<_Fixture> open() async {
    final temp = await Directory.systemTemp.createTemp('owned-beta-recovery-');
    final base = Directory(await temp.resolveSymbolicLinks());
    final root = Directory(
      p.join(
        base.path,
        'Library',
        'Application Support',
        IsolatedBetaRuntime.appId,
      ),
    );
    final previous = PathProviderPlatform.instance;
    if (!IsolatedBetaRuntime.enabled) {
      await root.create(recursive: true);
      PathProviderPlatform.instance = _Paths(root.path);
    }
    final f = _Fixture(base, root, previous);
    await f.bootstrap();
    await AppDatabase.instance.init();
    await AppDatabase.instance.db.update('shop_profile', {
      'name': 'Owned old business',
    }, where: 'id=1');
    await AppDatabase.instance.close();
    await File(f.db).copy(f.old);
    await AppDatabase.instance.init();
    await AppDatabase.instance.db.update('shop_profile', {
      'name': 'Owned new business',
    }, where: 'id=1');
    await AppDatabase.instance.close();
    await File(f.db).copy(f.fresh);
    return f;
  }

  Future<void> forward(String stage) async {
    await Directory(p.join(work, 'previous')).create(recursive: true);
    await Directory(p.join(work, 'candidate')).create();
    if (stage == 'before') {
      await File(old).copy(db);
      await File(
        fresh,
      ).copy(p.join(work, 'candidate', IsolatedBetaRuntime.databaseFileName));
    } else {
      await File(
        old,
      ).copy(p.join(work, 'previous', IsolatedBetaRuntime.databaseFileName));
      if (stage == 'between') {
        await File(db).delete();
        await File(
          fresh,
        ).copy(p.join(work, 'candidate', IsolatedBetaRuntime.databaseFileName));
      }
    }
    await journal.writeAsString(
      jsonEncode({
        'version': 1,
        'work': '.restore_owned',
        'entries': [
          {'name': IsolatedBetaRuntime.databaseFileName, 'existed': true},
        ],
      }),
      flush: true,
    );
  }

  Future<Map<String, Object>> snapshot() async {
    final values = <String, Object>{};
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      final key = p.relative(entity.path, from: root.path);
      if (entity is File) {
        values[key] = base64Encode(await entity.readAsBytes());
      } else if (entity is Link) {
        values[key] = 'LINK:${await entity.target()}';
      } else {
        values[key] = 'DIRECTORY';
      }
    }
    return values;
  }

  Future<void> close() async {
    await AppDatabase.instance.close();
    IsolatedBetaRuntime.resetForTesting();
    PathProviderPlatform.instance = previous;
    await base.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final stage in ['before', 'between', 'after']) {
    test(
      'actual SQLite forward restore state $stage rolls back without losing old business',
      () async {
        final f = await _Fixture.open();
        try {
          await f.forward(stage);
          await File('${f.db}-wal').writeAsString('owned sidecar sentinel');
          await File('${f.db}-shm').writeAsString('owned sidecar sentinel');
          await RestoreRecovery.recover(f.root.path);
          expect(await f.journal.exists(), isFalse);
          expect(await Directory(f.work).exists(), isFalse);
          expect(await File('${f.db}-wal').exists(), isFalse);
          expect(await File('${f.db}-shm').exists(), isFalse);
          await AppDatabase.instance.init();
          expect(
            (await AppDatabase.instance.db.query(
              'shop_profile',
            )).single['name'],
            'Owned old business',
          );
        } finally {
          await f.close();
        }
      },
    );
  }
  for (final malformed in [
    'empty',
    'duplicate',
    'missing_bool',
    'wrong_bool',
    'missing_db',
    'missing_work',
    'missing_previous',
    'missing_candidate',
    'directory_db',
    'ambiguous_previous_missing',
    'ambiguous_live_missing',
    'late_bad_entry',
    'directory_candidate_db',
    'journal_directory',
    'reordered',
    'interleaved',
    'two_middle',
  ]) {
    test(
      'beta preserves every artifact for malformed or ambiguous restore $malformed',
      () async {
        if (!IsolatedBetaRuntime.enabled) {
          expect(
            RestoreRecovery.names,
            contains(IsolatedBetaRuntime.databaseFileName),
          );
          return;
        }
        final f = await _Fixture.open();
        try {
          await f.forward('after');
          final state =
              jsonDecode(await f.journal.readAsString())
                  as Map<String, dynamic>;
          final entries = state['entries'] as List;
          final name = IsolatedBetaRuntime.databaseFileName;
          switch (malformed) {
            case 'empty':
              entries.clear();
            case 'duplicate':
              entries.add(Map.of(entries.single as Map));
            case 'missing_bool':
              (entries.single as Map).remove('existed');
            case 'wrong_bool':
              (entries.single as Map)['existed'] = 'true';
            case 'missing_db':
              state['entries'] = [
                {'name': 'logos', 'existed': true},
              ];
            case 'missing_work':
              await Directory(f.work).delete(recursive: true);
            case 'missing_previous':
              await Directory(
                p.join(f.work, 'previous'),
              ).delete(recursive: true);
            case 'missing_candidate':
              await Directory(p.join(f.work, 'candidate')).delete();
            case 'directory_db':
              await File(f.db).delete();
              await Directory(f.db).create();
            case 'ambiguous_previous_missing':
              await File(p.join(f.work, 'previous', name)).delete();
            case 'ambiguous_live_missing':
              await File(f.db).delete();
            case 'late_bad_entry':
            case 'reordered':
            case 'interleaved':
            case 'two_middle':
              state['entries'] = [
                {'name': name, 'existed': true},
                for (final asset in ['product_images', 'logos', 'archives'])
                  {'name': asset, 'existed': true},
              ];
              for (final asset in ['product_images', 'logos', 'archives']) {
                await Directory(p.join(f.root.path, asset)).create();
                await Directory(p.join(f.work, 'candidate', asset)).create();
              }
              if (malformed == 'late_bad_entry') {
                (state['entries'] as List).last['existed'] = 'bad';
              } else if (malformed == 'reordered') {
                final all = state['entries'] as List;
                final temp = all[1];
                all[1] = all[2];
                all[2] = temp;
              } else if (malformed == 'interleaved') {
                // Individually valid done/not-started/done is not emitted by forward restore.
                await Directory(
                  p.join(f.work, 'candidate', 'logos'),
                ).rename(p.join(f.work, 'previous', 'logos'));
              } else {
                // Two individually valid in-between entries cannot be simultaneous.
                await File(f.fresh).copy(p.join(f.work, 'candidate', name));
                await File(f.db).delete();
                await Directory(
                  p.join(f.root.path, 'product_images'),
                ).rename(p.join(f.work, 'previous', 'product_images'));
              }
            case 'journal_directory':
              break;
            case 'directory_candidate_db':
              await Directory(p.join(f.work, 'candidate', name)).create();
          }
          await f.journal.writeAsString(jsonEncode(state), flush: true);
          if (malformed == 'journal_directory') {
            await f.journal.delete();
            await Directory(f.journal.path).create();
          }
          // An already-owned root with missing private dirs must be refused before
          // bootstrap recreates any child. Compare the entire tree, not DB alone.
          for (final child in [
            'tmp',
            'documents',
            'exports',
            'library',
            'cache',
          ]) {
            final directory = Directory(p.join(f.root.path, child));
            if (await directory.exists()) {
              await directory.delete(recursive: true);
            }
          }
          await File('${f.db}-wal').writeAsString('preserve exact owned WAL');
          await File('${f.db}-shm').writeAsString('preserve exact owned SHM');
          final before = await f.snapshot();
          final refusal = throwsA(
            predicate(
              (e) =>
                  e is FormatException && e.message.startsWith('BETA_') ||
                  e is FileSystemException && e.message.startsWith('BETA_'),
            ),
          );
          await expectLater(RestoreRecovery.recover(f.root.path), refusal);
          expect(await f.snapshot(), before);
          IsolatedBetaRuntime.resetForTesting();
          await expectLater(f.bootstrap(), refusal);
          expect(await f.snapshot(), before);
        } finally {
          await f.close();
        }
      },
    );
  }
}
