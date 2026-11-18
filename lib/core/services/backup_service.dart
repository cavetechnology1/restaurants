import 'isolated_beta_runtime.dart';
import 'backup_history_service.dart';
import 'backup_product_identity.dart';
import 'app_info_service.dart';
import 'dart:io';
import 'package:uuid/uuid.dart';
import 'sync_scheduler.dart';
import 'product_service.dart';
import 'dart:convert';
import 'package:cave_restaurants/core/database/restore_recovery.dart';
import 'package:cave_restaurants/core/services/backup_archive_worker.dart';
export 'backup_archive_worker.dart'
    show
        BackupProgress,
        BackupProgressCallback,
        BackupCancellation,
        BackupCancelled;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/secret_store.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class BackupSettings {
  final bool autoBackupEnabled;
  final String autoBackupTime; // HH:mm
  final String? backupDestinationPath;
  final int autoBackupRetentionDays;

  const BackupSettings({
    this.autoBackupEnabled = true,
    this.autoBackupTime = '02:00',
    this.backupDestinationPath,
    this.autoBackupRetentionDays = 7,
  });
}

class BackupDbPreview {
  const BackupDbPreview({
    required this.path,
    required this.tableCounts,
    required this.missingTables,
  });

  final String path;
  final Map<String, int> tableCounts;
  final List<String> missingTables;
}

class BackupService {
  BackupService({DateTime Function()? now}) : _now = now ?? DateTime.now;
  final DateTime Function() _now;
  static const _namespace =
      IsolatedBetaRuntime.enabled
          ? 'cave-restaurants-beta-backups-v1'
          : 'cave-restaurants-backups-v1';
  static bool _busy = false;
  static bool get isBusy => _busy;
  static Map<String, String?> _verifiedCache = const {};
  static Map<String, String?> get cachedLastVerifiedBackup =>
      Map.unmodifiable(_verifiedCache);
  void _cacheVerifiedBackup(String path) {
    _verifiedCache = {
      'path': path,
      'at': DateTime.now().toUtc().toIso8601String(),
    };
  }

  static const lastVerifiedBackupPathKey = 'last_verified_backup_path';
  static const lastVerifiedBackupAtKey = 'last_verified_backup_at';
  Future<T> _exclusive<T>(Future<T> Function() action) async {
    if (_busy) throw StateError('BACKUP_BUSY');
    _busy = true;
    try {
      return await action();
    } finally {
      _busy = false;
    }
  }

  static const lastAutoBackupDateKey = 'last_auto_backup_date';
  static const autoBackupEnabledKey = 'backup_auto_enabled';
  static const autoBackupTimeKey = 'backup_auto_time';
  static const backupDestinationPathKey = 'backup_destination_path';
  static const autoBackupRetentionDaysKey = 'backup_auto_retention_days';

  void _log(String message) {
    debugPrint('[BackupService] $message');
  }

  Future<Directory> _defaultBackupDirectory() async {
    final supportDir = Directory(
      p.dirname(await AppDatabase.instance.databasePath),
    );
    await IsolatedBetaRuntime.guardOwnedPath(supportDir.path);
    final backupDir = Directory(p.join(supportDir.path, 'backups'));
    await IsolatedBetaRuntime.guardOwnedPath(backupDir.path);
    if (!await backupDir.exists()) {
      await backupDir.create(recursive: true);
    }
    return backupDir;
  }

  Future<Directory> _resolvedBackupDirectory(String? destinationPath) async {
    IsolatedBetaRuntime.requireReady();
    if (destinationPath != null && destinationPath.trim().isNotEmpty) {
      await IsolatedBetaRuntime.guardOwnedPath(destinationPath);
    }
    if (destinationPath != null && destinationPath.trim().isNotEmpty) {
      try {
        final dir = Directory(destinationPath);
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        await dir.list().take(1).drain<void>();
        return dir;
      } catch (e) {
        throw FileSystemException(
          'Cannot access the selected backup destination',
          destinationPath,
        );
      }
    }

    return _defaultBackupDirectory();
  }

