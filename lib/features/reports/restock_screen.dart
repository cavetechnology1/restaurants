import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/reports_service.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/core/utils/purchases.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Restock: products that reached their low-stock level and how many to
/// order; the list goes to a supplier on WhatsApp or the clipboard.
class RestockScreen extends ConsumerStatefulWidget {
  const RestockScreen({super.key});

  @override
  ConsumerState<RestockScreen> createState() => _RestockScreenState();
}

class _RestockScreenState extends ConsumerState<RestockScreen> {
  List<RestockRow>? _rows;
  final _qty = <int, int>{};
  final _skip = <int>{};
  bool _trackStock = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await ReportsService().restock();
    final shop = await ref.read(shopServiceProvider).getProfile();
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _trackStock = shop.trackStock;
    });
  }

  String _num(double v) =>
      v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(3);

  Future<String> _listText(AppLocalizations t) async {
    final arabic = t.locale.languageCode == 'ar';
    final shop = await ref.read(shopServiceProvider).getProfile();
    final branch = await ThisBranch.load();
    final title = t
        .tr('restockListTitle')
        .replaceAll('{shop}', shop.localizedName(arabic: arabic))
        .replaceAll(
          '{branch}',
          branch == null ? '' : ' - ${branch.localizedName(arabic: arabic)}',
        );
    final lines = [
      for (final r in _rows ?? const <RestockRow>[])
        if (!_skip.contains(r.productId) &&
            (_qty[r.productId] ?? r.suggested) > 0)
          '- ${r.name}: ${_qty[r.productId] ?? r.suggested}${r.unit != null ? ' ${r.unit}' : ''}',
    ];
    return [title, '', ...lines].join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final rows = _rows;
    return AppShell(
      currentRoute: Routes.restock,
      body:
          rows == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.tr('restockTitle'),
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.bold),
                            ),
                            Text(t.tr('restockSubtitle')),
                          ],
                        ),
                      ),
                      FilledButton.icon(
                        onPressed:
                            rows.isEmpty
                                ? null
                                : () => Navigator.of(context).pushReplacementNamed(
                                  Routes.purchases,
                                  arguments: [
                                    for (final r in rows)
                                      if (!_skip.contains(r.productId) &&
                                          (_qty[r.productId] ?? r.suggested) > 0)
                                        PurchaseItem(
                                          productId: '',
                                          localId: r.productId,
                                          name: r.name,
                                          qty:
                                              (_qty[r.productId] ?? r.suggested)
                                                  .toDouble(),
                                        ),
                                  ],
                                ),
                        icon: const Icon(Icons.local_shipping_outlined, size: 18),
                        label: Text(t.tr('restockCreateOrder')),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF25D366),
                        ),
                        onPressed:
                            rows.isEmpty
                                ? null
                                : () async {
                                  final text = await _listText(t);
                                  await launchUrl(
                                    Uri.https('wa.me', '/', {'text': text}),
                                    mode: LaunchMode.externalApplication,
                                  );
                                },
                        icon: const Icon(Icons.send, size: 18),
                        label: Text(t.tr('restockSendWhatsApp')),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed:
                            rows.isEmpty
                                ? null
                                : () async {
                                  final text = await _listText(t);
                                  await Clipboard.setData(
                                    ClipboardData(text: text),
                                  );
                                  if (!context.mounted) return;
                                  CaveToast.show(context, t.tr('restockCopied'));
                                },
                        icon: const Icon(Icons.copy, size: 18),
                        label: Text(t.tr('restockCopy')),
                      ),
                    ],
                  ),
                  if (!_trackStock) ...[
                    const SizedBox(height: 12),
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.info_outline),
                        title: Text(t.tr('restockTrackingOff')),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (rows.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(40),
                      child: Center(child: Text(t.tr('restockAllGood'))),
                    )
                  else
                    Card(
                      child: DataTable(
                        columns: [
                          const DataColumn(label: SizedBox.shrink()),
                          DataColumn(label: Text(t.tr('restockProduct'))),
                          DataColumn(
                            label: Text(t.tr('restockInStock')),
                            numeric: true,
                          ),
                          DataColumn(
                            label: Text(t.tr('restockAlertAt')),
                            numeric: true,
                          ),
                          DataColumn(
                            label: Text(t.tr('restockToOrder')),
                            numeric: true,
                          ),
                        ],
                        rows: [
                          for (final r in rows)
                            DataRow(
                              cells: [
                                DataCell(
                                  Checkbox(
                                    value: !_skip.contains(r.productId),
                                    onChanged:
                                        (v) => setState(
                                          () =>
                                              v == true
                                                  ? _skip.remove(r.productId)
                                                  : _skip.add(r.productId),
                                        ),
                                  ),
                                ),
                                DataCell(
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(r.name),
                                      if (r.out) ...[
                                        const SizedBox(width: 8),
                                        Chip(
                                          visualDensity: VisualDensity.compact,
                                          label: Text(t.tr('restockOut')),
                                          backgroundColor: Colors.red[100],
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                DataCell(Text(_num(r.stock))),
                                DataCell(Text(_num(r.level))),
                                DataCell(
                                  SizedBox(
                                    width: 72,
                                    child: TextFormField(
                                      initialValue: '${r.suggested}',
                                      textAlign: TextAlign.end,
                                      keyboardType: TextInputType.number,
                                      onChanged:
                                          (v) =>
                                              _qty[r.productId] =
                                                  int.tryParse(v) ?? 0,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                ],
              ),
    );
  }
}
