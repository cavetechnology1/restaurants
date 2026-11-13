import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../database/app_database.dart';
import 'backup_service.dart';
import 'backup_archive_worker.dart' show backupFileChecksum;
import 'preferences_service.dart';
import 'sync_scheduler.dart';

class ArchivePreview {
  const ArchivePreview(this.cutoff, this.rows, this.fingerprint, this.summary);
  final DateTime cutoff;
  final List<Map<String, Object?>> rows;
  final String fingerprint;
  final Map<String, Map<String, num>> summary;
}

class PreparedArchive {
  const PreparedArchive(
    this.id,
    this.preview,
    this.backup,
    this.checksum,
    this.pdf,
    this.csv,
  );
  final String id, backup, checksum, pdf, csv;
  final ArchivePreview preview;
}

/// Archives active history without deleting accounting, payments, stock or debt.
/// All writes require an active local owner; a preview freezes the exact receipts.
class LocalMaintenanceService {
  static bool _working = false;
  static const maximumBatch = 5000;
  Future<void> _owner(DatabaseExecutor db, int ownerId) async {
    final users = await db.query(
      'users',
      columns: ['id'],
      where: "id = ? AND role = 'owner' AND is_active = 1",
      whereArgs: [ownerId],
    );
    if (users.isEmpty) throw StateError('OWNER_REQUIRED');
  }

