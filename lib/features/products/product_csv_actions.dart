import 'package:cave_restaurants/core/utils/catalog_pricing.dart';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/utils/product_csv.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Bulk product CSV import/export/template for the products screen - the
/// desktop counterpart of what mobile and web already offer, and the
/// practical way to load a new shop's whole catalog in one go instead of
/// typing each product by hand.

void _snack(BuildContext context, String message, {bool error = false}) {
  CaveToast.show(context, message, success: !(error));
}

/// Desktop's saveFile only returns a chosen path (it doesn't write the
/// file itself the way mobile/web do) - so this picks the path, then
/// writes the text there.
Future<String?> _saveCsv(String suggestedName, String content) async {
  final path = await FilePicker.platform.saveFile(
    dialogTitle: suggestedName,
    fileName: suggestedName,
    type: FileType.custom,
    allowedExtensions: const ['csv'],
  );
  if (path == null) return null;
  final finalPath = path.toLowerCase().endsWith('.csv') ? path : '$path.csv';
  await File(finalPath).writeAsString(content, encoding: utf8);
  return finalPath;
}

Future<void> downloadProductCsvTemplate(BuildContext context) async {
  final t = AppLocalizations.of(context);
  try {
    final path = await _saveCsv(
      'products_template.csv',
      generateProductCsvTemplate(),
    );
    if (path != null && context.mounted) {
      _snack(context, t.tr('csvSavedTo').replaceAll('{path}', path));
    }
  } catch (e) {
    if (context.mounted) _snack(context, '$e'.contains('CATALOG_CURRENCY') ? t.tr('catalogCurrencyReview') : '$e', error: true);
  }
}

Future<void> exportProductsCsv(BuildContext context, WidgetRef ref) async {
  final t = AppLocalizations.of(context);
  try {
    final service = ref.read(productServiceProvider);
    final products = await service.listProducts(activeOnly: false);
    final categories = await service.listCategories();
    final brands = await service.listBrands();

    final base = (await ref.read(shopServiceProvider).getProfile()).baseCurrency;
    for (final product in products) { await service.assertCatalogPricing(product); }
    final csv = exportProductsToCsv(
      products,
      baseCurrency: base,
      categoryNamesById: {for (final c in categories) c.id: c.name},
      brandNamesById: {for (final b in brands) b.id: b.name},
    );
    final path = await _saveCsv('products.csv', csv);
    if (path != null && context.mounted) {
      _snack(
        context,
        t
            .tr('csvExported')
            .replaceAll('{count}', '${products.length}')
            .replaceAll('{path}', path),
      );
    }
  } catch (e) {
    if (context.mounted) _snack(context, '$e'.contains('CATALOG_CURRENCY') ? t.tr('catalogCurrencyReview') : '$e', error: true);
  }
}

