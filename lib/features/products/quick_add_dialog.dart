import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/utils/quick_import.dart';
import 'package:cave_restaurants/features/shared/cloud_error.dart';

/// Quick add: paste a list (works offline) or read a photo of the menu
/// (needs the internet and a connected online shop), check the products
/// found, and add them all - same rules as the web and mobile apps.
Future<bool> showQuickAddDialog(BuildContext context, WidgetRef ref) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _QuickAddDialog(),
    ) ??
    false;

class _QuickAddDialog extends ConsumerStatefulWidget {
  const _QuickAddDialog();

  @override
  ConsumerState<_QuickAddDialog> createState() => _QuickAddDialogState();
}

class _QuickAddDialogState extends ConsumerState<_QuickAddDialog> {
  final _text = TextEditingController();
  List<QuickImportRow>? _rows;
  bool _reading = false;
  int? _saving;
  String? _error;
  String? _result;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<String> _currency() async =>
      (await ref.read(shopProfileProvider.future)).baseCurrency;

  Future<void> _review(String source) async {
    final t = AppLocalizations.of(context);
    final rows = QuickImport.parseList(
      source,
      defaultCurrency: await _currency(),
    );
    setState(() {
      _error = rows.isEmpty ? t.tr('quickAddNothingFound') : null;
      _rows = rows.isEmpty ? null : rows;
    });
  }

  Future<void> _photo() async {
    final t = AppLocalizations.of(context);
    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = picked?.files.single.path;
    if (path == null) return;
    setState(() {
      _reading = true;
      _error = null;
    });
    try {
      final text = await ref
          .read(cloudSyncServiceProvider)
          .readMenuPhoto(await File(path).readAsBytes());
      _text.text = text;
      await _review(text);
    } catch (e) {
      if (mounted) {
        setState(
          () =>
              _error =
                  '$e'.contains('NETWORK_UNAVAILABLE') ||
                          '$e'.contains('SocketException')
                      ? cloudErrorText(t, e)
                      : t.tr('quickAddPhotoFailed'),
        );
      }
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  List<QuickImportRow> get _selected =>
      (_rows ?? const [])
          .where(
            (r) =>
                !r.currencyConflict &&
                r.include &&
                r.name.trim().isNotEmpty &&
                r.price > 0,
          )
          .toList();

  Future<void> _save() async {
    final t = AppLocalizations.of(context);
    final service = ref.read(productServiceProvider);
    final toAdd = _selected;
    setState(() => _saving = 0);
    final categoryIds = {
      for (final c in await service.listCategories())
        c.name.trim().toLowerCase(): c.id,
    };
    var created = 0;
    var limitReached = false;
    for (var i = 0; i < toAdd.length; i++) {
      final row = toAdd[i];
      int? categoryId;
      final cat = row.category.trim();
      if (cat.isNotEmpty) {
        categoryId =
            categoryIds[cat.toLowerCase()] ??= await service.createCategory(
              cat,
            );
      }
      final result = await service.create(
        ProductEntity(
          id: 0,
          name: row.name.trim(),
          sku: '',
          barcode: '',
          costPrice: 0,
          sellPrice: row.price,
          stockQty: 0,
          lowStockThreshold: 5,
          currencyCode: row.currency,
          categoryId: categoryId,
        ),
        actorId: ref.read(currentUserProvider)?.id,
      );
      if (result.limitReached) {
        limitReached = true;
        break;
      }
      created++;
      if (mounted) setState(() => _saving = i + 1);
    }
    ref.invalidate(productListProvider);
    ref.invalidate(categoryListProvider);
    if (!mounted) return;
    setState(() {
      _saving = null;
      _result = [
        t.tr('quickAddAdded').replaceAll('{count}', '$created'),
        if (limitReached) t.tr('quickAddLimit'),
      ].join('\n\n');
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final linked =
        (ref.watch(cloudSyncLinkedShopIdProvider).valueOrNull ?? '').isNotEmpty;
    final online = ref.watch(isOnlineProvider).valueOrNull ?? false;
    final rows = _rows;

    Widget body;
    List<Widget> actions;
    if (_result != null) {
      body = Text(_result!);
      actions = [
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.tr('close')),
        ),
      ];
    } else if (rows == null) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t.tr('quickAddPasteHint'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _text,
            minLines: 10,
            maxLines: 16,
            decoration: InputDecoration(
              hintText: t.tr('quickAddPlaceholder'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: linked && online && !_reading ? _photo : null,
                icon:
                    _reading
                        ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                        : const Icon(Icons.photo_camera, size: 18),
                label: Text(
                  t.tr(_reading ? 'quickAddReading' : 'quickAddFromPhoto'),
                ),
              ),
              const SizedBox(width: 8),
              if (!linked || !online)
                Expanded(
                  child: Text(
                    t.tr('quickAddPhotoNeedsOnline'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      );
      actions = [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(t.tr('cancel')),
        ),
        FilledButton(
          onPressed: () => _review(_text.text),
          child: Text(t.tr('quickAddFind')),
        ),
      ];
    } else {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t.tr('quickAddReviewHint').replaceAll('{count}', '${rows.length}'),
          ),
          const SizedBox(height: 8),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final r = rows[i];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Checkbox(
                        value: r.include,
                        onChanged:
                            r.currencyConflict
                                ? null
                                : (v) => setState(() => r.include = v ?? false),
                      ),
                      Expanded(
                        flex: 3,
                        child: TextFormField(
                          initialValue: r.name,
                          decoration: InputDecoration(
                            labelText: t.tr('quickAddName'),
                            isDense: true,
                          ),
                          onChanged: (v) => r.name = v,
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 110,
                        child: TextFormField(
                          initialValue:
                              r.price == r.price.roundToDouble()
                                  ? r.price.toStringAsFixed(0)
                                  : '${r.price}',
                          textDirection: TextDirection.ltr,
                          decoration: InputDecoration(
                            labelText: t.tr('quickAddPrice'),
                            isDense: true,
                          ),
                          onChanged:
                              (v) => setState(
                                () => r.price = double.tryParse(v) ?? 0,
                              ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: t.tr('catalogCurrencyReview'),
                        child: Text(
                          r.currencyConflict ? '⚠ ${r.currency}' : r.currency,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextFormField(
                          initialValue: r.category,
                          decoration: InputDecoration(
                            labelText: t.tr('quickAddCategory'),
                            isDense: true,
                          ),
                          onChanged: (v) => r.category = v,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          if (_saving != null) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: _saving! / (_selected.isEmpty ? 1 : _selected.length),
            ),
          ],
        ],
      );
      actions = [
        TextButton(
          onPressed:
              _saving != null ? null : () => setState(() => _rows = null),
          child: Text(t.tr('back')),
        ),
        FilledButton(
          onPressed: _saving != null || _selected.isEmpty ? null : _save,
          child: Text(
            t.tr('quickAddAdd').replaceAll('{count}', '${_selected.length}'),
          ),
        ),
      ];
    }

    return AlertDialog(
      title: Text(t.tr('quickAddTitle')),
      content: SizedBox(width: 760, child: body),
      actions: actions,
    );
  }
}
