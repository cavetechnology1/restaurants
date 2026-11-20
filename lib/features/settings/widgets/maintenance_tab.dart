import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:path/path.dart' as p;
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/local_maintenance_service.dart';
import 'settings_shared.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class MaintenanceTab extends ConsumerStatefulWidget {
  const MaintenanceTab({super.key});
  @override
  ConsumerState<MaintenanceTab> createState() => _MaintenanceTabState();
}

class _MaintenanceTabState extends ConsumerState<MaintenanceTab> {
  final _service = LocalMaintenanceService();
  DateTime _cutoff = DateTime(DateTime.now().year, DateTime.now().month, 1);
  ArchivePreview? _preview;
  PreparedArchive? _prepared;
  List<Map<String, Object?>> _archives = [];
  int _page = 0;
  bool _working = false;
  bool _loadFailed = false;
  BackupProgress? _progress;
  int get _ownerId => ref.read(currentUserProvider)!.id;
  void _onProgress(BackupProgress progress) {
    if (mounted) setState(() => _progress = progress);
  }

  @override
  void initState() {
    super.initState();
    _load().catchError((Object _) {
      if (mounted) setState(() => _loadFailed = true);
    });
  }

  Future<void> _load() async {
    if (ref.read(currentUserProvider)?.role != 'owner') return;
    final rows = await _service.archives(ownerId: _ownerId, offset: _page * 20);
    if (mounted) {
      setState(() {
        _archives = rows;
        _loadFailed = false;
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_working) return;
    setState(() => _working = true);
    final t = AppLocalizations.of(context);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        CaveToast.show(
          context,
          t.tr(
            error.toString().contains('ARCHIVE_PREVIEW_CHANGED')
                ? 'archivePreviewChanged'
                : 'maintenanceFailed',
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _working = false;
          _progress = null;
        });
      }
    }
  }

