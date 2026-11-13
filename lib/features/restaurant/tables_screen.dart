import 'dart:async';

import 'package:flutter/material.dart';
import 'package:cave_restaurants/features/shared/premium_feature.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/core/services/online_order_cart.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/core/services/kitchen_tickets.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Tables (restaurants): every table with its open bill. Tap a table to
/// add to its bill at the till. Orders customers sent from a table's QR
/// code (online) are listed too: add them to the table's bill and the
/// kitchen ticket prints. Bills are kept on this computer, so this works
/// offline; QR orders need internet.
class TablesScreen extends ConsumerStatefulWidget {
  const TablesScreen({super.key});

  @override
  ConsumerState<TablesScreen> createState() => _TablesScreenState();
}

class _TablesScreenState extends ConsumerState<TablesScreen> {
  final _svc = TableTabService();
  List<String>? _tables;
  Map<String, TableTabSummary> _open = const {};
  List<TableOrder> _qrOrders = const [];
  bool _qrLoading = false;
  String? _busyOrder;
  final _localCtrl = TextEditingController();
  Timer? _timer;
  bool? _wasVisible;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && TickerMode.valuesOf(context).enabled) _loadQr();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (_wasVisible == false && visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && TickerMode.valuesOf(context).enabled) {
          _load();
          _loadQr();
        }
      });
    }
    _wasVisible = visible;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _localCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final tables = await RestaurantSettings.tables();
    final open = await _svc.openTabs();
    if (!mounted) return;
    setState(() {
      _tables = tables;
      _open = open;
    });
    _loadQr();
  }

  Future<void> _loadQr() async {
    final cloud = ref.read(cloudSyncServiceProvider);
    if (!await cloud.isSyncEnabled()) return;
    if (mounted) setState(() => _qrLoading = true);
    try {
      final orders = await cloud.fetchTableOrders();
      if (mounted) setState(() => _qrOrders = orders);
    } catch (_) {
      // offline: keep what we had
    } finally {
      if (mounted) setState(() => _qrLoading = false);
    }
  }

  void _openTable(String table) {
    if (!ref.read(premiumFeatureAvailableProvider('TABLE_ORDERING')) &&
        !_open.containsKey(table)) {
      return;
    }
    Navigator.pushReplacementNamed(context, Routes.pos, arguments: table);
  }

  Future<bool> _printTicket(
    String title,
    List<KitchenLine> lines,
    String? note,
  ) async {
    final rtl = AppLocalizations.of(context).locale.languageCode == 'ar';
    return KitchenTickets(
      ref.read(printServiceProvider),
      ref.read(preferencesServiceProvider),
    ).printAll(
      title: title,
      lines: lines,
      note: note,
      rtl: rtl,
      preferredPrinterName: ref.read(preferredPrinterNameProvider).valueOrNull,
    );
  }

  /// A QR order goes on the table's bill (paid at the till with the rest)
  /// and its kitchen ticket prints; the online order is closed.
  Future<void> _addToBill(TableOrder order) async {
    // Synchronous guard also covers a second click before Flutter rebuilds.
    if (_busyOrder != null) return;
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busyOrder = order.id);
    try {
      final cloud = ref.read(cloudSyncServiceProvider);
      final add = await resolveOnlineOrderCart(
        order,
        cloud.localProductForCloudId,
      );
      final lines = [
        for (var index = 0; index < add.length; index++)
          KitchenLine(
            add[index].qty,
            order.items[index].name,
            note: add[index].note,
            productId: add[index].product.id,
          ),
      ];
      await _svc.addSentLines(order.table, add);
      await _printTicket(
        '${t.tr('tableLabel')} ${order.table} · QR',
        lines,
        order.note,
      );
      await cloud.setOrderFulfillment(
        order.id,
        'cancelled',
        reason: 'added_to_till_bill',
      );
      await _load();
    } on MissingOnlineOrderProducts catch (error) {
      CaveToast.showOn(
        messenger,
        t
            .tr('tablesMissingProducts')
            .replaceAll('{names}', error.names.join(', ')),
      );
    } catch (_) {
      CaveToast.showOn(messenger, t.tr('tablesQrFailed'));
    } finally {
      if (mounted) setState(() => _busyOrder = null);
    }
  }

  String _ago(DateTime? d, AppLocalizations t) {
    if (d == null) return '';
    final m = DateTime.now().difference(d).inMinutes;
    return t.tr('tablesMinutes').replaceAll('{n}', '${m < 0 ? 0 : m}');
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final money = ref.watch(moneyFormatterProvider);
    final tables = _tables;
    final cs = Theme.of(context).colorScheme;
    final unlocked = ref.watch(
      premiumFeatureAvailableProvider('TABLE_ORDERING'),
    );
    if (_tables != null && !unlocked && _open.isEmpty) {
      return const AppShell(
        currentRoute: Routes.tables,
        body: PremiumFeature(
          feature: 'TABLE_ORDERING',
          child: SizedBox.shrink(),
        ),
      );
    }
    // Bills on tables no longer in the list still show.
    final all = [
      if (unlocked) ...?tables,
      for (final k in _open.keys)
        if (!unlocked || !(tables ?? const []).contains(k)) k,
    ];
    return AppShell(
      currentRoute: Routes.tables,
      body:
          tables == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          t.tr('tablesTitle'),
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      ),
                      IconButton(
                        tooltip: t.tr('refresh'),
                        onPressed: _load,
                        icon: const Icon(Icons.refresh),
                      ),
                    ],
                  ),
                  Text(t.tr('tablesSubtitle')),
                  const SizedBox(height: 16),
                  // Off the plan: open bills can still be closed.
                  if (!(ref.watch(restaurantPlanProvider).valueOrNull ?? true))
                    Card(
                      color: cs.secondaryContainer,
                      child: ListTile(
                        leading: const Icon(Icons.lock_outline),
                        title: Text(t.tr('restaurantLocked')),
                      ),
                    ),
                  if (_qrOrders.isNotEmpty || _qrLoading) ...[
                    Text(
                      t.tr('tablesQrOrders'),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_qrLoading && _qrOrders.isEmpty)
                      const LinearProgressIndicator(),
                    for (final o in _qrOrders)
                      Card(
                        color: cs.tertiaryContainer.withValues(alpha: 0.35),
                        child: ListTile(
                          leading: CircleAvatar(child: Text(o.table)),
                          title: Text(
                            o.items
                                .map(
                                  (i) =>
                                      '${i.qty == i.qty.roundToDouble() ? i.qty.toInt() : i.qty}× ${i.name}',
                                )
                                .join(', '),
                          ),
                          subtitle: Text(
                            [
                              '${t.tr('tableLabel')} ${o.table}',
                              _ago(o.createdAt, t),
                              if (o.note != null && o.note!.isNotEmpty) o.note!,
                            ].join(' · '),
                          ),
                          trailing: FilledButton.icon(
                            onPressed:
                                _busyOrder != null || !unlocked
                                    ? null
                                    : () => _addToBill(o),
                            icon: const Icon(Icons.restaurant, size: 18),
                            label: Text(t.tr('tablesAddToBill')),
                          ),
                        ),
                      ),
                    const SizedBox(height: 16),
                  ],
                  if (all.isEmpty &&
                      (ref.watch(restaurantPlanProvider).valueOrNull ?? false))
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(t.tr('tablesNone')),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                SizedBox(
                                  width: 220,
                                  child: TextField(
                                    controller: _localCtrl,
                                    decoration: InputDecoration(
                                      labelText: t.tr('tablesLocalLabel'),
                                      hintText: '1-12',
                                      border: const OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                FilledButton(
                                  onPressed: () async {
                                    final list = expandTableRange(
                                      _localCtrl.text,
                                    );
                                    if (list.isEmpty) return;
                                    await RestaurantSettings.saveLocal(list);
                                    ref.invalidate(restaurantModeProvider);
                                    await _load();
                                  },
                                  child: Text(t.tr('save')),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final table in all)
                          () {
                            final tab = _open[table];
                            final busy = tab != null;
                            return SizedBox(
                              width: 150,
                              height: 120,
                              child: Material(
                                // A table with an open bill stands out.
                                color:
                                    busy ? cs.primary : cs.surfaceContainerHigh,
                                borderRadius: BorderRadius.circular(16),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(16),
                                  onTap: () => _openTable(table),
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: DefaultTextStyle.merge(
                                      style: TextStyle(
                                        color:
                                            busy ? cs.onPrimary : cs.onSurface,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            table,
                                            style: const TextStyle(
                                              fontSize: 22,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                          const Spacer(),
                                          if (busy) ...[
                                            Text(
                                              money(tab.total),
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            Text(_ago(tab.openedAt, t)),
                                          ] else
                                            Text(t.tr('tablesFree')),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }(),
                      ],
                    ),
                ],
              ),
    );
  }
}