  Future<Directory> _childDirectory(
    Directory parent,
    String name, {
    bool create = true,
  }) async {
    final dir = Directory(p.join(parent.path, name));
    await IsolatedBetaRuntime.guardOwnedPath(dir.path);
    var type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.notFound && create) {
      await dir.create();
      type = await FileSystemEntity.type(dir.path, followLinks: false);
    }
    if (type != FileSystemEntityType.directory &&
        !(type == FileSystemEntityType.notFound && !create)) {
      throw FileSystemException('Unsafe backup directory', dir.path);
    }
    return dir;
  }

  Future<Directory> _managed(
    Directory base,
    String kind, {
    bool create = true,
  }) async {
    await IsolatedBetaRuntime.guardOwnedPath(base.path);
    final root = Directory(await base.resolveSymbolicLinks());
    final liveRoot =
        await Directory(
          p.dirname(await AppDatabase.instance.databasePath),
        ).resolveSymbolicLinks();
    for (final folder in ['product_images', 'logos', 'archives']) {
      final restored = p.join(liveRoot, folder);
      if (p.equals(restored, root.path) || p.isWithin(restored, root.path)) {
        throw FileSystemException(
          'Choose a backup destination outside the restorable data folders',
          root.path,
        );
      }
    }
    final space = await _childDirectory(root, _namespace, create: create);
    return _childDirectory(space, kind, create: create);
  }

  Future<Directory> resolveBackupDirectory({String? destinationPath}) async =>
      _managed(await _resolvedBackupDirectory(destinationPath), 'manual');

  Future<Directory> resolveAutoBackupDirectory({
    String? destinationPath,
    bool ensureExists = true,
  }) async => _managed(
    await _resolvedBackupDirectory(destinationPath),
    'auto',
    create: ensureExists,
  );

  ({int hour, int minute}) _parseAutoTime(String raw) {
    final parts = raw.split(':');
    if (parts.length != 2) return (hour: 2, minute: 0);
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return (hour: 2, minute: 0);
    }
    return (hour: h, minute: m);
  }

  String _dateKey(DateTime dt) {
    return '${dt.year.toString().padLeft(4, '0')}-'
        '${dt.month.toString().padLeft(2, '0')}-'
        '${dt.day.toString().padLeft(2, '0')}';
  }

  DateTime? _dateFromKey(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final parts = value.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  Future<BackupSettings> loadSettings(PreferencesService preferences) async {
    final enabled = await preferences.getBool(autoBackupEnabledKey) ?? true;
    final time = await preferences.getString(autoBackupTimeKey) ?? '02:00';
    final destination = await preferences.getString(backupDestinationPathKey);
    final retention = await preferences.getInt(autoBackupRetentionDaysKey) ?? 7;
    return BackupSettings(
      autoBackupEnabled: enabled,
      autoBackupTime: time,
      backupDestinationPath:
          destination == null || destination.trim().isEmpty
              ? null
              : destination,
      autoBackupRetentionDays: retention.clamp(1, 60),
    );
  }

  Future<void> saveSettings(
    PreferencesService preferences,
    BackupSettings settings,
  ) async {
    await preferences.setBool(autoBackupEnabledKey, settings.autoBackupEnabled);
    await preferences.setString(autoBackupTimeKey, settings.autoBackupTime);
    await preferences.setInt(
      autoBackupRetentionDaysKey,
      settings.autoBackupRetentionDays.clamp(1, 60),
    );
    await preferences.setString(
      backupDestinationPathKey,
      settings.backupDestinationPath?.trim() ?? '',
    );
  }

  /// Creates a compressed backup of the database, product images and shop assets.
  /// Returns the path of the created .zip file.
  Future<String> createBackup({
    String? destinationPath,
    BackupProgressCallback? onProgress,
    BackupCancellation? cancellation,
  }) => _exclusive(
    () => _createBackup(
      destinationPath: destinationPath,
      onProgress: onProgress,
      cancellation: cancellation,
    ),
  );

  Future<String> _createBackup({
    String? destinationPath,
    String? protectedRestoreSource,
    BackupProgressCallback? onProgress,
    BackupCancellation? cancellation,
  }) async {
    cancellation?.check();
    onProgress?.call(const BackupProgress('preparing'));
    final supportDir = Directory(
      p.dirname(await AppDatabase.instance.databasePath),
    );
    final backupDir = await resolveBackupDirectory(
      destinationPath: destinationPath,
    );
    final now = _now();
    final day = _dateKey(now);
    final name = 'restaurants_${day}_${const Uuid().v4()}_manual.zip';
    final work = await backupDir.createTemp('.publishing-');
    final temporaryZip = File(p.join(work.path, 'verified.zip'));
    final snapshotDir = await IsolatedBetaRuntime.createTemporaryDirectory(
      'cave_restaurants_snapshot_',
    );
    try {
      final snapshot = p.join(snapshotDir.path, 'cave_restaurants.db');
      await _snapshotDatabase(snapshot);
      await _validateDatabaseFile(snapshot, ownSnapshot: true);
      cancellation?.check();
      final schema =
          (await AppDatabase.instance.db.rawQuery(
                'PRAGMA user_version',
              )).first.values.first
              as int;
      final history = await BackupHistorySession.open(snapshot);
      final exports = Directory(p.join(snapshotDir.path, 'portable_exports'));
      Map<String, dynamic> metadata;
      try {
        metadata = history.metadata;
        await history.exportCsv(exports);
        await File(
          p.join(exports.path, 'summary.pdf'),
        ).writeAsBytes(await history.summaryPdf());
        await File(
          p.join(exports.path, 'metadata.json'),
        ).writeAsString(jsonEncode(metadata));
        await File(p.join(exports.path, 'README.txt')).writeAsString(
          'Cave Restaurants backup: SQLite database, UTF-8 CSV records and PDF summary. Images are in product_images and logos. App, schema and format versions are in metadata.json. Keep verified copies on separate storage and migrate copies when formats or software change. CSV files exclude credentials and cloud tokens.',
        );
      } finally {
        await history.close();
      }
      cancellation?.check();
      await runBackupArchiveWorker(
        {
          'action': 'pack',
          'root': supportDir.path,
          'snapshot': snapshot,
          'output': temporaryZip.path,
          'schemaVersion': schema,
          'metadata': metadata,
          'exportsRoot': exports.path,
        },
        onProgress: onProgress,
        cancellation: cancellation,
      );
      cancellation?.check();
      final zipPath = await _publish(
        temporaryZip,
        backupDir,
        name,
        day: day,
        slot: 'manual',
      );
      _cacheVerifiedBackup(zipPath);
      final prefs = PreferencesService();
      await prefs.setString(lastVerifiedBackupPathKey, zipPath);
      await prefs.setString(
        lastVerifiedBackupAtKey,
        DateTime.now().toUtc().toIso8601String(),
      );
      await _retain(
        backupDir,
        manual: true,
        keepPath: zipPath,
        protectedRestoreSource: protectedRestoreSource,
        publishedDay: day,
      );
      onProgress?.call(const BackupProgress('done'));
      return zipPath;
    } finally {
      await work.delete(recursive: true);
      await snapshotDir.delete(recursive: true);
    }
  }

  Future<void> validateDatabaseFile(String path) => _validateDatabaseFile(path);

  // Only copies made internally by _snapshotDatabase may acquire metadata.
  Future<void> _validateDatabaseFile(
    String path, {
    bool ownSnapshot = false,
  }) async {
    await IsolatedBetaRuntime.guardOwnedPath(path);
    final headerFile = await File(path).open();
    try {
      if (String.fromCharCodes(await headerFile.read(16)) !=
          'SQLite format 3\u0000') {
        throw FileSystemException('BACKUP_INVALID_DATABASE', path);
      }
    } finally {
      await headerFile.close();
    }
    await IsolatedBetaRuntime.guardSqliteFile(path);
    final database = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      await BackupProductIdentity.readEmbedded(
        database,
        allowMissing: ownSnapshot,
      );
      if (ownSnapshot) {
        final schema =
            (await database.rawQuery('PRAGMA user_version')).first.values.first;
        final shopRows = await database.query('shop_profile', limit: 1);
        final identity = await database.query(
          'app_settings',
          where: 'key IN (?, ?)',
          whereArgs: ['cloud_sync_shop_id', 'tc_install_id'],
        );
        final values = {
          for (final row in identity) row['key'] as String: row['value'],
        };
        final shop =
            shopRows.isEmpty ? const <String, Object?>{} : shopRows.first;
        final metadata = {
          ...AppInfoService.backupIdentity,
          if (!IsolatedBetaRuntime.enabled) ...{
            'appId': BackupProductIdentity.appId,
            'appName': BackupProductIdentity.appName,
          },
          'format': BackupProductIdentity.metadataFormat,
          'version': 1,
          'schemaVersion': schema,
          'createdAt': DateTime.now().toUtc().toIso8601String(),
          'installationId': values['tc_install_id'],
          'shop': {
            'id': values['cloud_sync_shop_id'],
            'name': shop['name'],
            'nameAr': shop['name_ar'],
          },
        };
        await database.execute(
          'CREATE TABLE IF NOT EXISTS backup_metadata (id INTEGER PRIMARY KEY CHECK (id = 1), metadata_json TEXT NOT NULL)',
        );
        await database.insert('backup_metadata', {
          'id': 1,
          'metadata_json': jsonEncode(metadata),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final integrity = await database.rawQuery('PRAGMA integrity_check');
      if (integrity.length != 1 || integrity.first.values.first != 'ok') {
        throw const FormatException('BACKUP_INVALID_DATABASE');
      }
      if ((await database.rawQuery('PRAGMA foreign_key_check')).isNotEmpty) {
        throw const FormatException('BACKUP_INVALID_RELATIONS');
      }
      final tables =
          (await database.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table'",
          )).map((row) => row['name']).toSet();
      if (!tables.containsAll([
        'users',
        'shop_profile',
        'products',
        'customers',
        'orders',
        'order_items',
      ])) {
        throw const FormatException('BACKUP_WRONG_SCHEMA');
      }
      final version =
          (await database.rawQuery('PRAGMA user_version')).first.values.first
              as int;
      const current = AppDatabase.schemaVersion;
      if (version > current) {
        throw const FormatException('BACKUP_NEWER_VERSION');
      }
    } finally {
      await database.close();
    }
  }

  Future<Map<String, dynamic>> verifyBackup(
    String path, {
    BackupProgressCallback? onProgress,
  }) async {
    await IsolatedBetaRuntime.guardOwnedPath(path);
    final staging = await IsolatedBetaRuntime.createTemporaryDirectory(
      'cave_backup_inspect_',
    );
    try {
      final details =
          path.toLowerCase().endsWith('.zip')
              ? await runBackupArchiveWorker({
                'action': 'extract',
                'source': path,
                'destination': staging.path,
              }, onProgress: onProgress)
              : <String, dynamic>{
                'files': ['cave_restaurants.db'],
              };
      if (!path.toLowerCase().endsWith('.zip')) {
        await File(path).copy(p.join(staging.path, 'cave_restaurants.db'));
      }
      await validateDatabaseFile(p.join(staging.path, 'cave_restaurants.db'));
      return {...details, 'sha256': await backupFileChecksum(path)};
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<void> _snapshotDatabase(String destination) async {
    await IsolatedBetaRuntime.guardOwnedPath(destination);
    if (AppDatabase.instance.isOpen) {
      final db = AppDatabase.instance.db;
      // Parameters keep chosen disk paths out of SQL text. VACUUM INTO creates
      // a consistent, compact standalone database on the SQLite worker.
      await db.execute('VACUUM INTO ?', [destination]);
    } else {
      final source = await AppDatabase.instance.databasePath;
      await IsolatedBetaRuntime.guardSqliteFile(source);
      await File(source).copy(destination);
    }
    await _removeSessionSecrets(destination);
  }

  /// Backups are shared and stored off the computer, so they never carry the
  /// cloud sign-in. Older versions kept the tokens in the settings table.
  Future<void> _removeSessionSecrets(String databasePath) async {
    await IsolatedBetaRuntime.guardSqliteFile(databasePath);
    final database = await databaseFactoryFfi.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      final tables = await database.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='app_settings'",
      );
      if (tables.isEmpty) return;
      await database.delete(
        'app_settings',
        where: 'key IN (${SecretStore.sessionKeys.map((_) => '?').join(', ')})',
        whereArgs: SecretStore.sessionKeys,
      );
    } finally {
      await database.close();
    }
  }

  Future<void> ensureDailyAutoBackup(PreferencesService preferences) async {
    await ensureScheduledAutoBackup(preferences);
  }

  Future<void> ensureScheduledAutoBackup(PreferencesService preferences) async {
    if (_busy) return;
    await _exclusive(() => _ensureScheduledAutoBackup(preferences));
  }

  Future<void> _ensureScheduledAutoBackup(
    PreferencesService preferences,
  ) async {
    try {
      final settings = await loadSettings(preferences);
      if (!settings.autoBackupEnabled) return;

      final now = _now();
      final today = _dateKey(now);
      final todayDate = DateTime(now.year, now.month, now.day);
      final schedule = _parseAutoTime(settings.autoBackupTime);
      final scheduledToday = DateTime(
        now.year,
        now.month,
        now.day,
        schedule.hour,
        schedule.minute,
      );

      final lastDate = await preferences.getString(lastAutoBackupDateKey);
      if (lastDate == today) return;

      final lastRunDate = _dateFromKey(lastDate);
      var shouldRun = !now.isBefore(scheduledToday);
      if (!shouldRun && lastRunDate != null) {
        final daysSinceLast = todayDate.difference(lastRunDate).inDays;
        if (daysSinceLast > 1) {
          shouldRun = true;
        }
      }
      if (!shouldRun) return;

      final stamp =
          '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      await _writeAutoSnapshot(settings, today, stamp);
      await preferences.setString(lastAutoBackupDateKey, today);
    } catch (e, st) {
      _log('Auto backup skipped due to error: $e');
      _log(st.toString());
    }
  }

  /// Database-only snapshot taken every time the app window is closed, so
  /// a till that's opened and closed daily always has a same-day backup -
  /// the launch-time scheduled check alone never fires again for a till
  /// left running for days. A fresh file is published on every close. Only an unchanged previous
  /// publication for that day is then retired, so closing ten times can't
  /// push older days out of retention. Honors the same auto-backup on/off
  /// switch and destination as the scheduled backup. Returns the file
  /// written, or null when disabled. The close guard requests errors explicitly
  /// and offers recovery choices before exiting.
  Future<String?> backupOnClose(
    PreferencesService preferences, {
    String? destinationPath,
    BackupProgressCallback? onProgress,
    BackupCancellation? cancellation,
    bool throwOnFailure = false,
  }) async {
    try {
      return await _exclusive(
        () => _backupOnClose(
          preferences,
          destinationPath: destinationPath,
          onProgress: onProgress,
          cancellation: cancellation,
          throwOnFailure: true,
        ),
      );
    } catch (_) {
      if (throwOnFailure) rethrow;
      return null;
    }
  }

  Future<String?> _backupOnClose(
    PreferencesService preferences, {
    String? destinationPath,
    BackupProgressCallback? onProgress,
    BackupCancellation? cancellation,
    bool throwOnFailure = false,
  }) async {
    try {
      onProgress?.call(const BackupProgress('preparing', totalSteps: 4));
      final settings = await loadSettings(preferences);
      if (!settings.autoBackupEnabled) return null;

      final today = _dateKey(_now());
      cancellation?.check();

      final effective =
          destinationPath == null
              ? settings
              : BackupSettings(
                autoBackupEnabled: settings.autoBackupEnabled,
                autoBackupTime: settings.autoBackupTime,
                backupDestinationPath: destinationPath,
                autoBackupRetentionDays: settings.autoBackupRetentionDays,
              );
      final path = await _writeAutoSnapshot(
        effective,
        today,
        'close',
        onProgress: onProgress,
        cancellation: cancellation,
      );
      cancellation?.check();
      // The temporary snapshot was already verified before publication.
      onProgress?.call(
        const BackupProgress('finishing', completedSteps: 3, totalSteps: 4),
      );
      await preferences.setString(lastVerifiedBackupPathKey, path);
      await preferences.setString(
        lastVerifiedBackupAtKey,
        DateTime.now().toUtc().toIso8601String(),
      );
      await preferences.setString(lastAutoBackupDateKey, today);
      onProgress?.call(
        const BackupProgress('done', completedSteps: 4, totalSteps: 4),
      );
      return path;
    } catch (e, st) {
      if (throwOnFailure) rethrow;
      _log('Close-time backup skipped due to error: $e');
      _log(st.toString());
      return null;
    }
  }

  /// Takes a consistent SQLite snapshot into the auto-backup folder under
  /// its own immutable name, including committed WAL records, then prunes.
  /// Stages and verifies before reserving a new immutable name and renaming.
  /// A crash can leave an empty unregistered reservation, hidden from discovery;
  /// it never replaces the previous good backup or grants retention ownership.
  Future<String> _writeAutoSnapshot(
    BackupSettings settings,
    String day,
    String slot, {
    String? protectedRestoreSource,
    BackupProgressCallback? onProgress,
    BackupCancellation? cancellation,
  }) async {
    final autoDir = await resolveAutoBackupDirectory(
      destinationPath: settings.backupDestinationPath,
    );
    final name = 'restaurants_${day}_${const Uuid().v4()}_$slot.db';
    final work = await autoDir.createTemp('.publishing-');
    final tempPath = p.join(work.path, 'verified.db');
    late String backupPath;
    try {
      cancellation?.check();
      onProgress?.call(
        const BackupProgress('saving', completedSteps: 1, totalSteps: 4),
      );
      await _snapshotDatabase(tempPath);
      cancellation?.check();
      onProgress?.call(
        const BackupProgress('verifying', completedSteps: 2, totalSteps: 4),
      );
      await _validateDatabaseFile(tempPath, ownSnapshot: true);
      cancellation?.check();
      onProgress?.call(
        const BackupProgress('finishing', completedSteps: 3, totalSteps: 4),
      );
      backupPath = await _publish(
        File(tempPath),
        autoDir,
        name,
        day: day,
        slot: slot,
      );
      _cacheVerifiedBackup(backupPath);
    } finally {
      await work.delete(recursive: true);
    }

    await _retain(
      autoDir,
      manual: false,
      keepPath: backupPath,
      protectedRestoreSource: protectedRestoreSource,
      publishedDay: day,
      keepDays: settings.autoBackupRetentionDays,
    );
    return backupPath;
  }

  Future<BackupDbPreview> previewDatabase(String dbPath) async {
    final normalized = dbPath.trim();
    if (normalized.isEmpty) {
      throw FileSystemException('Database path is empty', dbPath);
    }

    await IsolatedBetaRuntime.guardOwnedPath(normalized);
    final work = await IsolatedBetaRuntime.createTemporaryDirectory(
      'cave_preview_',
    );
    Database? db;
    try {
      final local = p.join(work.path, 'cave_restaurants.db');
      if (normalized.toLowerCase().endsWith('.zip')) {
        await runBackupArchiveWorker({
          'action': 'extract',
          'source': normalized,
          'destination': work.path,
        });
      } else {
        await File(normalized).copy(local);
      }
      sqfliteFfiInit();
      await validateDatabaseFile(local);
      // Open the disposable copy writable for SQLite WAL bookkeeping.
      await IsolatedBetaRuntime.guardSqliteFile(local);
      db = await databaseFactoryFfi.openDatabase(
        local,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await db.execute('PRAGMA query_only = ON');
      final tablesRaw = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table'",
      );
      final existingTables =
          tablesRaw.map((row) => row['name'] as String).toSet();

      // 'sales'/'sale_items' were this schema's table names before it was
      // renamed to 'orders'/'order_items' - this list was never updated,
      // so every single backup preview reported them as "missing tables"
      // regardless of how healthy the actual backup was.
      const expectedTables = [
        'users',
        'shop_profile',
        'currencies',
        'categories',
        'brands',
        'products',
        'customers',
        'orders',
        'order_items',
        'order_tenders',
        'due_payments',
        'audit_log',
        'shift_sessions',
        'app_settings',
      ];

      final counts = <String, int>{};
      final missing = <String>[];

      for (final table in expectedTables) {
        if (!existingTables.contains(table)) {
          missing.add(table);
          continue;
        }
        final res = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
        final count = (res.first['c'] as int?) ?? 0;
        counts[table] = count;
      }

      return BackupDbPreview(
        path: normalized,
        tableCounts: counts,
        missingTables: missing,
      );
    } finally {
      await db?.close();
      await work.delete(recursive: true);
    }
  }

  /// Restores from a manual `.zip` backup or an auto/close-time `.db`
  /// snapshot. The file is validated before anything is touched, and the
  /// current database is saved first as a dated Restaurants prerestore
  /// auto backup, so restoring the wrong file can itself be undone from
  /// the same list.
  Future<void> restoreBackup(
    String backupPath, {
    BackupProgressCallback? onProgress,
  }) => _exclusive(
    () => SyncScheduler.withPaused(
      () => _restoreBackup(backupPath, onProgress: onProgress),
    ),
  );

  Future<void> _restoreBackup(
    String backupPath, {
    BackupProgressCallback? onProgress,
  }) async {
    await IsolatedBetaRuntime.guardOwnedPath(backupPath);
    final source = File(backupPath);
    final protectedRestoreSource = await source.resolveSymbolicLinks();
    final selectedEntry = p.join(
      await source.parent.resolveSymbolicLinks(),
      p.basename(source.path),
    );
    // Keep stored asset/report paths in the platform's original spelling.
    final root = p.dirname(await AppDatabase.instance.databasePath);
    await IsolatedBetaRuntime.guardOwnedPath(root);
    await IsolatedBetaRuntime.guardDataFiles();
    await IsolatedBetaRuntime.guardOwnedPath(
      p.join(root, '.restore-state.json'),
    );
    await IsolatedBetaRuntime.guardOwnedPath(
      p.join(root, '.restore-state.json.tmp'),
    );
    final canonicalRoot = await Directory(root).resolveSymbolicLinks();
    final active = File(p.join(canonicalRoot, 'cave_restaurants.db'));
    // An open WAL database file is not a standalone snapshot. Refuse it
    // (including aliases) before copying, opening or publishing undo files.
    if (p.equals(active.path, selectedEntry) ||
        (await active.exists() &&
            await FileSystemEntity.identical(
              await active.resolveSymbolicLinks(),
              protectedRestoreSource,
            ))) {
      throw const FormatException(
        'The active database is not a backup. Choose an exported backup file.',
      );
    }
    final work = await Directory(root).createTemp('.restore_');
    final candidate = Directory(p.join(work.path, 'candidate')),
        previous = Directory(p.join(work.path, 'previous'));
    await candidate.create();
    await previous.create();
    final marker = File(p.join(root, '.restore-state.json'));
    var journalWritten = false;
    var closedHere = false;
    try {
      onProgress?.call(const BackupProgress('verifying'));
      final zip = backupPath.toLowerCase().endsWith('.zip');
      Map<String, dynamic> details = {};
      if (zip) {
        details = await runBackupArchiveWorker({
          'action': 'extract',
          'source': backupPath,
          'destination': candidate.path,
        }, onProgress: onProgress);
      } else {
        await File(
          backupPath,
        ).copy(p.join(candidate.path, 'cave_restaurants.db'));
      }
      await validateDatabaseFile(p.join(candidate.path, 'cave_restaurants.db'));
      final manifest = details['manifest'] as Map?;
      final replacing = <String>[
        'cave_restaurants.db',
        if (zip)
          ...const ['product_images', 'logos', 'archives'].where(
            (name) =>
                manifest != null ||
                Directory(p.join(candidate.path, name)).existsSync(),
          ),
      ];
      if (IsolatedBetaRuntime.enabled) {
        // A manifest declares replacement of all asset directories, including
        // empty ones. Represent those empty candidates before journaling so
        // recovery never has to infer whether a missing candidate was moved.
        for (final name in replacing.skip(1)) {
          final path = p.join(candidate.path, name);
          await IsolatedBetaRuntime.guardOwnedPath(path);
          final type = await FileSystemEntity.type(path, followLinks: false);
          if (type == FileSystemEntityType.notFound) {
            await Directory(path).create();
          } else if (type != FileSystemEntityType.directory) {
            throw FileSystemException(
              'BETA_INVALID_RESTORE_ASSET_DIRECTORY',
              path,
            );
          }
          await IsolatedBetaRuntime.guardOwnedPath(path);
        }
      }
      // Even a valid backup cannot safely be restored from a location that
      // this very restore will replace. Preserve both a selected link and its
      // real target; never relocate or delete the owner's chosen source.
      for (final name in replacing) {
        final live = p.join(canonicalRoot, name);
        if ([
          protectedRestoreSource,
          selectedEntry,
        ].any((path) => p.equals(live, path) || p.isWithin(live, path))) {
          throw const FormatException(
            'Copy this backup outside the live data folders before restoring it.',
          );
        }
      }
      final prefs = PreferencesService();
      final settings = await loadSettings(prefs);
      // Keep a complete verified undo backup as well as the traditional DB snapshot.
      await _createBackup(
        destinationPath: settings.backupDestinationPath,
        onProgress: onProgress,
        protectedRestoreSource: protectedRestoreSource,
      );
      await _writeAutoSnapshot(
        settings,
        _dateKey(_now()),
        'prerestore',
        protectedRestoreSource: protectedRestoreSource,
      );
      final entries = <Map<String, dynamic>>[];
      for (final name in replacing) {
        final type = await FileSystemEntity.type(
          p.join(root, name),
          followLinks: false,
        );
        if (type == FileSystemEntityType.link) {
          throw const FormatException('Cannot replace linked data folders');
        }
        entries.add({
          'name': name,
          'existed': type != FileSystemEntityType.notFound,
        });
      }
      ProductService.invalidateGlobalCache();
      if (AppDatabase.instance.isOpen) {
        await AppDatabase.instance.close();
        closedHere = true;
      }
      for (final suffix in ['-wal', '-shm']) {
        await RestoreRecovery.remove(
          p.join(root, 'cave_restaurants.db$suffix'),
        );
      }
      final temporaryMarker = File('${marker.path}.tmp');
      await IsolatedBetaRuntime.guardOwnedPath(marker.path);
      await IsolatedBetaRuntime.guardOwnedPath(temporaryMarker.path);
      await temporaryMarker.writeAsString(
        jsonEncode({
          'version': 1,
          'work': p.basename(work.path),
          'entries': entries,
        }),
        flush: true,
      );
      await temporaryMarker.rename(marker.path);
      journalWritten = true;
      onProgress?.call(const BackupProgress('restoring'));
      for (final entry in entries) {
        final name = entry['name'] as String,
            live = p.join(root, name),
            incoming = p.join(candidate.path, name);
        if (entry['existed'] == true) {
          await RestoreRecovery.move(live, p.join(previous.path, name));
        }
        if (await FileSystemEntity.type(incoming, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await RestoreRecovery.move(incoming, live);
        }
      }
      await AppDatabase.instance.init(skipRestoreRecovery: true);
      if (zip) await _rebaseRestoredImagePaths(root);
      await marker.delete();
      journalWritten = false;
      // The restored data may belong to another account, so cloud sync asks
      // for a fresh sign-in rather than reusing this computer's session.
      try {
        await SecretStore().clearSession();
      } catch (_) {}
      onProgress?.call(const BackupProgress('done'));
    } catch (_) {
      if (journalWritten) {
        if (AppDatabase.instance.isOpen) await AppDatabase.instance.close();
        await RestoreRecovery.recover(root);
        await AppDatabase.instance.init();
      } else if (closedHere && !AppDatabase.instance.isOpen) {
        await AppDatabase.instance.init();
      }
      rethrow;
    } finally {
      ProductService.invalidateGlobalCache();
      // Keep the rollback data if recovery itself failed. Startup retries it.
      if (!journalWritten && !await marker.exists() && await work.exists()) {
        await work.delete(recursive: true);
      }
    }
  }

  /// A backup can be restored under another account or on another computer.
  /// Rebase only packaged local assets that actually exist in the destination.
  Future<void> _rebaseRestoredImagePaths(String directory) async {
    Future<String?> rebase(String? original) async {
      if (original == null ||
          RegExp(
            r'^(https?:|data:)',
            caseSensitive: false,
          ).hasMatch(original)) {
        return null;
      }
      final match = RegExp(
        r'(?:^|/)(product_images|logos|archives)/(.+)$',
      ).firstMatch(original.replaceAll('\\', '/'));
      if (match == null) return null;
      final folder = p.join(directory, match.group(1)!);
      final path = p.normalize(p.join(folder, match.group(2)!));
      if (!p.isWithin(folder, path)) return null;
      await IsolatedBetaRuntime.guardOwnedPath(path);
      if (!await File(path).exists()) return null;
      return path == original ? null : path;
    }

    final db = AppDatabase.instance.db;
    for (final config in [
      ('products', 'image_path'),
      ('shop_profile', 'logo_path'),
      ('local_order_archives', 'report_path'),
      ('local_order_archives', 'csv_path'),
    ]) {
      final rows = await db.query(
        config.$1,
        columns: ['id', config.$2],
        where: '${config.$2} IS NOT NULL',
      );
      for (final row in rows) {
        final path = await rebase(row[config.$2] as String?);
        if (path != null) {
          await db.update(
            config.$1,
            {config.$2: path},
            where: 'id = ?',
            whereArgs: [row['id']],
          );
        }
      }
    }
    final prefs = PreferencesService();
    final whish = await WhishSettings.load(prefs);
    final qr = await rebase(whish.qrLocalPath);
    if (qr != null) await whish.copyWith(qrLocalPath: qr).save(prefs);
  }

  /// Manual `.zip` backups and auto/close-time `.db` snapshots, newest
  /// first. Auto snapshots used to be left out entirely, so the daily
  /// safety net was never restorable from the app.
  Future<List<FileSystemEntity>> listBackups({String? destinationPath}) async {
    try {
      final selected = await _resolvedBackupDirectory(destinationPath);
      final base = Directory(await selected.resolveSymbolicLinks());
      final files = <File>[];
      Future<void> candidates(Directory dir, String suffix) async {
        try {
          if (await FileSystemEntity.type(dir.path, followLinks: false) !=
              FileSystemEntityType.directory) {
            return;
          }
          files.addAll(
            await dir
                .list(followLinks: false)
                .where((e) => e is File && e.path.endsWith(suffix))
                .cast<File>()
                .toList(),
          );
        } catch (e) {
          _log('Skipping unreadable backup folder: $e');
        }
      }

      // One unsafe managed subtree must not hide valid legacy siblings.
      // Discovery does not confer publication ownership or deletion rights.
      if (!IsolatedBetaRuntime.enabled) {
        await candidates(base, '.zip');
        await candidates(Directory(p.join(base.path, 'auto')), '.db');
      }
      for (final entry in const {'manual': '.zip', 'auto': '.db'}.entries) {
        try {
          await candidates(
            await _managed(base, entry.key, create: false),
            entry.value,
          );
        } catch (e) {
          _log('Skipping unavailable managed backup folder: $e');
        }
      }
      final visible = <File>[];
      final modified = <String, DateTime>{};
      for (final file in files) {
        try {
          if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file) {
            continue;
          }
          final stat = await file.stat();
          // A crash before atomic rename can leave an empty reservation. It is
          // not a backup and is preserved, but never offered as one in the UI.
          if (stat.size == 0) {
            continue;
          }
          modified[file.path] = stat.modified;
          visible.add(file);
        } catch (e) {
          _log('Skipping disappeared or unreadable backup: $e');
        }
      }
      visible.sort((a, b) => modified[b.path]!.compareTo(modified[a.path]!));
      return visible;
    } catch (e) {
      _log('Failed to list backups: $e');
      return [];
    }
  }

  // This local publication ledger is deliberately outside the live business
  // database and its backups. Importing a backup cannot confer deletion rights.
  Future<Database> _publicationLedger() async {
    final root = p.dirname(await AppDatabase.instance.databasePath);
    final path = p.join(root, 'restaurants-backup-publications-v1.sqlite');
    await IsolatedBetaRuntime.guardOwnedPath(path);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw FileSystemException('Unsafe backup publication ledger', path);
    }
    await IsolatedBetaRuntime.guardSqliteFile(path);
    return databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        singleInstance: false,
        version: 1,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE published (id INTEGER PRIMARY KEY, dir TEXT NOT NULL, name TEXT NOT NULL, day TEXT NOT NULL, slot TEXT NOT NULL, sha TEXT NOT NULL, bytes INTEGER NOT NULL, UNIQUE(dir,name))',
          );
        },
      ),
    );
  }

  Future<String> _publish(
    File staged,
    Directory dir,
    String name, {
    required String day,
    required String slot,
  }) async {
    final hash = await backupFileChecksum(staged.path);
    final bytes = await staged.length();
    final target = File(p.join(dir.path, name));
    await IsolatedBetaRuntime.guardOwnedPath(target.path);
    final ledger = await _publicationLedger();
    try {
      // Exclusive reservation: even a colliding UUID must never replace an
      // existing file. A crash can leave an unregistered file, never consumed
      // as evidence of ownership on a subsequent run.
      if (await dir.resolveSymbolicLinks() != dir.path) {
        throw FileSystemException('Unsafe backup publication path', dir.path);
      }
      await target.create(exclusive: true);
      await staged.rename(target.path);
      await ledger.insert('published', {
        'dir': dir.path,
        'name': name,
        'day': day,
        'slot': slot,
        'sha': hash,
        'bytes': bytes,
      });
      return target.path;
    } finally {
      await ledger.close();
    }
  }

  Future<void> _retain(
    Directory dir, {
    required bool manual,
    required String keepPath,
    String? protectedRestoreSource,
    required String publishedDay,
    int keepDays = 7,
  }) async {
    // Never enumerate the chosen root to find deletion candidates.
    Database? ledger;
    try {
      final pinned =
          (await AppDatabase.instance.db.query(
            'local_order_archives',
            columns: ['backup_path'],
          )).map((r) => p.normalize(r['backup_path'] as String)).toSet();
      ledger = await _publicationLedger();
      final rows = await ledger.query(
        'published',
        where: 'dir=?',
        whereArgs: [dir.path],
        orderBy: manual ? 'id DESC' : 'day DESC, id DESC',
      );
      // Retention is optional: hold all dates when the local clock moves back.
      // Ordinary first publications need no scans of other large files.
      if (!manual &&
          rows.any((r) => (r['day'] as String).compareTo(publishedDay) > 0)) {
        return;
      }
      if (manual && rows.length <= 10) return;
      if (!manual &&
          rows.map((r) => r['day']).toSet().length <= keepDays &&
          rows.map((r) => "${r['day']}:${r['slot']}").toSet().length ==
              rows.length) {
        return;
      }
      final shape = RegExp(
        r'^restaurants_(\d{4}-\d{2}-\d{2})_[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}_(close|prerestore|[0-2]\d[0-5]\d|manual)\.(db|zip)$',
      );
      final days = <String>{}, slots = <String>{};
      var kept = 0;
      for (final row in rows) {
        final name = row['name'] as String,
            day = row['day'] as String,
            slot = row['slot'] as String;
        final match = shape.firstMatch(name);
        if (match == null ||
            match.group(1) != day ||
            match.group(2) != slot ||
            match.group(3) != (manual ? 'zip' : 'db') ||
            (slot == 'manual') != manual) {
          continue;
        }
        if (await dir.resolveSymbolicLinks() != dir.path) return;
        final f = File(p.join(dir.path, name));
        await IsolatedBetaRuntime.guardOwnedPath(f.path);
        if (pinned.contains(f.path) ||
            (protectedRestoreSource != null &&
                p.equals(f.path, protectedRestoreSource))) {
          continue;
        }
        final type = await FileSystemEntity.type(f.path, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          await ledger.delete(
            'published',
            where: 'id=?',
            whereArgs: [row['id']],
          );
          continue;
        }
        // A foreign/replaced same-size file neither counts towards our
        // retention budget nor becomes eligible for removal.
        if (type != FileSystemEntityType.file ||
            await f.length() != row['bytes'] ||
            await backupFileChecksum(f.path) != row['sha']) {
          continue;
        }
        if (manual) {
          if (kept++ < 10) continue;
        } else {
          days.add(day);
          if (days.length <= keepDays && slots.add('$day:$slot')) continue;
        }
        if (f.path == keepPath ||
            await FileSystemEntity.type(f.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await dir.resolveSymbolicLinks() != dir.path) {
          continue;
        }
        await f.delete();
        await ledger.delete('published', where: 'id=?', whereArgs: [row['id']]);
      }
    } catch (e) {
      _log('Retention skipped: $e');
    } finally {
      await ledger?.close();
    }
  }
}
