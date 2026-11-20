import '../../core/database/app_database.dart';
import '../../core/services/restaurant_table_status.dart';
import 'table_status_dialog.dart';
import 'table_visit_dialog.dart';
import '../../core/services/restaurant_floor_service.dart';

import 'dart:async';

import 'package:cave_restaurants/core/auth/permissions.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';
import 'package:cave_restaurants/features/restaurant/table_floor_plan.dart';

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
  Map<String, TablePosition> _positions = {};
  Map<String, TableTabSummary> _open = const {};
  Map<String, RestaurantTableStatus> _statuses = const {};
  Map<String, TableVisit> _visits = const {};
  bool _visitsFailed = false;
  bool _setupBusy = false;
  String? _setupError;
  Object? _statusActor;
  bool _statusFailed = false;
  int _loadGeneration = 0;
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
      if (mounted && TickerMode.valuesOf(context).enabled) _load();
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
    final generation = ++_loadGeneration;
    final actor = ref.read(currentUserProvider);
    final tables = await RestaurantSettings.tables();
    final open = await _svc.openTabs();
    final positions = await RestaurantFloorPlan.load();
    Map<String, RestaurantTableStatus> statuses = const {};
    Map<String, TableVisit> visits = const {};
    var failed = false;
    var visitsFailed = false;
    bool valid() =>
        mounted &&
        generation == _loadGeneration &&
        identical(actor, ref.read(currentUserProvider));
    if (actor != null && roleCan(actor.role, Permission.sell)) {
      try {
        statuses = await RestaurantTableStatusStore(
          AppDatabase.instance.db,
          authorize: valid,
        ).read(actorId: actor.id, tables: {...tables, ...open.keys});
      } catch (_) {
        failed = true;
      }
      try {
        visits = await RestaurantFloorService(
          AppDatabase.instance.db,
          authorize: valid,
        ).read(actorId: actor.id, tables: {...tables, ...open.keys});
      } catch (_) {
        visitsFailed = true;
      }
    }
    if (!valid()) return;
    setState(() {
      _tables = tables;
      _open = open;
      _positions = positions;
      _statuses = statuses;
      _statusActor = actor;
      _statusFailed = failed;
      _visits = visits;
      _visitsFailed = visitsFailed;
    });
    _loadQr();
  }

  String _statusText(String table, bool ar) {
    if (!identical(_statusActor, ref.read(currentUserProvider)) ||
        _statusFailed) {
      return ar
          ? 'حالة الخدمة غير معروفة · حدّث'
          : 'Service status unknown · refresh';
    }
    final s = _statuses[table];
    final parts = <String>[
      _open.containsKey(table)
          ? (ar ? 'فاتورة مفتوحة' : 'Open bill')
          : (ar ? 'لا توجد فاتورة مفتوحة' : 'No open bill'),
      if ((s?.queued ?? 0) > 0)
        ar ? 'انتظار ${s!.queued}' : 'Queued ${s!.queued}',
      if ((s?.preparing ?? 0) > 0)
        ar ? 'تحضير ${s!.preparing}' : 'Preparing ${s!.preparing}',
      if ((s?.ready ?? 0) > 0) ar ? 'جاهزة ${s!.ready}' : 'Ready ${s!.ready}',
      if (s?.waiterAttention ?? false)
        ar ? 'انتباه النادل · موظف' : 'Waiter attention · staff',
      if (s?.billRequested ?? false)
        ar ? 'طلب الفاتورة · موظف' : 'Bill requested · staff',
    ];
    return parts.join(' · ');
  }

  Future<void> _reviewStatus(String table) async {
    final actor = ref.read(currentUserProvider);
    if (actor == null ||
        !roleCan(actor.role, Permission.sell) ||
        !identical(actor, _statusActor) ||
        _statusFailed) {
      return;
    }
    final s = _statuses[table] ?? const RestaurantTableStatus();
    bool valid() => mounted && identical(actor, ref.read(currentUserProvider));
    var dialogActive = true;
    await showDialog<bool>(
      context: context,
      builder:
          (_) => TableStatusDialog(
            actor: actor,
            table: table,
            status: s,
            store: RestaurantTableStatusStore(
              AppDatabase.instance.db,
              authorize: () => dialogActive && valid(),
            ),
            arabic: AppLocalizations.of(context).locale.languageCode == 'ar',
          ),
    );
    dialogActive = false;
    if (valid()) await _load();
  }

  Future<void> _reviewVisit(String table) async {
    final actor = ref.read(currentUserProvider);
    if (actor == null ||
        !roleCan(actor.role, Permission.sell) ||
        !identical(actor, _statusActor) ||
        _visitsFailed) {
      return;
    }
    bool valid() => mounted && identical(actor, ref.read(currentUserProvider));
    var active = true;
    final open = await showDialog<bool>(
      context: context,
      builder:
          (_) => TableVisitDialog(
            actor: actor,
            table: table,
            visit: _visits[table] ?? const TableVisit(),
            hasBill: _open.containsKey(table),
            capacity: _positions[table]?.seats ?? 0,
            store: RestaurantFloorService(
              AppDatabase.instance.db,
              authorize: () => active && valid(),
            ),
            arabic: AppLocalizations.of(context).locale.languageCode == 'ar',
          ),
    );
    active = false;
    if (!valid()) return;
    await _load();
    if (open == true && valid()) _openTable(table);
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

  Future<void> _createTables() async {
    final actor = ref.read(currentUserProvider);
    if (_setupBusy ||
        actor == null ||
        !roleCan(actor.role, Permission.manageShopSettings)) {
      return;
    }
    final names = expandTableRange(_localCtrl.text);
    final ar = AppLocalizations.of(context).locale.languageCode == 'ar';
    if (names.isEmpty) {
      setState(
        () =>
            _setupError =
                ar
                    ? 'أدخل اسماً أو نطاقاً صالحاً حتى ٢٠٠ طاولة.'
                    : 'Enter a valid name or range, up to 200 tables.',
      );
      return;
    }
    final expectedNames = List<String>.of(_tables ?? const []);
    final expectedPositions = Map<String, TablePosition>.of(_positions);
    setState(() {
      _setupBusy = true;
      _setupError = null;
    });
    try {
      await RestaurantFloorService(
        AppDatabase.instance.db,
        authorize:
            () => mounted && identical(actor, ref.read(currentUserProvider)),
      ).saveConfiguration(
        actorId: actor.id,
        tables: names,
        expectedTables: expectedNames,
        positions: expectedPositions,
        expectedPositions: expectedPositions,
      );
      if (!mounted || !identical(actor, ref.read(currentUserProvider))) return;
      ref.invalidate(restaurantModeProvider);
      await _load();
    } catch (_) {
      if (mounted && identical(actor, ref.read(currentUserProvider))) {
        setState(
          () =>
              _setupError =
                  ar
                      ? 'تعذّر تأكيد حفظ الطاولات. حدّث وراجع ثم أعد المحاولة.'
                      : 'Could not confirm the tables were saved. Refresh, review and retry.',
        );
      }
    } finally {
      if (mounted) setState(() => _setupBusy = false);
    }
  }

  void _openTable(String table) {
    if (!ref.read(premiumFeatureAvailableProvider('TABLE_ORDERING')) &&
        !_open.containsKey(table)) {
      return;
    }
    if (!_open.containsKey(table)) {
      if (_visitsFailed ||
          !identical(_statusActor, ref.read(currentUserProvider))) {
        return;
      }
      final kind = _visits[table]?.kind;
      if (kind == TableVisitKind.reserved || kind == TableVisitKind.cleaning) {
        _reviewVisit(table);
        return;
      }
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
    final layoutActor = ref.watch(currentUserProvider);
    final canEditLayout = roleCan(
      ref.watch(currentUserProvider)?.role,
      Permission.manageShopSettings,
    );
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
                  if (_visitsFailed)
                    TextButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh),
                      label: Text(
                        t.locale.languageCode == 'ar'
                            ? 'إتاحة الطاولات غير معروفة · حدّث قبل فتح طاولة جديدة'
                            : 'Table availability unknown · refresh before opening a new table',
                      ),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    t.locale.languageCode == 'ar'
                        ? 'الألوان: طلب موظف، أو تذكرة جاهزة. حالات المطبخ تخص الجلسة الحالية فقط. الطلبات المدفوعة السابقة تُراجع في لوحة المطبخ.'
                        : 'Colors highlight staff attention or ready tickets. Kitchen counts belong only to the current bill session. Earlier paid orders remain separate in the kitchen board.',
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed:
                          () => Navigator.pushNamed(context, Routes.kitchen),
                      icon: const Icon(Icons.soup_kitchen_outlined),
                      label: Text(
                        t.locale.languageCode == 'ar'
                            ? 'لوحة المطبخ والطلبات السابقة'
                            : 'Kitchen board and earlier orders',
                      ),
                    ),
                  ),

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
                      canEditLayout &&
                      (ref.watch(restaurantPlanProvider).valueOrNull ?? false))
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(t.tr('tablesNone')),
                            if (_setupBusy) const LinearProgressIndicator(),
                            if (_setupError != null)
                              Text(
                                _setupError!,
                                style: TextStyle(color: cs.error),
                              ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                SizedBox(
                                  width: 220,
                                  child: TextField(
                                    controller: _localCtrl,
                                    enabled: !_setupBusy,
                                    decoration: InputDecoration(
                                      labelText: t.tr('tablesLocalLabel'),
                                      hintText: '1-12',
                                      border: const OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                FilledButton(
                                  onPressed: _setupBusy ? null : _createTables,
                                  child: Text(t.tr('save')),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    TableFloorPlan(
                      tables: all,
                      interactive: true,
                      editorSession: ref.watch(currentUserProvider),
                      visits:
                          identical(
                                    _statusActor,
                                    ref.watch(currentUserProvider),
                                  ) &&
                                  !_visitsFailed
                              ? _visits
                              : const {},
                      visitsKnown:
                          identical(
                            _statusActor,
                            ref.watch(currentUserProvider),
                          ) &&
                          !_visitsFailed,
                      onVisit:
                          identical(
                                    _statusActor,
                                    ref.watch(currentUserProvider),
                                  ) &&
                                  !_visitsFailed &&
                                  roleCan(
                                    ref.watch(currentUserProvider)?.role,
                                    Permission.sell,
                                  )
                              ? _reviewVisit
                              : null,
                      canEdit: canEditLayout,
                      positions: _positions,
                      onSave: (positions) async {
                        if (!roleCan(
                          ref.read(currentUserProvider)?.role,
                          Permission.manageShopSettings,
                        )) {
                          throw StateError('Layout permission required');
                        }
                        await RestaurantFloorPlan.save(positions);
                        if (mounted) setState(() => _positions = positions);
                      },
                      onSaveConfiguration: (
                        names,
                        positions,
                        expectedNames,
                        expectedPositions,
                      ) async {
                        final actor = layoutActor;
                        if (actor == null ||
                            !identical(actor, ref.read(currentUserProvider))) {
                          throw StateError('Floor permission required');
                        }
                        await RestaurantFloorService(
                          AppDatabase.instance.db,
                          authorize:
                              () =>
                                  mounted &&
                                  identical(
                                    actor,
                                    ref.read(currentUserProvider),
                                  ),
                        ).saveConfiguration(
                          actorId: actor.id,
                          tables: names,
                          expectedTables: expectedNames,
                          positions: positions,
                          expectedPositions: expectedPositions,
                        );
                        await _load();
                      },
                      onOpen: _openTable,
                      busyTables: _open.keys.toSet(),
                      attentionTables:
                          identical(
                                    _statusActor,
                                    ref.watch(currentUserProvider),
                                  ) &&
                                  !_statusFailed
                              ? {
                                for (final e in _statuses.entries)
                                  if (e.value.waiterAttention ||
                                      e.value.billRequested)
                                    e.key,
                              }
                              : const {},
                      readyTables:
                          identical(
                                    _statusActor,
                                    ref.watch(currentUserProvider),
                                  ) &&
                                  !_statusFailed
                              ? {
                                for (final e in _statuses.entries)
                                  if (e.value.ready > 0) e.key,
                              }
                              : const {},
                      statusDetails:
                          (table) =>
                              _statusText(table, t.locale.languageCode == 'ar'),
                      onStatus: _reviewStatus,
                      tableDetails: (table) {
                        final tab = _open[table];
                        return tab == null
                            ? (t.locale.languageCode == 'ar'
                                ? 'لا توجد فاتورة مفتوحة'
                                : 'No open bill')
                            : '${money(tab.total)} · ${_ago(tab.openedAt, t)}';
                      },
                      labels: {
                        'title': t.tr('floorPlanTitle'),
                        'free':
                            t.locale.languageCode == 'ar'
                                ? 'لا توجد فاتورة مفتوحة'
                                : 'No open bill',
                        'busy':
                            t.locale.languageCode == 'ar'
                                ? 'فاتورة مفتوحة'
                                : 'Open bill',
                        'ready':
                            t.locale.languageCode == 'ar'
                                ? 'جاهز في المطبخ'
                                : 'Kitchen ready',
                        'attention':
                            t.locale.languageCode == 'ar'
                                ? 'تنبيه حدّده الموظف'
                                : 'Staff-marked attention',
                        'decorativeSeating':
                            t.locale.languageCode == 'ar'
                                ? 'أشكال الكراسي توضيحية ولا تحدّد عدد المقاعد.'
                                : 'Chair shapes are illustrative, not seat counts.',
                        'status':
                            t.locale.languageCode == 'ar'
                                ? 'حالة الخدمة'
                                : 'Service status',
                        'edit': t.tr('floorPlanEdit'),
                        'save': t.tr('save'),
                        'cancel': t.tr('cancel'),
                        'hint': t.tr('floorPlanHint'),
                        'openHint': t.tr('floorPlanOpenHint'),
                        'failed': t.tr('floorPlanSaveFailed'),
                        'table': t.tr('tableLabel'),
                      },
                    ),
                ],
              ),
    );
  }
}