Future<void> importProductsCsv(BuildContext context, WidgetRef ref) async {
  final t = AppLocalizations.of(context);

  final picked = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['csv'],
  );
  final path = picked?.files.firstOrNull?.path;
  if (path == null) return;

  final ProductCsvParseResult parsed;
  try {
    // allowMalformed: a legacy-encoded file still opens (odd characters
    // become replacement marks) instead of refusing outright.
    final content = utf8.decode(
      await File(path).readAsBytes(),
      allowMalformed: true,
    );
    final base = (await ref.read(shopServiceProvider).getProfile()).baseCurrency;
    if (catalogCsvNeedsConfirmation(content)) {
      if (!context.mounted) return;
      final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
        title: Text(t.tr('catalogCsvConfirm')),
        content: Text(t.tr('catalogCsvCurrency').replaceAll('{currency}',base)),
        actions:[TextButton(onPressed:()=>Navigator.pop(context,false),child:Text(t.tr('cancel'))),TextButton(onPressed:()=>Navigator.pop(context,true),child:Text(t.tr('confirm')))],
      ));
      if (confirmed != true) return;
    }
    parsed = parseProductCsv(content, expectedCurrency: base);
  } catch (e) {
    if (context.mounted) _snack(context, '$e'.contains('CATALOG_CURRENCY') ? t.tr('catalogCurrencyReview') : '$e', error: true);
    return;
  }
  if (!context.mounted) return;

  if (parsed.missingColumns.isNotEmpty) {
    _snack(
      context,
      t
          .tr('csvMissingColumns')
          .replaceAll('{columns}', parsed.missingColumns.join(', ')),
      error: true,
    );
    return;
  }
  if (parsed.rows.isEmpty && parsed.errors.isEmpty) {
    _snack(context, t.tr('csvNoRows'), error: true);
    return;
  }

  final confirmed = await showDialog<bool>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          title: Text(t.tr('importProductsCsv')),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t
                      .tr('csvConfirmImport')
                      .replaceAll('{count}', '${parsed.rows.length}'),
                ),
                if (parsed.errors.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    t
                        .tr('csvRowsWithProblems')
                        .replaceAll('{count}', '${parsed.errors.length}'),
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                  const SizedBox(height: 4),
                  ...parsed.errors
                      .take(6)
                      .map(
                        (e) => Text(e, style: const TextStyle(fontSize: 12)),
                      ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(t.tr('cancel')),
            ),
            FilledButton(
              onPressed:
                  parsed.rows.isEmpty ? null : () => Navigator.pop(ctx, true),
              child: Text(t.tr('import')),
            ),
          ],
        ),
  );
  if (confirmed != true || !context.mounted) return;

  // Blocking progress dialog: each product goes through the normal create
  // path (license/plan-limit checks, cloud push), which is not instant for
  // a big file - so show real progress instead of a frozen screen.
  final progress = ValueNotifier<int>(0);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder:
        (ctx) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: Text(t.tr('csvImporting')),
            content: ValueListenableBuilder<int>(
              valueListenable: progress,
              builder:
                  (_, done, __) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LinearProgressIndicator(
                        value:
                            parsed.rows.isEmpty
                                ? null
                                : done / parsed.rows.length,
                      ),
                      const SizedBox(height: 12),
                      Text('$done / ${parsed.rows.length}'),
                    ],
                  ),
            ),
          ),
        ),
  );

  ProductCsvImportSummary? summary;
  Object? failure;
  try {
    summary = await ref
        .read(productServiceProvider)
        .importCsvRows(
          parsed.rows,
          actorId: ref.read(currentUserProvider)?.id,
          onProgress: (done, _) => progress.value = done,
        );
  } catch (e) {
    failure = e;
  }

  if (!context.mounted) return;
  Navigator.of(context).pop(); // progress dialog
  progress.dispose();

  ref.invalidate(productListProvider);
  ref.invalidate(categoryListProvider);
  ref.invalidate(brandListProvider);
  ref.invalidate(cloudSyncPendingCountProvider);

  if (failure != null || summary == null) {
    _snack(context, '${failure ?? 'Import failed'}', error: true);
    return;
  }

  final result = summary;
  final allErrors = [...parsed.errors, ...result.errors];
  await showDialog<void>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          title: Text(t.tr('csvImportDone')),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t
                      .tr('csvImportSummary')
                      .replaceAll('{created}', '${result.created}')
                      .replaceAll('{updated}', '${result.updated}')
                      .replaceAll(
                        '{skipped}',
                        '${result.skipped + parsed.errors.length}',
                      ),
                ),
                if (result.limitReached) ...[
                  const SizedBox(height: 8),
                  Text(
                    t.tr('csvLimitReached'),
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                ],
                if (allErrors.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 140,
                    child: SingleChildScrollView(
                      child: Text(
                        allErrors.join('\n'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t.tr('ok')),
            ),
          ],
        ),
  );
}

/// The CSV entry in the products toolbar - one compact menu rather than
/// three more buttons crowding an already full header.
Widget buildProductCsvMenu(BuildContext context, WidgetRef ref) {
  final t = AppLocalizations.of(context);
  return PopupMenuButton<String>(
    tooltip: t.tr('csvMenu'),
    onSelected: (value) {
      switch (value) {
        case 'import':
          importProductsCsv(context, ref);
        case 'export':
          exportProductsCsv(context, ref);
        case 'template':
          downloadProductCsvTemplate(context);
      }
    },
    itemBuilder:
        (_) => [
          PopupMenuItem(
            value: 'import',
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.upload_file),
              title: Text(t.tr('importProductsCsv')),
            ),
          ),
          PopupMenuItem(
            value: 'export',
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.download),
              title: Text(t.tr('exportProductsCsv')),
            ),
          ),
          PopupMenuItem(
            value: 'template',
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.description_outlined),
              title: Text(t.tr('downloadCsvTemplate')),
            ),
          ),
        ],
    // IgnorePointer so the tap reaches the PopupMenuButton itself, while the
    // button still looks enabled (a null onPressed would render it greyed).
    child: IgnorePointer(
      child: OutlinedButton.icon(
        onPressed: () {},
        icon: const Icon(Icons.table_chart_outlined, size: 16),
        label: Text(t.tr('csvMenu')),
      ),
    ),
  );
}
