import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'settings_shared.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class CurrencyTab extends ConsumerStatefulWidget {
  const CurrencyTab({super.key});

  @override
  ConsumerState<CurrencyTab> createState() => _CurrencyTabState();
}

class _CurrencyTabState extends ConsumerState<CurrencyTab> {
  // A zero or negative rate would make every converted amount in that
  // currency silently show as 0.00 (or flip sign) everywhere - never a
  // legitimate exchange rate, so it falls back to 1.0 exactly like an
  // unparseable value already does.
  double _positiveRate(String text) {
    final parsed = double.tryParse(text);
    return (parsed == null || parsed <= 0) ? 1.0 : parsed;
  }

  Future<void> _deleteCurrency(
    CurrencyEntity currency,
    String baseCurrency,
    AppLocalizations t,
  ) async {
    if (currency.code == baseCurrency) {
      CaveToast.show(context, t.tr('cannotDeleteBaseCurrency'), success: false);
      return;
    }

    final usedByPastOrders = await ref
        .read(currencyServiceProvider)
        .isUsedByPastOrders(currency.code);
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('deleteCurrencyTitle')),
            content: Text(
              (usedByPastOrders
                      ? t.tr('deleteCurrencyWarningUsed')
                      : t.tr('deleteCurrencyWarning'))
                  .replaceAll('{code}', currency.code),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.tr('delete')),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await ref.read(currencyServiceProvider).delete(currency.code);
      ref.invalidate(currencyListProvider);
    } catch (e) {
      // products.currency_code has a foreign key on this table - SQLite
      // refuses the delete rather than leaving a product pointing at a
      // currency that no longer exists. Surface that as a plain message
      // instead of a raw database exception.
      if (!mounted) return;
      final inUse = '$e'.toLowerCase().contains('foreign key');
      CaveToast.show(
        context,
        inUse ? t.tr('currencyInUseCannotDelete') : '${t.tr('error')}: $e',
        success: false,
      );
    }
  }

  /// The preset's rate expressed against this shop's base currency (presets
  /// are quoted per 1 USD), or null if either side has no preset.
  double? _suggestedRate(String code) {
    final base =
        ref.read(shopProfileProvider).valueOrNull?.baseCurrency ?? 'USD';
    final target = currencyPreset(code);
    final basePreset = currencyPreset(base);
    if (target == null || basePreset == null || basePreset.rateToBase == 0) {
      return null;
    }
    final rate = target.rateToBase / basePreset.rateToBase;
    return double.parse(rate.toStringAsPrecision(6));
  }

  void _showAddDialog() {
    final codeCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final nameArCtrl = TextEditingController();
    final symbolCtrl = TextEditingController();
    final rateCtrl = TextEditingController(text: '1.0');
    final decimalPlacesCtrl = TextEditingController(text: '2');
    var symbolPosition = 'before';
    final t = AppLocalizations.of(context);

    showDialog(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setDialogState) => AlertDialog(
                  title: Text(t.tr('addCurrency')),
                  content: SizedBox(
                    width: 360,
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.tr('currencyQuickFill'),
                            style: Theme.of(ctx).textTheme.labelMedium,
                          ),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              for (final p in kCurrencyPresets)
                                ActionChip(
                                  label: Text(p.code),
                                  visualDensity: VisualDensity.compact,
                                  onPressed:
                                      () => setDialogState(() {
                                        codeCtrl.text = p.code;
                                        nameCtrl.text = p.name;
                                        nameArCtrl.text = p.nameAr ?? '';
                                        symbolCtrl.text = p.symbol;
                                        decimalPlacesCtrl.text =
                                            '${p.decimalPlaces}';
                                        symbolPosition = p.symbolPosition;
                                        final rate = _suggestedRate(p.code);
                                        if (rate != null) {
                                          rateCtrl.text = '$rate';
                                        }
                                      }),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: codeCtrl,
                            decoration: InputDecoration(
                              labelText: t.tr('currencyCode'),
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: nameCtrl,
                            decoration: InputDecoration(
                              labelText: t.tr('currencyName'),
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: nameArCtrl,
                            decoration: InputDecoration(
                              labelText: t.tr('currencyNameAr'),
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: symbolCtrl,
                            decoration: InputDecoration(
                              labelText: t.tr('currencySymbol'),
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: rateCtrl,
                            decoration: InputDecoration(
                              labelText: t.tr('rateToBase'),
                            ),
                            keyboardType: TextInputType.number,
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: decimalPlacesCtrl,
                            decoration: InputDecoration(
                              labelText: t.tr('decimalPlaces'),
                            ),
                            keyboardType: TextInputType.number,
                          ),
                          const SizedBox(height: 8),
                          DropdownButtonFormField<String>(
                            key: ValueKey(symbolPosition),
                            initialValue: symbolPosition,
                            decoration: InputDecoration(
                              labelText: t.tr('symbolPosition'),
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 'before',
                                child: Text(t.tr('symbolBeforeAmount')),
                              ),
                              DropdownMenuItem(
                                value: 'after',
                                child: Text(t.tr('symbolAfterAmount')),
                              ),
                            ],
                            onChanged:
                                (v) => setDialogState(
                                  () => symbolPosition = v ?? 'before',
                                ),
                          ),
                          _FormatPreview(
                            symbol: symbolCtrl,
                            decimals: decimalPlacesCtrl,
                            position: symbolPosition,
                          ),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(t.tr('cancel')),
                    ),
                    FilledButton(
                      onPressed: () async {
                        final c = CurrencyEntity(
                          code: codeCtrl.text.trim().toUpperCase(),
                          name: nameCtrl.text.trim(),
                          nameAr:
                              nameArCtrl.text.trim().isEmpty
                                  ? null
                                  : nameArCtrl.text.trim(),
                          symbol: symbolCtrl.text.trim(),
                          rateToBase: _positiveRate(rateCtrl.text),
                          decimalPlaces:
                              int.tryParse(decimalPlacesCtrl.text) ?? 2,
                          symbolPosition: symbolPosition,
                          syncStatus: 'pending',
                        );
                        await ref.read(currencyServiceProvider).upsert(c);
                        ref.invalidate(currencyListProvider);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      child: Text(t.tr('save')),
                    ),
                  ],
                ),
          ),
    );
  }

  void _showEditDialog(CurrencyEntity currency) {
    final nameCtrl = TextEditingController(text: currency.name);
    final nameArCtrl = TextEditingController(text: currency.nameAr ?? '');
    final symbolCtrl = TextEditingController(text: currency.symbol);
    final rateCtrl = TextEditingController(
      text: currency.rateToBase.toString(),
    );
    final decimalPlacesCtrl = TextEditingController(
      text: '${currency.decimalPlaces}',
    );
    var symbolPosition = currency.symbolPosition;
    final t = AppLocalizations.of(context);

    showDialog(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setDialogState) => AlertDialog(
                  title: Text(t.tr('editCurrency')),
                  content: SizedBox(
                    width: 360,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextField(
                          readOnly: true,
                          controller: TextEditingController(
                            text: currency.code,
                          ),
                          decoration: InputDecoration(
                            labelText: t.tr('currencyCode'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: nameCtrl,
                          decoration: InputDecoration(
                            labelText: t.tr('currencyName'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: nameArCtrl,
                          decoration: InputDecoration(
                            labelText: t.tr('currencyNameAr'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: symbolCtrl,
                          decoration: InputDecoration(
                            labelText: t.tr('currencySymbol'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: rateCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: t.tr('rateToBase'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: decimalPlacesCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: t.tr('decimalPlaces'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          key: ValueKey(symbolPosition),
                          initialValue: symbolPosition,
                          decoration: InputDecoration(
                            labelText: t.tr('symbolPosition'),
                          ),
                          items: [
                            DropdownMenuItem(
                              value: 'before',
                              child: Text(t.tr('symbolBeforeAmount')),
                            ),
                            DropdownMenuItem(
                              value: 'after',
                              child: Text(t.tr('symbolAfterAmount')),
                            ),
                          ],
                          onChanged:
                              (v) => setDialogState(
                                () => symbolPosition = v ?? 'before',
                              ),
                        ),
                        _FormatPreview(
                          symbol: symbolCtrl,
                          decimals: decimalPlacesCtrl,
                          position: symbolPosition,
                        ),
                        if (currencyPreset(currency.code) case final preset?)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              icon: const Icon(Icons.auto_fix_high, size: 18),
                              label: Text(t.tr('currencyUseStandardFormat')),
                              onPressed:
                                  () => setDialogState(() {
                                    symbolCtrl.text = preset.symbol;
                                    decimalPlacesCtrl.text =
                                        '${preset.decimalPlaces}';
                                    symbolPosition = preset.symbolPosition;
                                  }),
                            ),
                          ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(t.tr('cancel')),
                    ),
                    FilledButton(
                      onPressed: () async {
                        final updated = CurrencyEntity(
                          code: currency.code,
                          name: nameCtrl.text.trim(),
                          nameAr:
                              nameArCtrl.text.trim().isEmpty
                                  ? null
                                  : nameArCtrl.text.trim(),
                          symbol: symbolCtrl.text.trim(),
                          rateToBase: _positiveRate(rateCtrl.text),
                          decimalPlaces:
                              int.tryParse(decimalPlacesCtrl.text) ?? 2,
                          symbolPosition: symbolPosition,
                          isBase: currency.isBase,
                          syncStatus: 'pending',
                        );
                        await ref.read(currencyServiceProvider).upsert(updated);
                        ref.invalidate(currencyListProvider);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      child: Text(t.tr('save')),
                    ),
                  ],
                ),
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currenciesAsync = ref.watch(currencyListProvider);
    final shopAsync = ref.watch(shopProfileProvider);
    final t = AppLocalizations.of(context);

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null,
        onPressed: _showAddDialog,
        icon: const Icon(Icons.add),
        label: Text(t.tr('addCurrency')),
      ),
      body: currenciesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error:
            (e, _) => CaveEmptyState(
              icon: Icons.error_outline,
              title: '${t.tr('error')}: $e',
            ),
        data: (currencies) {
          if (currencies.isEmpty) {
            return CaveEmptyState(
              icon: Icons.inbox_outlined,
              title: t.tr('noCurrencies'),
            );
          }
          final baseCurrency = shopAsync.valueOrNull?.baseCurrency ?? 'USD';

          return ListView(
            padding: kSettingsPagePadding,
            children: [
              SettingsSectionCard(
                title: t.tr('baseCurrency'),
                child: DropdownButtonFormField<String>(
                  initialValue: baseCurrency,
                  decoration: InputDecoration(labelText: t.tr('baseCurrency')),
                  items:
                      currencies
                          .map(
                            (c) => DropdownMenuItem(
                              value: c.code,
                              child: Text('${c.code} (${c.symbol})'),
                            ),
                          )
                          .toList(),
                  onChanged: (v) async {
                    if (v == null || v == baseCurrency) return;
                    // Every stored price/total in this app is a bare
                    // number understood to be "in the base currency" -
                    // products, order totals, due amounts, none of them
                    // get retroactively converted when this changes. A
                    // shop with existing data switching base currency
                    // would silently misprice every product and
                    // misreport every past sale from that moment on, so
                    // this needs an explicit, informed confirmation
                    // rather than a plain dropdown pick.
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder:
                          (ctx) => AlertDialog(
                            title: Text(t.tr('changeBaseCurrencyTitle')),
                            content: Text(
                              t
                                  .tr('changeBaseCurrencyWarning')
                                  .replaceAll('{from}', baseCurrency)
                                  .replaceAll('{to}', v),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: Text(t.tr('cancel')),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor:
                                      Theme.of(context).colorScheme.error,
                                ),
                                onPressed: () => Navigator.pop(ctx, true),
                                child: Text(t.tr('changeBaseCurrencyConfirm')),
                              ),
                            ],
                          ),
                    );
                    if (confirmed != true) return;
                    final currentProfile =
                        await ref.read(shopServiceProvider).getProfile();
                    try {
                      await ref.read(shopServiceProvider).updateProfile(currentProfile.copyWith(baseCurrency: v));
                    } on StateError {
                      if (!context.mounted) return;
                      CaveToast.show(context, t.tr('catalogCurrencyReview'), success: false);
                      return;
                    }
                    ref.invalidate(shopProfileProvider);
                    ref.invalidate(whishSettingsProvider);
                    ref.invalidate(posDisplayCurrencyProvider);
                  },
                ),
              ),
              kSettingsSectionGap,
              ...currencies.map((c) {
                return Card(
                  child: ListTile(
                    leading: CircleAvatar(child: Text(c.symbol)),
                    title: Text('${c.code} – ${c.name}'),
                    subtitle: Text(
                      '${t.tr('rateToBaseLabel')}: ${c.rateToBase}   •   '
                      '${t.tr('currencyPreview')}: ${formatMoney(1234567.5, c)}',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.edit),
                          tooltip: t.tr('edit'),
                          onPressed: () => _showEditDialog(c),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete),
                          onPressed: () => _deleteCurrency(c, baseCurrency, t),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          );
        },
      ),
    );
  }
}

/// Live sample of how amounts will look with the settings being edited.
class _FormatPreview extends StatelessWidget {
  const _FormatPreview({
    required this.symbol,
    required this.decimals,
    required this.position,
  });

  final TextEditingController symbol;
  final TextEditingController decimals;
  final String position;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([symbol, decimals]),
      builder: (context, _) {
        final sample = CurrencyEntity(
          code: '',
          name: '',
          symbol: symbol.text.trim(),
          rateToBase: 1,
          decimalPlaces: int.tryParse(decimals.text) ?? 2,
          symbolPosition: position,
        );
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            '${t.tr('currencyPreview')}: ${formatMoney(1234567.5, sample)}',
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        );
      },
    );
  }
}