  Future<List<Map<String, Object?>>> _eligible(
    DatabaseExecutor db,
    DateTime cutoff,
  ) async {
    final setting = await db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: ['cloud_sync_shop_id'],
    );
    final linked =
        setting.isNotEmpty &&
        (setting.first['value'] as String).trim().isNotEmpty;
    return db.rawQuery(
      '''
      SELECT o.* FROM orders o
      WHERE o.is_archived = 0 AND julianday(o.created_at) < julianday(?)
        AND o.status IN ('completed', 'paid') AND o.due_amount = 0
        AND o.paid_amount >= o.total_amount
        AND (o.fulfillment_status IS NULL OR o.fulfillment_status = '' OR o.fulfillment_status IN ('delivered', 'completed'))
        AND ((COALESCE(o.source, 'pos') = 'pos' AND COALESCE(o.order_type, '') != 'delivery') OR o.fulfillment_status IN ('delivered', 'completed'))
        AND NOT EXISTS (SELECT 1 FROM due_payments dp WHERE dp.order_id = o.id AND dp.sync_status = 'pending')
        AND NOT EXISTS (SELECT 1 FROM shift_sessions s WHERE s.status = 'open' AND s.user_id = o.user_id AND julianday(o.created_at) >= julianday(s.opened_at))
        ${linked ? "AND o.sync_status = 'synced'" : ''}
      ORDER BY o.created_at, o.id LIMIT $maximumBatch
    ''',
      [cutoff.toIso8601String()],
    );
  }

  Future<String> _fingerprint(
    DatabaseExecutor db,
    List<Map<String, Object?>> rows,
  ) async {
    final digestRows = <Object?>[rows];
    final ids = rows.map((row) => row['id']).toList();
    for (final table in ['order_items', 'order_tenders', 'due_payments']) {
      final details = <Map<String, Object?>>[];
      for (var offset = 0; offset < ids.length; offset += 500) {
        final batch = ids.skip(offset).take(500).toList();
        details.addAll(
          await db.query(
            table,
            where: 'order_id IN (${List.filled(batch.length, '?').join(',')})',
            whereArgs: batch,
            orderBy: 'order_id, id',
          ),
        );
      }
      // SQL batch boundaries follow receipt dates, so normalize detail ordering.
      details.sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));
      digestRows.add(details);
    }
    return sha256.convert(utf8.encode(jsonEncode(digestRows))).toString();
  }

  Future<ArchivePreview> preview({
    required int ownerId,
    required DateTime cutoff,
  }) async {
    final db = AppDatabase.instance.db;
    await _owner(db, ownerId);
    if (cutoff.isAfter(DateTime.now())) {
      throw ArgumentError('Choose a past date');
    }
    return db.transaction((tx) async {
      final rows = await _eligible(tx, cutoff);
      final summary = <String, Map<String, num>>{};
      for (final row in rows) {
        final totals = summary.putIfAbsent(
          row['currency_code'] as String,
          () => {
            'orders': 0,
            'subtotal': 0,
            'discount': 0,
            'tax': 0,
            'total': 0,
            'paid': 0,
          },
        );
        totals['orders'] = totals['orders']! + 1;
        for (final field
            in {
              'subtotal': 'subtotal',
              'discount': 'discount_amount',
              'tax': 'tax_amount',
              'total': 'total_amount',
              'paid': 'paid_amount',
            }.entries) {
          totals[field.key] = totals[field.key]! + (row[field.value] as num);
        }
      }
      return ArchivePreview(
        cutoff,
        rows,
        await _fingerprint(tx, rows),
        summary,
      );
    });
  }

  Future<PreparedArchive> prepare({
    required int ownerId,
    required ArchivePreview preview,
    BackupProgressCallback? onProgress,
  }) async {
    if (_working || BackupService.isBusy) throw StateError('MAINTENANCE_BUSY');
    if (preview.rows.isEmpty) throw StateError('NO_ELIGIBLE_ORDERS');
    _working = true;
    try {
      await _owner(AppDatabase.instance.db, ownerId);
      final root = await getApplicationSupportDirectory();
      final id = 'archive_${DateTime.now().microsecondsSinceEpoch}';
      final folder = Directory(p.join(root.path, 'archives', id));
      await folder.create(recursive: true);
      final csvPath = p.join(folder.path, 'receipts.csv'),
          pdfPath = p.join(folder.path, 'summary.pdf');
      String cell(Object? value) {
        var text = '$value';
        // Prevent exported receipt fields being interpreted as spreadsheet formulas.
        if (RegExp(r'^[=+\-@]').hasMatch(text)) text = "'$text";
        return '"${text.replaceAll('"', '""')}"';
      }

      const columns = [
        'receipt_number',
        'created_at',
        'currency_code',
        'subtotal',
        'discount_amount',
        'tax_amount',
        'total_amount',
        'paid_amount',
        'due_amount',
        'payment_method',
        'status',
      ];
      await File(csvPath).writeAsString(
        '\ufeff${columns.join(',')}\n${preview.rows.map((row) => columns.map((column) => cell(row[column] ?? '')).join(',')).join('\n')}\n',
        flush: true,
      );
      final font = pw.Font.ttf(
        await rootBundle.load('assets/fonts/NotoSans-Regular.ttf'),
      );
      final document = pw.Document();
      document.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          theme: pw.ThemeData.withFont(base: font),
          build:
              (_) => [
                pw.Text(
                  'Cave Restaurants — Archive summary',
                  style: const pw.TextStyle(fontSize: 20),
                ),
                pw.SizedBox(height: 12),
                pw.Text(
                  'Prepared: ${DateTime.now().toUtc().toIso8601String()}',
                ),
                pw.Text('Receipts before: ${preview.cutoff.toIso8601String()}'),
                pw.Text(
                  '${preview.rows.length} fully paid, completed receipts. Refunds, debt, pending cloud work, active deliveries and open shifts are excluded.',
                ),
                pw.SizedBox(height: 12),
                pw.TableHelper.fromTextArray(
                  headers: [
                    'Currency',
                    'Receipts',
                    'Subtotal',
                    'Discount',
                    'Tax',
                    'Total',
                    'Paid',
                  ],
                  data: [
                    for (final entry in preview.summary.entries)
                      [
                        entry.key,
                        ...[
                          'orders',
                          'subtotal',
                          'discount',
                          'tax',
                          'total',
                          'paid',
                        ].map(
                          (key) =>
                              key == 'orders'
                                  ? '${entry.value[key]}'
                                  : entry.value[key]!.toStringAsFixed(2),
                        ),
                      ],
                  ],
                ),
                pw.SizedBox(height: 12),
                pw.Text(
                  'Amounts are in each receipt currency. Mixed currency tender details remain in the full backup and lifetime reports. This PDF is a point-in-time summary, not a replacement for the restorable backup. Financial rows, payments, customer debt, stock and loyalty remain unchanged.',
                ),
              ],
        ),
      );
      await File(pdfPath).writeAsBytes(await document.save(), flush: true);
      final settings = await BackupService().loadSettings(PreferencesService());
      final backup = await BackupService().createBackup(
        destinationPath: settings.backupDestinationPath,
        onProgress: onProgress,
      );
      final verified = await BackupService().verifyBackup(
        backup,
        onProgress: onProgress,
      );
      return PreparedArchive(
        id,
        preview,
        backup,
        verified['sha256'] as String,
        pdfPath,
        csvPath,
      );
    } finally {
      _working = false;
    }
  }

  Future<void> archive({
    required int ownerId,
    required PreparedArchive prepared,
  }) async {
    if (_working || BackupService.isBusy) throw StateError('MAINTENANCE_BUSY');
    _working = true;
    try {
      // Verify the actual durable archive still exists before changing visibility.
      if (await backupFileChecksum(prepared.backup) != prepared.checksum ||
          !await File(prepared.pdf).exists() ||
          !await File(prepared.csv).exists()) {
        throw StateError('ARCHIVE_EXPORT_MISSING');
      }
      await SyncScheduler.withPaused(
        () => AppDatabase.instance.db.transaction((tx) async {
          await _owner(tx, ownerId);
          final eligible = await _eligible(tx, prepared.preview.cutoff);
          final ids = prepared.preview.rows.map((row) => row['id']).toSet();
          final current =
              eligible.where((row) => ids.contains(row['id'])).toList();
          if (current.length != ids.length ||
              await _fingerprint(tx, current) != prepared.preview.fingerprint) {
            throw StateError('ARCHIVE_PREVIEW_CHANGED');
          }
          await tx.insert('local_order_archives', {
            'id': prepared.id,
            'created_at': DateTime.now().toUtc().toIso8601String(),
            'cutoff': prepared.preview.cutoff.toIso8601String(),
            'order_count': ids.length,
            'summary_json': jsonEncode(prepared.preview.summary),
            'backup_path': prepared.backup,
            'backup_sha256': prepared.checksum,
            'report_path': prepared.pdf,
            'csv_path': prepared.csv,
          });
          for (final id in ids) {
            await tx.update(
              'orders',
              {'is_archived': 1, 'archive_id': prepared.id},
              where: 'id = ?',
              whereArgs: [id],
            );
          }
          await tx.insert('audit_log', {
            'user_id': ownerId,
            'action': 'archive_orders',
            'detail': jsonEncode({
              'archive': prepared.id,
              'count': ids.length,
              'backupSha256': prepared.checksum,
            }),
          });
        }),
      );
    } finally {
      _working = false;
    }
  }

  Future<List<Map<String, Object?>>> archives({
    required int ownerId,
    int offset = 0,
  }) async {
    await _owner(AppDatabase.instance.db, ownerId);
    return AppDatabase.instance.db.query(
      'local_order_archives',
      orderBy: 'created_at DESC',
      limit: 20,
      offset: offset,
    );
  }

  Future<void> returnToHistory({
    required int ownerId,
    required String archiveId,
  }) async {
    await AppDatabase.instance.db.transaction((tx) async {
      await _owner(tx, ownerId);
      await tx.update(
        'orders',
        {'is_archived': 0, 'archive_id': null},
        where: 'archive_id = ?',
        whereArgs: [archiveId],
      );
      await tx.update(
        'local_order_archives',
        {'status': 'returned'},
        where: 'id = ?',
        whereArgs: [archiveId],
      );
      await tx.insert('audit_log', {
        'user_id': ownerId,
        'action': 'return_archived_orders',
        'detail': archiveId,
      });
    });
  }

  Future<void> optimize({
    required int ownerId,
    BackupProgressCallback? onProgress,
  }) async {
    if (_working || BackupService.isBusy) throw StateError('MAINTENANCE_BUSY');
    _working = true;
    try {
      await _owner(AppDatabase.instance.db, ownerId);
      final settings = await BackupService().loadSettings(PreferencesService());
      await BackupService().createBackup(
        destinationPath: settings.backupDestinationPath,
        onProgress: onProgress,
      );
      await SyncScheduler.withPaused(() async {
        await AppDatabase.instance.db.execute('VACUUM');
        await AppDatabase.instance.db.execute('PRAGMA optimize');
      });
    } finally {
      _working = false;
    }
  }
}
