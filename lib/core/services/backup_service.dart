import 'backup_history_service.dart';
import 'app_info_service.dart';
import 'dart:io';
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
  static int _snapshotSequence = 0;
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
    final backupDir = Directory(p.join(supportDir.path, 'backups'));
    if (!await backupDir.exists()) {
      await backupDir.create(recursive: true);
    }
    return backupDir;
  }

  Future<Directory> _resolvedBackupDirectory(String? destinationPath) async {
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

  Future<Directory> resolveBackupDirectory({String? destinationPath}) async {
    return _resolvedBackupDirectory(destinationPath);
  }

  Future<Directory> resolveAutoBackupDirectory({
    String? destinationPath,
    bool ensureExists = true,
  }) async {
    final root = await _resolvedBackupDirectory(destinationPath);
    final autoDir = Directory(p.join(root.path, 'auto'));
    if (ensureExists && !await autoDir.exists()) {
      await autoDir.create(recursive: true);
    }
    return autoDir;
  }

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
    BackupProgressCallback? onProgress,
    BackupCancellation? cancellation,
  }) async {
    cancellation?.check();
    onProgress?.call(const BackupProgress('preparing'));
    final supportDir = Directory(
      p.dirname(await AppDatabase.instance.databasePath),
    );
    final backupDir = await _resolvedBackupDirectory(destinationPath);
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    final zipPath = p.join(backupDir.path, 'backup_$stamp.zip');
    final temporaryZip = File('$zipPath.tmp');
    final snapshotDir = await Directory.systemTemp.createTemp(
      'cave_restaurants_snapshot_',
    );
    try {
      final snapshot = p.join(snapshotDir.path, 'cave_restaurants.db');
      await _snapshotDatabase(snapshot);
      await validateDatabaseFile(snapshot, stampMetadata: true);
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
      await temporaryZip.rename(zipPath);
      _cacheVerifiedBackup(zipPath);
      final prefs = PreferencesService();
      await prefs.setString(lastVerifiedBackupPathKey, zipPath);
      await prefs.setString(
        lastVerifiedBackupAtKey,
        DateTime.now().toUtc().toIso8601String(),
      );
      await _pruneBackups(backupDir);
      onProgress?.call(const BackupProgress('done'));
      return zipPath;
    } finally {
      if (await temporaryZip.exists()) await temporaryZip.delete();
      await snapshotDir.delete(recursive: true);
    }
  }

  Future<void> validateDatabaseFile(
    String path, {
    bool stampMetadata = false,
  }) async {
    final headerFile = await File(path).open();
    try {
      if (String.fromCharCodes(await headerFile.read(16)) !=
          'SQLite format 3\u0000') {
        throw FileSystemException('BACKUP_INVALID_DATABASE', path);
      }
    } finally {
      await headerFile.close();
    }
    final database = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      if (stampMetadata) {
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
          'format': 'cave-restaurants-backup-metadata',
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
    final staging = await Directory.systemTemp.createTemp(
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
    if (AppDatabase.instance.isOpen) {
      final db = AppDatabase.instance.db;
      // Parameters keep chosen disk paths out of SQL text. VACUUM INTO creates
      // a consistent, compact standalone database on the SQLite worker.
      await db.execute('VACUUM INTO ?', [destination]);
    } else {
      await File(await AppDatabase.instance.databasePath).copy(destination);
    }
    await _removeSessionSecrets(destination);
  }

  /// Backups are shared and stored off the computer, so they never carry the
  /// cloud sign-in. Older versions kept the tokens in the settings table.
  Future<void> _removeSessionSecrets(String databasePath) async {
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

      final now = DateTime.now();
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
      await _writeAutoSnapshot(settings, 'pos_${today}_$stamp.db');
      await preferences.setString(lastAutoBackupDateKey, today);
    } catch (e, st) {
      _log('Auto backup skipped due to error: $e');
      _log(st.toString());
    }
  }

  /// Database-only snapshot taken every time the app window is closed, so
  /// a till that's opened and closed daily always has a same-day backup -
  /// the launch-time scheduled check alone never fires again for a till
  /// left running for days. One file per day (`pos_<date>_close.db`),
  /// overwritten by each later close that day, so closing ten times can't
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

      final today = _dateKey(DateTime.now());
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
        'pos_${today}_close.db',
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
  /// [fileName], including committed WAL records, then prunes.
  /// Copies to a temp name first and renames, so a process killed mid-copy
  /// leaves at worst a stray .tmp - never a truncated .db sitting where
  /// the day's good backup used to be.
  Future<String> _writeAutoSnapshot(
    BackupSettings settings,
    String fileName, {
    BackupProgressCallback? onProgress,
    BackupCancellation? cancellation,
  }) async {
    final rootBackupDir = await _resolvedBackupDirectory(
      settings.backupDestinationPath,
    );
    final autoDir = Directory(p.join(rootBackupDir.path, 'auto'));
    if (!await autoDir.exists()) {
      await autoDir.create(recursive: true);
    }

    final backupPath = p.join(autoDir.path, fileName);
    final tempPath =
        '$backupPath.${DateTime.now().microsecondsSinceEpoch}.${++_snapshotSequence}.tmp';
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
      await validateDatabaseFile(tempPath, stampMetadata: true);
      cancellation?.check();
      onProgress?.call(
        const BackupProgress('finishing', completedSteps: 3, totalSteps: 4),
      );
      await File(tempPath).rename(backupPath);
      _cacheVerifiedBackup(backupPath);
    } finally {
      if (await File(tempPath).exists()) await File(tempPath).delete();
    }

    await _pruneAutoDbBackups(
      autoDir,
      keepDays: settings.autoBackupRetentionDays,
    );
    return backupPath;
  }

  Future<BackupDbPreview> previewDatabase(String dbPath) async {
    final normalized = dbPath.trim();
    if (normalized.isEmpty) {
      throw FileSystemException('Database path is empty', dbPath);
    }

    final localPreviewDbPath = await _preparePreviewDatabase(normalized);
    _log('Previewing database from local copy: $localPreviewDbPath');

    sqfliteFfiInit();
    // NOT opened readOnly: a standalone copy of a WAL-mode database file
    // (no accompanying -wal/-shm sidecar files, which is exactly what
    // _preparePreviewDatabase above always produces - a plain file copy
    // or a zip extraction) cannot be opened read-only by SQLite at all -
    // it needs write access to set up the shared-memory bookkeeping WAL
    // mode requires, even just to read. Opened readOnly, this call always
    // threw for a real backup, since every backup this app produces is a
    // WAL-mode database. Safe to open writable here since this is always
    // a disposable, already-copied preview file - never the live database.
    final db = await databaseFactoryFfi
        .openDatabase(localPreviewDbPath)
        .catchError((e) {
          _log('Failed to open preview DB "$localPreviewDbPath": $e');
          throw e;
        });

    try {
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
      await db.close();
    }
  }

  Future<String> _preparePreviewDatabase(String sourcePath) async {
    final supportDir = Directory(
      p.dirname(await AppDatabase.instance.databasePath),
    );
    final previewDir = Directory(p.join(supportDir.path, 'backups', 'preview'));
    if (!await previewDir.exists()) {
      await previewDir.create(recursive: true);
    }

    final tempDbPath = p.join(previewDir.path, 'preview_cave_restaurants.db');
    final sourceLower = sourcePath.toLowerCase();

    if (sourceLower.endsWith('.zip')) {
      final zipFile = File(sourcePath);
      if (!await zipFile.exists()) {
        throw FileSystemException('Backup zip file not found', sourcePath);
      }
      final work = await Directory.systemTemp.createTemp('cave_preview_');
      try {
        await runBackupArchiveWorker({
          'action': 'extract',
          'source': sourcePath,
          'destination': work.path,
        });
        await validateDatabaseFile(p.join(work.path, 'cave_restaurants.db'));
        await File(p.join(work.path, 'cave_restaurants.db')).copy(tempDbPath);
      } finally {
        await work.delete(recursive: true);
      }
      return tempDbPath;
    }

    final dbFile = File(sourcePath);
    if (!await dbFile.exists()) {
      throw FileSystemException('DB file not found', sourcePath);
    }
    try {
      final handle = dbFile.openSync(mode: FileMode.read);
      handle.closeSync();
    } catch (e) {
      _log('Database file is not readable: $sourcePath. Error: $e');
      throw FileSystemException('DB file is not readable', sourcePath);
    }

    await dbFile.copy(tempDbPath);
    return tempDbPath;
  }

  /// Restores from a manual `.zip` backup or an auto/close-time `.db`
  /// snapshot. The file is validated before anything is touched, and the
  /// current database is saved first as today's `pos_<date>_prerestore.db`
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
    final root = p.dirname(await AppDatabase.instance.databasePath);
    final work = await Directory(root).createTemp('.restore_');
    final candidate = Directory(p.join(work.path, 'candidate')),
        previous = Directory(p.join(work.path, 'previous'));
    await candidate.create();
    await previous.create();
    final marker = File(p.join(root, '.restore-state.json'));
    var journalWritten = false;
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
        await File(backupPath).copy(p.join(candidate.path, 'cave_restaurants.db'));
      }
      await validateDatabaseFile(p.join(candidate.path, 'cave_restaurants.db'));
      final prefs = PreferencesService();
      final settings = await loadSettings(prefs);
      // Keep a complete verified undo backup as well as the traditional DB snapshot.
      await _createBackup(
        destinationPath: settings.backupDestinationPath,
        onProgress: onProgress,
      );
      await _writeAutoSnapshot(
        settings,
        'pos_${_dateKey(DateTime.now())}_prerestore.db',
      );
      final manifest = details['manifest'] as Map?;
      final replacing = <String>[
        'cave_restaurants.db',
        if (zip)
          ...RestoreRecovery.names
              .skip(1)
              .where(
                (name) =>
                    manifest != null ||
                    Directory(p.join(candidate.path, name)).existsSync(),
              ),
      ];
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
      await AppDatabase.instance.close();
      for (final suffix in ['-wal', '-shm']) {
        await RestoreRecovery.remove(p.join(root, 'cave_restaurants.db$suffix'));
      }
      final temporaryMarker = File('${marker.path}.tmp');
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
      } else if (!AppDatabase.instance.isOpen) {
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
      if (!p.isWithin(folder, path) || !await File(path).exists()) return null;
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
      final backupDir = await _resolvedBackupDirectory(destinationPath);
      if (!await backupDir.exists()) return [];
      final files = <File>[
        ...await backupDir
            .list()
            .where((e) => e is File && e.path.endsWith('.zip'))
            .cast<File>()
            .toList(),
      ];
      final autoDir = Directory(p.join(backupDir.path, 'auto'));
      if (await autoDir.exists()) {
        files.addAll(
          await autoDir
              .list()
              .where((e) => e is File && e.path.endsWith('.db'))
              .cast<File>()
              .toList(),
        );
      }
      final modified = {for (final f in files) f.path: await f.lastModified()};
      files.sort((a, b) => modified[b.path]!.compareTo(modified[a.path]!));
      return files;
    } catch (e) {
      _log('Failed to list backups: $e');
      return [];
    }
  }

  Future<void> _pruneBackups(Directory dir) async {
    try {
      // Cleanup archives pin their complete backup, including after return to history.
      final pinned =
          (await AppDatabase.instance.db.query(
            'local_order_archives',
            columns: ['backup_path'],
          )).map((row) => p.normalize(row['backup_path'] as String)).toSet();
      final files =
          await dir
              .list()
              .where(
                (e) =>
                    e is File &&
                    e.path.endsWith('.zip') &&
                    !pinned.contains(p.normalize(e.path)),
              )
              .toList();
      files.sort((a, b) => b.path.compareTo(a.path));
      if (files.length > 10) {
        for (final old in files.sublist(10)) {
          await old.delete();
        }
      }
    } catch (e) {
      _log('Failed to prune zip backups: $e');
    }
  }

  /// Keeps every auto-backup file from the newest [keepDays] distinct days.
  /// Counted by day, not by file: a day can now hold both a scheduled
  /// snapshot and a close-time one, and counting files would let a busy
  /// day push older days out of retention.
  Future<void> _pruneAutoDbBackups(
    Directory dir, {
    required int keepDays,
  }) async {
    try {
      final datePattern = RegExp(r'^pos_(\d{4}-\d{2}-\d{2})');
      final files =
          await dir
              .list()
              .where((e) => e is File && e.path.endsWith('.db'))
              .toList();
      final byDay = <String, List<FileSystemEntity>>{};
      for (final f in files) {
        final match = datePattern.firstMatch(p.basename(f.path));
        if (match == null) continue;
        byDay.putIfAbsent(match.group(1)!, () => []).add(f);
      }
      final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
      for (final day in days.skip(keepDays)) {
        for (final old in byDay[day]!) {
          await old.delete();
        }
      }
    } catch (e) {
      _log('Failed to prune auto DB backups: $e');
    }
  }
}
