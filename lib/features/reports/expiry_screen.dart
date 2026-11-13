import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/utils/expiry.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/responsive_page_header.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Expiry, as on the web and the phone: batches that have expired or are
/// about to, with the units at risk, and "Receive a batch" (lot, quantity,
/// expiry date; the quantity is added to the product's stock). Batches live
/// on the shop's products in the cloud, so the till must be linked and online.
class ExpiryScreen extends ConsumerStatefulWidget {
  const ExpiryScreen({super.key});

  @override
  ConsumerState<ExpiryScreen> createState() => _ExpiryScreenState();
}

class _ExpiryScreenState extends ConsumerState<ExpiryScreen> {
  int _soon = 30;
  List<ExpiryProduct>? _products;
  bool _offline = false;
  bool _receiving = false;
  List<PendingExpiryBatch> _pending = const [];
  bool _pendingNeedsReview = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final arabic = AppLocalizations.of(context).isRtl;
    final products = await ref
        .read(cloudSyncServiceProvider)
        .fetchExpiryProducts(arabic: arabic);
    var pending = _pending;
    var needsReview = false;
    try {
      pending = await ref.read(cloudSyncServiceProvider).pendingExpiryBatches();
    } catch (_) {
      needsReview = true;
    }
    if (!mounted) return;
    setState(() {
      _pending = pending;
      _pendingNeedsReview = needsReview;
      _offline = products == null;
      _products = products ?? _products;
    });
  }

  Future<void> _receive() async {
    if (_receiving) return;
    setState(() => _receiving = true);
    try {
      await _receiveDialog();
    } finally {
      if (mounted) setState(() => _receiving = false);
    }
  }

  Future<void> _retry(String operationId) async {
    if (_receiving) return;
    setState(() => _receiving = true);
    try {
      final saved = await ref
          .read(cloudSyncServiceProvider)
          .retryExpiryBatch(operationId);
      if (mounted && !saved) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('expiryPendingReview'),
        );
      }
      await _load();
    } finally {
      if (mounted) setState(() => _receiving = false);
    }
  }

  Future<void> _receiveDialog() async {
    final t = AppLocalizations.of(context);
    final products = _products ?? const [];
    String? productId;
    final lot = TextEditingController();
    final qty = TextEditingController();
    DateTime? date;
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setD) => AlertDialog(
                  title: Text(t.tr('expiryReceive')),
                  content: SizedBox(
                    width: 420,
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          DropdownButtonFormField<String>(
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: t.tr('expiryProduct'),
                            ),
                            items: [
                              for (final p in products)
                                DropdownMenuItem(
                                  value: p.id,
                                  child: Text(
                                    p.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (v) => setD(() => productId = v),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: lot,
                            maxLength: 40,
                            decoration: InputDecoration(
                              labelText: t.tr('expiryLot'),
                              helperText: t.tr('expiryLotHint'),
                            ),
                          ),
                          TextField(
                            controller: qty,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              labelText: t.tr('expiryQty'),
                              helperText: t.tr('expiryQtyHint'),
                            ),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.event),
                            label: Text(
                              date == null
                                  ? t.tr('expiryExpiresOn')
                                  : isoDayOf(date!),
                            ),
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: ctx,
                                initialDate: DateTime.now().add(
                                  const Duration(days: 90),
                                ),
                                firstDate: DateTime.now().subtract(
                                  const Duration(days: 365),
                                ),
                                lastDate: DateTime.now().add(
                                  const Duration(days: 365 * 6),
                                ),
                              );
                              if (picked != null) setD(() => date = picked);
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(t.tr('cancel')),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(t.tr('save')),
                    ),
                  ],
                ),
          ),
    );
    final q = double.tryParse(qty.text.trim()) ?? 0;
    final lotValue = lot.text.trim();
    lot.dispose();
    qty.dispose();
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (productId == null || q <= 0 || date == null) {
      CaveToast.showOn(messenger, t.tr('expiryInvalid'));
      return;
    }
    final saved = await ref
        .read(cloudSyncServiceProvider)
        .receiveBatch(
          productId: productId!,
          lot: lotValue,
          qty: q,
          expiresAt: isoDayOf(date!),
        );
    if (!saved) {
      CaveToast.showOn(messenger, t.tr('expiryPendingReview'));
    }
    await _load();
  }

  static String isoDayOf(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final linked = ref.watch(cloudSyncEnabledProvider).valueOrNull;
    final rows = <({String name, BatchLeft batch})>[];
    var tracked = 0;
    for (final p in _products ?? const <ExpiryProduct>[]) {
      if (p.batches.isNotEmpty) tracked++;
      for (final b in remainingBatches(p.batches, p.stock, soonDays: _soon)) {
        if (b.state != 'ok') rows.add((name: p.name, batch: b));
      }
    }
    rows.sort((a, b) => (a.batch.days ?? 0).compareTo(b.batch.days ?? 0));
    final expired = rows
        .where((r) => r.batch.state == 'expired')
        .fold<double>(0, (s, r) => s + r.batch.qty);
    final soon = rows
        .where((r) => r.batch.state == 'soon')
        .fold<double>(0, (s, r) => s + r.batch.qty);
    String n(double v) =>
        v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(2);

    Widget body;
    if (linked == false) {
      body = Center(child: Text(t.tr('expiryNeedsCloud')));
    } else if (_products == null) {
      body = Center(
        child:
            _offline
                ? Text(t.tr('expiryOffline'))
                : const CircularProgressIndicator(),
      );
    } else {
      body = ListView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        children: [
          Text(t.tr('expirySubtitle'), style: theme.textTheme.bodyMedium),
          if (_pendingNeedsReview)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(t.tr('expiryPendingReview')),
              ),
            ),
          for (final attempt in _pending)
            Card(
              child: ListTile(
                title: Text(
                  '${attempt.lot} · ${attempt.quantity} · ${attempt.expiresAt}',
                ),
                subtitle: Text(t.tr('expiryPendingReview')),
                trailing: TextButton(
                  onPressed:
                      _receiving ? null : () => _retry(attempt.operationId),
                  child: Text(t.tr('expiryRetrySaved')),
                ),
              ),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text(t.tr('expiryWithin')),
              const SizedBox(width: 12),
              SegmentedButton<int>(
                showSelectedIcon: false,
                segments: [
                  for (final d in const [7, 14, 30, 60])
                    ButtonSegment(
                      value: d,
                      label: Text(
                        t.tr('expiryDays').replaceAll('{count}', '$d'),
                      ),
                    ),
                ],
                selected: {_soon},
                onSelectionChanged: (s) => setState(() => _soon = s.first),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              _Tile(
                t.tr('expiryExpired'),
                n(expired),
                expired > 0 ? theme.colorScheme.error : null,
              ),
              _Tile(
                t.tr('expirySoon').replaceAll('{count}', '$_soon'),
                n(soon),
                soon > 0 ? CaveStatus.warning : null,
              ),
              _Tile(t.tr('expiryTracked'), '$tracked', null),
            ],
          ),
          const SizedBox(height: 16),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Center(
                child: Text(
                  t.tr(tracked > 0 ? 'expiryAllGood' : 'expiryNone'),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            Card(
              child: DataTable(
                columns: [
                  DataColumn(label: Text(t.tr('expiryProduct'))),
                  DataColumn(label: Text(t.tr('expiryLot'))),
                  DataColumn(label: Text(t.tr('expiryQty')), numeric: true),
                  DataColumn(label: Text(t.tr('expiryExpiresOn'))),
                  DataColumn(label: Text(t.tr('expiryStatus'))),
                ],
                rows: [
                  for (final r in rows)
                    DataRow(
                      cells: [
                        DataCell(
                          Text(
                            r.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        DataCell(Text(r.batch.lot.isEmpty ? '—' : r.batch.lot)),
                        DataCell(Text(n(r.batch.qty))),
                        DataCell(Text(r.batch.expiresAt)),
                        DataCell(
                          Text(
                            r.batch.state == 'expired'
                                ? t
                                    .tr('expiryExpiredAgo')
                                    .replaceAll(
                                      '{count}',
                                      '${(r.batch.days ?? 0).abs()}',
                                    )
                                : ((r.batch.days ?? 0) == 0
                                    ? t.tr('expiryToday')
                                    : t
                                        .tr('expiryInDays')
                                        .replaceAll(
                                          '{count}',
                                          '${r.batch.days}',
                                        )),
                            style: TextStyle(
                              color:
                                  r.batch.state == 'expired'
                                      ? theme.colorScheme.error
                                      : CaveStatus.warning,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
        ],
      );
    }
    return AppShell(
      currentRoute: Routes.expiry,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ResponsivePageHeader(
            title: t.tr('expiryTitle'),
            actions: [
              IconButton(
                tooltip: t.tr('refresh'),
                icon: const Icon(Icons.refresh),
                onPressed: _load,
              ),
              FilledButton.icon(
                icon: const Icon(Icons.add),
                label: Text(t.tr('expiryReceive')),
                onPressed:
                    _products == null ||
                            _receiving ||
                            _pendingNeedsReview ||
                            _pending.isNotEmpty
                        ? null
                        : _receive,
              ),
            ],
          ),
          Expanded(child: body),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile(this.label, this.value, this.color);
  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: 200,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: theme.textTheme.bodySmall),
              Text(
                value,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
