import 'isolated_beta_runtime.dart';
import 'backup_product_identity.dart';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:pdf/widgets.dart' as pw;
import 'backup_archive_worker.dart';

/// A disposable copy, never the active till database. No migrations or restore.
class BackupHistorySession {
  BackupHistorySession._(this.root, this._db, this.tables, this.metadata);
  final Directory root;
  final Database _db;
  final Set<String> tables;
  final Map<String, dynamic> metadata;
  static const exportTables = [
    'products',
    'categories',
    'brands',
    'customers',
    'orders',
    'order_items',
    'order_tenders',
    'due_payments',
    'expenses',
  ];

  static Future<BackupHistorySession> open(String source) async {
    await IsolatedBetaRuntime.guardOwnedPath(source);
    final root = await IsolatedBetaRuntime.createTemporaryDirectory(
      'cave_backup_history_',
    );
    Database? db;
    try {
      if (source.toLowerCase().endsWith('.zip')) {
        await runBackupArchiveWorker({
          'action': 'extract',
          'source': source,
          'destination': root.path,
        });
      } else {
        await File(source).copy(p.join(root.path, 'cave_restaurants.db'));
      }
      await IsolatedBetaRuntime.guardSqliteFile(
        p.join(root.path, 'cave_restaurants.db'),
      );
      db = await databaseFactoryFfi.openDatabase(
        p.join(root.path, 'cave_restaurants.db'),
        options: OpenDatabaseOptions(singleInstance: false),
      );
      final integrity = await db.rawQuery('PRAGMA integrity_check');
      if (integrity.length != 1 || integrity.first.values.first != 'ok') {
        throw const FormatException('BACKUP_INVALID_DATABASE');
      }
      final tables =
          (await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table'",
          )).map((row) => row['name'] as String).toSet();
      // Unmarked old records may be browsed without adoption or migration.
      // They never pass verify/restore. Known foreign/conflicting marks fail.
      final metadata =
          await BackupProductIdentity.readEmbedded(
            db,
            allowMissing: !IsolatedBetaRuntime.enabled,
          ) ??
          <String, dynamic>{};
      // Enforced by SQLite as well as by the viewer's public API.
      await db.execute('PRAGMA query_only = ON');
      return BackupHistorySession._(root, db, tables, metadata);
    } catch (_) {
      await db?.close();
      await root.delete(recursive: true);
      rethrow;
    }
  }

  Future<List<Map<String, Object?>>> rows(
    String table, {
    String search = '',
    int offset = 0,
    int limit = 100,
  }) async {
    if (!exportTables.contains(table) || !tables.contains(table)) return [];
    final columns =
        (await _db.rawQuery(
          'PRAGMA table_info("$table")',
        )).map((row) => row['name'] as String).toList();
    final filter = search.trim();
    final clause =
        filter.isEmpty
            ? ''
            : ' WHERE ${columns.map((name) => 'CAST("${name.replaceAll('"', '""')}" AS TEXT) LIKE ?').join(' OR ')}';
    final args = <Object?>[
      if (filter.isNotEmpty)
        for (final _ in columns) '%$filter%',
      limit.clamp(1, 500),
      offset.clamp(0, 1 << 31),
    ];
    return _db.rawQuery('SELECT * FROM "$table"$clause LIMIT ? OFFSET ?', args);
  }

  Future<Map<String, int>> counts() async => {
    for (final table in exportTables.where(tables.contains))
      table:
          (await _db.rawQuery('SELECT COUNT(*) AS n FROM "$table"')).first['n']
              as int,
  };
  Future<List<Map<String, Object?>>> totals() async {
    if (!tables.contains('orders')) return [];
    final columns =
        (await _db.rawQuery(
          'PRAGMA table_info(orders)',
        )).map((row) => row['name']).toSet();
    if (!columns.containsAll([
      'currency_code',
      'total_amount',
      'paid_amount',
      'due_amount',
    ])) {
      return [];
    }
    return _db.rawQuery(
      'SELECT currency_code, COUNT(*) AS receipts, SUM(total_amount) AS sales, SUM(paid_amount) AS paid, SUM(due_amount) AS due FROM orders GROUP BY currency_code',
    );
  }

  Future<List<Map<String, Object?>>> orderItems(int orderId) async {
    if (!tables.contains('order_items')) return [];
    return _db.query(
      'order_items',
      where: 'order_id = ?',
      whereArgs: [orderId],
    );
  }

  String? imagePath(Object? original) {
    if (original is! String || original.isEmpty) return null;
    final normalized = original.replaceAll('\\', '/');
    final folder =
        normalized.contains('/product_images/') ||
                normalized.startsWith('product_images/')
            ? 'product_images'
            : normalized.contains('/logos/') || normalized.startsWith('logos/')
            ? 'logos'
            : null;
    if (folder == null) return null;
    final candidate = p.join(root.path, folder, p.posix.basename(normalized));
    IsolatedBetaRuntime.guardOwnedPathSync(candidate);
    return File(candidate).existsSync() ? candidate : null;
  }

  static String _csv(Object? value) {
    var text = value?.toString() ?? '';
    if (value is String && RegExp(r'^\s*[=+@-]').hasMatch(text)) {
      text = "'$text";
    }
    return '"${text.replaceAll('"', '""')}"';
  }

  Future<void> exportCsv(Directory destination) async {
    await IsolatedBetaRuntime.guardOwnedPath(destination.path);
    await destination.create(recursive: true);
    for (final table in exportTables.where(tables.contains)) {
      final columnInfo = await _db.rawQuery('PRAGMA table_info("$table")');
      final columns = columnInfo.map((row) => row['name'] as String).toList();
      final primary =
          columnInfo.where((row) => (row['pk'] as int) > 0).toList();
      final indexedId = primary.length == 1 && primary.single['name'] == 'id';
      Object? lastId;
      final output = p.join(destination.path, '$table.csv');
      await IsolatedBetaRuntime.guardOwnedPath(output);
      final sink = File(output).openWrite();
      try {
        sink.writeln(columns.map(_csv).join(','));
        var offset = 0;
        while (true) {
          final batch =
              indexedId
                  ? await _db.rawQuery(
                    'SELECT * FROM "$table" ${lastId == null ? '' : 'WHERE id > ?'} ORDER BY id LIMIT 500',
                    [if (lastId != null) lastId],
                  )
                  : await rows(table, offset: offset, limit: 500);
          if (batch.isEmpty) break;
          for (final row in batch) {
            sink.writeln(columns.map((column) => _csv(row[column])).join(','));
          }
          offset += batch.length;
          if (indexedId) lastId = batch.last['id'];
          await sink.flush();
        }
      } finally {
        await sink.close();
      }
    }
  }

  Future<List<int>> summaryPdf() async {
    final regular = pw.Font.ttf(
      await rootBundle.load('assets/fonts/NotoSans-Regular.ttf'),
    );
    final arabic = pw.Font.ttf(
      await rootBundle.load('assets/fonts/NotoNaskhArabic-Regular.ttf'),
    );
    final pdf = pw.Document();
    final summary = await counts(), amounts = await totals();
    final shop = metadata['shop'] is Map ? metadata['shop'] as Map : const {};
    final name = (shop['name'] ?? shop['nameAr'] ?? '').toString();
    pdf.addPage(
      pw.MultiPage(
        theme: pw.ThemeData.withFont(base: regular, fontFallback: [arabic]),
        build:
            (_) => [
              pw.Header(level: 0, text: 'Cave Restaurants historical backup'),
              if (name.isNotEmpty)
                pw.Text(
                  name,
                  textDirection:
                      RegExp(r'[\u0600-\u06ff]').hasMatch(name)
                          ? pw.TextDirection.rtl
                          : pw.TextDirection.ltr,
                ),
              pw.Text(
                'Created: ${metadata['createdAt'] ?? 'Unknown (legacy backup)'}',
              ),
              pw.Text(
                'App: ${metadata['appVersion'] ?? 'Unknown'} + ${metadata['appBuild'] ?? 'Unknown'}; schema: ${metadata['schemaVersion'] ?? 'Unknown'}',
              ),
              pw.SizedBox(height: 16),
              for (final entry in summary.entries)
                pw.Text('${entry.key}: ${entry.value}'),
              pw.SizedBox(height: 16),
              for (final row in amounts)
                pw.Text(
                  '${row['currency_code']}: ${row['receipts']} receipts; sales ${row['sales']}; paid ${row['paid']}; due ${row['due']}',
                ),
              pw.SizedBox(height: 16),
              pw.Text(
                'Amounts remain in their original currencies. Detailed records are in the CSV exports and database. This report describes this backup only.',
              ),
            ],
      ),
    );
    return pdf.save();
  }

  Future<void> close() async {
    try {
      await _db.close();
    } finally {
      if (await root.exists()) await root.delete(recursive: true);
    }
  }
}
