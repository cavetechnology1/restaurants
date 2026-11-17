import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:printing/printing.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/backup_history_service.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class BackupHistoryViewer extends StatefulWidget {
  const BackupHistoryViewer({super.key, required this.source});
  final String source;
  @override
  State<BackupHistoryViewer> createState() => _BackupHistoryViewerState();
}

class _BackupHistoryViewerState extends State<BackupHistoryViewer> {
  BackupHistorySession? _session;
  final _search = TextEditingController();
  Map<String, int> _counts = {};
  List<Map<String, Object?>> _totals = [], _rows = [];
  String _table = 'summary';
  bool _loading = true, _working = false, _failed = false;
  int _offset = 0, _request = 0;
  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    BackupHistorySession? session;
    try {
      session = await BackupHistorySession.open(widget.source);
      final counts = await session.counts(), totals = await session.totals();
      if (!mounted) {
        await session.close();
        return;
      }
      setState(() {
        _session = session;
        _counts = counts;
        _totals = totals;
        _loading = false;
      });
    } catch (_) {
      await session?.close();
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _session?.close();
    super.dispose();
  }

  Future<void> _loadRows() async {
    final session = _session;
    if (session == null || _table == 'summary') return;
    final request = ++_request;
    setState(() => _loading = true);
    try {
      final rows = await session.rows(
        _table,
        search: _search.text,
        offset: _offset,
      );
      if (mounted && request == _request) setState(() => _rows = rows);
    } catch (_) {
      if (mounted) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('backupDbPreviewFailed'),
        );
      }
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  Future<void> _export() async {
    final session = _session;
    if (session == null) return;
    setState(() => _working = true);
    try {
      final chosen = await FilePicker.platform.getDirectoryPath();
      if (chosen == null) return;
      final folder = await Directory(chosen).createTemp('cave_backup_export_');
      await session.exportCsv(folder);
      await File(
        p.join(folder.path, 'summary.pdf'),
      ).writeAsBytes(await session.summaryPdf());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: SelectableText(
              folder.path,
              textDirection: TextDirection.ltr,
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('backupExportFailed'),
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _print() async {
    final session = _session;
    if (session == null || _working) return;
    setState(() => _working = true);
    try {
      await Printing.layoutPdf(
        onLayout: (_) async => Uint8List.fromList(await session.summaryPdf()),
      );
    } catch (_) {
      if (mounted) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('backupExportFailed'),
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _details(Map<String, Object?> row) async {
    final t = AppLocalizations.of(context);
    final items =
        _table == 'orders' && row['id'] is int
            ? await _session!.orderItems(row['id'] as int)
            : const <Map<String, Object?>>[];
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(
              (row['receipt_number'] ?? row['name'] ?? row['id']).toString(),
            ),
            content: SizedBox(
              width: 640,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final entry in row.entries.where(
                      (entry) => [
                        'name',
                        'name_ar',
                        'sku',
                        'barcode',
                        'cost_price',
                        'sell_price',
                        'stock_qty',
                        'receipt_number',
                        'created_at',
                        'total_amount',
                        'paid_amount',
                        'due_amount',
                        'currency_code',
                        'status',
                        'product_name',
                        'qty',
                        'unit_price',
                        'line_total',
                      ].contains(entry.key),
                    ))
                      SelectableText(
                        '${t.tr({'name': 'productName', 'name_ar': 'productNameAr', 'sku': 'sku', 'barcode': 'barcode', 'cost_price': 'costPrice', 'sell_price': 'sellPrice', 'stock_qty': 'stockQty', 'receipt_number': 'receiptNumber', 'created_at': 'date', 'total_amount': 'total', 'paid_amount': 'paid', 'due_amount': 'due', 'currency_code': 'currency', 'status': 'status', 'product_name': 'productName', 'qty': 'quantity', 'unit_price': 'unitPrice', 'line_total': 'total'}[entry.key]!)}: ${entry.value ?? ''}',
                      ),
                    if (items.isNotEmpty) const Divider(),
                    for (final item in items)
                      Text(
                        '${item['product_name']} × ${item['qty']} · ${item['unit_price']} · ${item['line_total']}',
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.tr('close')),
              ),
            ],
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), session = _session;
    final metadata = session?.metadata ?? {};
    final shop = metadata['shop'] is Map ? metadata['shop'] as Map : const {};
    return Dialog(
      child: SizedBox(
        width: 1000,
        height: 680,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      t.tr('backupHistoryTitle'),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: t.tr('close'),
                    onPressed: _working ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Text(
                t.tr(
                  session != null && metadata.isEmpty
                      ? 'backupUnmarkedRecovery'
                      : 'backupHistoryBody',
                ),
              ),
              Text(p.basename(widget.source), textDirection: TextDirection.ltr),
              const SizedBox(height: 12),
              if (session != null)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final table in [
                      'summary',
                      'products',
                      'orders',
                      'order_items',
                    ].where(
                      (table) =>
                          table == 'summary' || session.tables.contains(table),
                    ))
                      ChoiceChip(
                        label: Text(
                          t.tr(
                            {
                              'summary': 'navSummary',
                              'products': 'navProducts',
                              'orders': 'navOrders',
                              'order_items': 'backupHistoryItems',
                            }[table]!,
                          ),
                        ),
                        selected: _table == table,
                        onSelected: (_) {
                          _request++;
                          setState(() {
                            _table = table;
                            _offset = 0;
                            _search.clear();
                            _loading = false;
                          });
                          _loadRows();
                        },
                      ),
                  ],
                ),
              if (_table != 'summary')
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _search,
                        decoration: InputDecoration(labelText: t.tr('search')),
                        onSubmitted: (_) {
                          _offset = 0;
                          _loadRows();
                        },
                      ),
                    ),
                    IconButton(
                      tooltip: t.tr('search'),
                      onPressed: () {
                        _offset = 0;
                        _loadRows();
                      },
                      icon: const Icon(Icons.search),
                    ),
                  ],
                ),
              if (_loading || _working) const LinearProgressIndicator(),
              const SizedBox(height: 12),
              Expanded(
                child:
                    _failed
                        ? Center(child: Text(t.tr('backupDbPreviewFailed')))
                        : session == null
                        ? const SizedBox.shrink()
                        : _table == 'summary'
                        ? SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${shop['name'] ?? shop['nameAr'] ?? ''}',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              SelectableText(
                                '${t.tr('appVersion')}: ${metadata['appVersion'] ?? t.tr('backupLegacyVersion')} + ${metadata['appBuild'] ?? '?'}',
                              ),
                              SelectableText(
                                '${t.tr('backupHistorySchema')}: ${metadata['schemaVersion'] ?? '?'} · ${metadata['createdAt'] ?? t.tr('backupLegacyVersion')}',
                              ),
                              const SizedBox(height: 12),
                              for (final row in _totals)
                                Text(
                                  '${row['currency_code']}: ${t.tr('total')}: ${row['sales']} · ${t.tr('paid')}: ${row['paid']} · ${t.tr('due')}: ${row['due']}',
                                ),
                              const SizedBox(height: 12),
                              for (final entry in _counts.entries)
                                Text(
                                  '${t.tr({'products': 'navProducts', 'orders': 'navOrders', 'customers': 'navCustomers', 'categories': 'navCategories', 'brands': 'navBrands', 'expenses': 'navExpenses', 'order_items': 'backupHistoryItems', 'order_tenders': 'payments', 'due_payments': 'payments'}[entry.key] ?? entry.key)}: ${entry.value}',
                                ),
                            ],
                          ),
                        )
                        : ListView.builder(
                          itemCount: _rows.length,
                          itemBuilder: (_, index) {
                            final row = _rows[index],
                                image = session.imagePath(
                                  _rows[index]['image_path'],
                                );
                            return ListTile(
                              leading:
                                  image == null
                                      ? null
                                      : Image.file(
                                        File(image),
                                        width: 48,
                                        height: 48,
                                        fit: BoxFit.cover,
                                        errorBuilder:
                                            (_, error, stack) => const Icon(
                                              Icons
                                                  .image_not_supported_outlined,
                                            ),
                                      ),
                              title: Text(
                                (row['name'] ??
                                        row['product_name'] ??
                                        row['receipt_number'] ??
                                        row['id'])
                                    .toString(),
                              ),
                              subtitle: Text(
                                [
                                  for (final key in [
                                    'code',
                                    'created_at',
                                    'currency_code',
                                    'sell_price',
                                    'qty',
                                    'unit_price',
                                    'total_amount',
                                    'status',
                                  ])
                                    if (row[key] != null) row[key].toString(),
                                ].join(' · '),
                              ),
                              onTap: () => _details(row),
                            );
                          },
                        ),
              ),
              if (session != null)
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (_table != 'summary') ...[
                      IconButton(
                        tooltip: t.tr('previous'),
                        onPressed:
                            _loading || _offset == 0
                                ? null
                                : () {
                                  _offset = (_offset - 100).clamp(0, 1 << 31);
                                  _loadRows();
                                },
                        icon: const Icon(Icons.chevron_left),
                      ),
                      Text('${_offset + 1}–${_offset + _rows.length}'),
                      IconButton(
                        tooltip: t.tr('next'),
                        onPressed:
                            _loading || _rows.length < 100
                                ? null
                                : () {
                                  _offset += 100;
                                  _loadRows();
                                },
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                    OutlinedButton.icon(
                      onPressed: _working ? null : _export,
                      icon: const Icon(Icons.file_download_outlined),
                      label: Text(t.tr('backupHistoryExport')),
                    ),
                    OutlinedButton.icon(
                      onPressed: _working ? null : _print,
                      icon: const Icon(Icons.print_outlined),
                      label: Text(t.tr('backupHistoryPrint')),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
