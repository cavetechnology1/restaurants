import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../services/isolated_beta_runtime.dart';
import '../services/secret_store.dart';

/// A standalone, local recovery copy is sealed before SQLite runs migrations.
/// Temporary and completed files have distinct names so a partial write is
/// never presented as a recoverable database.
Future<void> snapshotBeforeSchemaUpgrade(
  Database db, {
  required String directory,
  required String databaseName,
  required int targetVersion,
}) async {
  final oldVersion = await db.getVersion();
  if (oldVersion < 1 || oldVersion >= targetVersion) return;

  await IsolatedBetaRuntime.guardOwnedPath(directory);
  final snapshot = await Directory(directory)
      .createTemp('schema-v$oldVersion-to-v$targetVersion-');
  final incomplete = p.join(snapshot.path, 'incomplete.sqlite');
  final sealed = p.join(snapshot.path, databaseName);
  try {
    await IsolatedBetaRuntime.guardSqliteFile(incomplete);
    await db.execute('VACUUM INTO ?', [incomplete]);
    final copy = await databaseFactoryFfi.openDatabase(
      incomplete,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      if (await copy.getVersion() != oldVersion) {
        throw StateError(
          'The pre-upgrade copy has an unexpected schema version.',
        );
      }
      final settings = await copy.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'app_settings'",
      );
      if (settings.isNotEmpty) {
        await copy.execute('PRAGMA secure_delete = ON');
        await copy.delete(
          'app_settings',
          where:
              'key IN (${SecretStore.sessionKeys.map((_) => '?').join(', ')})',
          whereArgs: SecretStore.sessionKeys,
        );
      }
      await validateSQLiteStructure(copy);
    } finally {
      await copy.close();
    }
    final file = await File(incomplete).open(mode: FileMode.append);
    try {
      await file.flush();
    } finally {
      await file.close();
    }
    await IsolatedBetaRuntime.guardSqliteFile(sealed);
    await File(incomplete).rename(sealed);
  } catch (_) {
    // This is the unique directory created for this attempt.
    await snapshot.delete(recursive: true);
    rethrow;
  }
}

Future<void> validateSQLiteStructure(Database database) async {
  final result = await database.rawQuery('PRAGMA quick_check(1)');
  if (result.length != 1 || result.single.values.single != 'ok') {
    throw StateError('The SQLite database failed its structural check.');
  }
}