  Future<bool> _confirm(String body) async =>
      await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(AppLocalizations.of(ctx).tr('archiveTitle')),
              content: Text(body),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(AppLocalizations.of(ctx).tr('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(AppLocalizations.of(ctx).tr('confirm')),
                ),
              ],
            ),
      ) ==
      true;
  Future<void> _open(String path) => _run(() async {
    if (!await launchUrl(Uri.file(path))) {
      throw const FileSystemException('Cannot open export');
    }
  });
  Future<void> _print(String path) => _run(() async {
    final bytes = await File(path).readAsBytes();
    await Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: p.basename(path),
    );
  });
  void _refreshHistory() {
    ref.invalidate(localOrderDataProvider);
    ref.invalidate(localStorageHealthProvider);
    ref.invalidate(allOrderCountProvider);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    if (ref.watch(currentUserProvider)?.role != 'owner') {
      return Center(child: Text(t.tr('maintenanceOwnerOnly')));
    }
    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_loadFailed)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Text(t.tr('maintenanceFailed')),
                    TextButton(
                      onPressed: _working ? null : () => _run(_load),
                      child: Text(t.tr('retry')),
                    ),
                  ],
                ),
              ),
            ),
          SettingsSectionCard(
            title: t.tr('archiveTitle'),
            subtitle: t.tr('archiveBody'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.tr('archivePreserved')),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      icon: const Icon(Icons.date_range),
                      label: Text(
                        '${t.tr('archiveBefore')}: ${MaterialLocalizations.of(context).formatMediumDate(_cutoff)}',
                      ),
                      onPressed:
                          _working
                              ? null
                              : () async {
                                final date = await showDatePicker(
                                  context: context,
                                  initialDate: _cutoff,
                                  firstDate: DateTime(2000),
                                  lastDate: DateTime.now(),
                                );
                                if (date != null && mounted) {
                                  setState(() {
                                    _cutoff = date;
                                    _preview = null;
                                    _prepared = null;
                                  });
                                }
                              },
                    ),
                    FilledButton(
                      onPressed:
                          _working
                              ? null
                              : () => _run(() async {
                                final preview = await _service.preview(
                                  ownerId: _ownerId,
                                  cutoff: _cutoff,
                                );
                                if (mounted) {
                                  setState(() {
                                    _preview = preview;
                                    _prepared = null;
                                  });
                                }
                              }),
                      child: Text(t.tr('archivePreview')),
                    ),
                  ],
                ),
                if (_preview != null) ...[
                  const SizedBox(height: 16),
                  Text(
                    t
                        .tr('archiveEligible')
                        .replaceAll('{count}', '${_preview!.rows.length}'),
                  ),
                  for (final entry in _preview!.summary.entries)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '${entry.key}: ${entry.value['orders']} · ${t.tr('total')}: ${entry.value['total']!.toStringAsFixed(2)}',
                      ),
                    ),
                  if (_preview!.rows.length ==
                      LocalMaintenanceService.maximumBatch)
                    Text(t.tr('archiveBatchLimit')),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    icon: const Icon(Icons.backup_outlined),
                    label: Text(t.tr('archivePrepare')),
                    onPressed:
                        _working || _preview!.rows.isEmpty
                            ? null
                            : () => _run(() async {
                              _onProgress(const BackupProgress('preparing'));
                              final prepared = await _service.prepare(
                                ownerId: _ownerId,
                                preview: _preview!,
                                onProgress: _onProgress,
                              );
                              if (mounted) setState(() => _prepared = prepared);
                            }),
                  ),
                ],
                if (_prepared != null) ...[
                  const SizedBox(height: 16),
                  Text(t.tr('archiveReady')),
                  SelectableText(_prepared!.backup),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed:
                            _working ? null : () => _print(_prepared!.pdf),
                        child: Text(t.tr('archivePrint')),
                      ),
                      OutlinedButton(
                        onPressed:
                            _working ? null : () => _open(_prepared!.csv),
                        child: Text(t.tr('archiveOpenCsv')),
                      ),
                      FilledButton(
                        onPressed:
                            _working
                                ? null
                                : () async {
                                  final selected = _prepared!;
                                  if (!await _confirm(
                                    t
                                        .tr('archiveConfirm')
                                        .replaceAll(
                                          '{count}',
                                          '${selected.preview.rows.length}',
                                        ),
                                  )) {
                                    return;
                                  }
                                  await _run(() async {
                                    await _service.archive(
                                      ownerId: _ownerId,
                                      prepared: selected,
                                    );
                                    if (mounted) {
                                      setState(() {
                                        _preview = null;
                                        _prepared = null;
                                      });
                                    }
                                    _refreshHistory();
                                    await _load();
                                  });
                                },
                        child: Text(t.tr('archiveConfirmAction')),
                      ),
                    ],
                  ),
                ],
                if (_progress != null) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: _progress!.fraction),
                  Text(t.tr('backupStage_${_progress!.stage}')),
                ],
                if (_working && _progress == null)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: LinearProgressIndicator(),
                  ),
              ],
            ),
          ),
          SettingsSectionCard(
            title: t.tr('archiveHistory'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_archives.isEmpty) Text(t.tr('archiveHistoryEmpty')),
                for (final row in _archives)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${row['created_at']} · ${row['order_count']} ${t.tr('summaryOrders')}',
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton(
                              onPressed:
                                  _working
                                      ? null
                                      : () =>
                                          _print(row['report_path'] as String),
                              child: Text(t.tr('archivePrint')),
                            ),
                            OutlinedButton(
                              onPressed:
                                  _working
                                      ? null
                                      : () => _open(row['csv_path'] as String),
                              child: Text(t.tr('archiveOpenCsv')),
                            ),
                            if (row['status'] == 'archived')
                              TextButton(
                                onPressed:
                                    _working
                                        ? null
                                        : () => _run(() async {
                                          await _service.returnToHistory(
                                            ownerId: _ownerId,
                                            archiveId: row['id'] as String,
                                          );
                                          _refreshHistory();
                                          await _load();
                                        }),
                                child: Text(t.tr('archiveReturn')),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                Wrap(
                  spacing: 8,
                  children: [
                    if (_page > 0)
                      TextButton(
                        onPressed:
                            _working
                                ? null
                                : () => _run(() async {
                                  _page--;
                                  await _load();
                                }),
                        child: Text(t.tr('previousPage')),
                      ),
                    if (_archives.length == 20)
                      TextButton(
                        onPressed:
                            _working
                                ? null
                                : () => _run(() async {
                                  _page++;
                                  await _load();
                                }),
                        child: Text(t.tr('nextPage')),
                      ),
                  ],
                ),
              ],
            ),
          ),
          SettingsSectionCard(
            title: t.tr('optimizeDatabase'),
            subtitle: t.tr('optimizeDatabaseBody'),
            child: OutlinedButton(
              onPressed:
                  _working
                      ? null
                      : () async {
                        if (!await _confirm(t.tr('optimizeConfirm'))) return;
                        await _run(() async {
                          _onProgress(const BackupProgress('preparing'));
                          await _service.optimize(
                            ownerId: _ownerId,
                            onProgress: _onProgress,
                          );
                          _refreshHistory();
                        });
                      },
              child: Text(t.tr('optimizeDatabase')),
            ),
          ),
        ],
      ),
    );
  }
}
