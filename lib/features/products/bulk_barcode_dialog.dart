import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Shows the bulk barcode assignment dialog.
Future<void> showBulkBarcodeDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _BulkBarcodeDialog(ref: ref),
  );
}

class _BulkBarcodeDialog extends ConsumerStatefulWidget {
  const _BulkBarcodeDialog({required this.ref});
  // ignore: unused_field
  final WidgetRef ref;

  @override
  ConsumerState<_BulkBarcodeDialog> createState() => _BulkBarcodeDialogState();
}

class _BulkBarcodeDialogState extends ConsumerState<_BulkBarcodeDialog> {
  // Products that have no barcode, loaded on init
  List<ProductEntity> _noBarcode = [];
  // In-memory preview: productId → previewed barcode string
  Map<int, String> _preview = {};

  bool _loading = true;
  bool _assigning = false;
  int _progress = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // Weight-based products with no barcode yet: their `barcode` is the PLU
  // the scale is configured with, not something BarcodeGeneratorService
  // (which makes shop-labeled EAN-13/Code128 barcodes) should ever
  // generate - shown separately below as a skipped/needs-attention count.
  int _skippedWeightBased = 0;

  Future<void> _load() async {
    final all =
        await ref.read(productServiceProvider).listProducts(activeOnly: true);
    final eligible = all.where((p) => p.barcode.trim().isEmpty).toList();
    final noBarcode = eligible.where((p) => !p.isWeightBased).toList();
    _skippedWeightBased = eligible.length - noBarcode.length;

    // Build preview barcodes without incrementing the counter
    final service = ref.read(barcodeGeneratorServiceProvider);
    final format = await service.getFormat();
    final prefix = await service.getPrefix();
    int counter = await service.getCounter();

    final preview = <int, String>{};
    for (final p in noBarcode) {
      preview[p.id] = service.buildPreview(format, prefix, counter);
      counter++;
    }

    if (mounted) {
      setState(() {
        _noBarcode = noBarcode;
        _preview = preview;
        _loading = false;
      });
    }
  }

  Future<void> _assignAll() async {
    setState(() {
      _assigning = true;
      _progress = 0;
    });

    final service = ref.read(barcodeGeneratorServiceProvider);
    final productSvc = ref.read(productServiceProvider);

    for (final product in _noBarcode) {
      final code = await service.generateNext();
      await productSvc.update(product.copyWith(barcode: code));
      if (mounted) setState(() => _progress++);
    }

    ref.invalidate(productListProvider);

    if (mounted) {
      final t = AppLocalizations.of(context);
      final count = _noBarcode.length;
      Navigator.pop(context);
      CaveToast.show(context, t.tr('bulkGenerateSuccess').replaceAll('{count}', '$count'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.auto_awesome),
          const SizedBox(width: 8),
          Expanded(child: Text(t.tr('bulkGenerateBarcodes'))),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: _loading
            ? const Center(
                heightFactor: 3,
                child: CircularProgressIndicator(),
              )
            : _noBarcode.isEmpty
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.check_circle_outline,
                      size: 48, color: CaveStatus.success),
                  const SizedBox(height: 12),
                  Text(
                    t.tr('bulkGenerateNoProducts'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  if (_skippedWeightBased > 0) ...[
                    const SizedBox(height: 12),
                    Text(
                      t
                          .tr('bulkGenerateWeightSkipped')
                          .replaceAll('{count}', '$_skippedWeightBased'),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Count badge
                  Chip(
                    avatar: const Icon(Icons.label_outline, size: 16),
                    label: Text(
                      t
                          .tr('bulkGenerateDesc')
                          .replaceAll('{count}', '${_noBarcode.length}'),
                    ),
                    backgroundColor: cs.primaryContainer,
                    labelStyle: TextStyle(color: cs.onPrimaryContainer),
                  ),
                  if (_skippedWeightBased > 0) ...[
                    const SizedBox(height: 6),
                    Text(
                      t
                          .tr('bulkGenerateWeightSkipped')
                          .replaceAll('{count}', '$_skippedWeightBased'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 12),
                  // Preview table
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 320),
                    child: SingleChildScrollView(
                      child: DataTable(
                        columnSpacing: 16,
                        headingRowHeight: 36,
                        dataRowMinHeight: 32,
                        dataRowMaxHeight: 40,
                        columns: [
                          DataColumn(label: Text(t.tr('productName'))),
                          DataColumn(label: Text(t.tr('barcode'))),
                        ],
                        rows: _noBarcode.map((p) {
                          return DataRow(cells: [
                            DataCell(
                              Text(
                                p.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DataCell(
                              Text(
                                _preview[p.id] ?? '—',
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  color: cs.primary,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ]);
                        }).toList(),
                      ),
                    ),
                  ),
                  // Progress bar shown during assignment
                  if (_assigning) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      value: _noBarcode.isEmpty
                          ? 1
                          : _progress / _noBarcode.length,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$_progress / ${_noBarcode.length}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: _assigning ? null : () => Navigator.pop(context),
          child: Text(t.tr('cancel')),
        ),
        if (!_loading && _noBarcode.isNotEmpty)
          FilledButton.icon(
            onPressed: _assigning ? null : _assignAll,
            icon: _assigning
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.auto_awesome, size: 16),
            label: Text(t.tr('bulkGenerateAssign')),
          ),
      ],
    );
  }
}
