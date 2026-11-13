import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/kitchen_tickets.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/core/utils/restaurant.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/responsive_page_header.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// The kitchen board, as on the web and the phone: every open order (table
/// QR codes, waiters' phones, online) live, by stage - new, preparing,
/// ready - with its items and notes, how long it has waited, and one click
/// to move it on. A new order chimes. This screen can show one kitchen
/// station (the bar, the grill...). Needs the till linked to the cloud.
class KitchenBoardScreen extends ConsumerStatefulWidget {
  const KitchenBoardScreen({super.key});

  @override
  ConsumerState<KitchenBoardScreen> createState() => _KitchenBoardScreenState();
}

const _columns = <(String, List<String>, Color)>[
  ('new', ['pending', 'confirmed'], CaveStatus.warning),
  ('preparing', ['preparing'], CaveStatus.info),
  ('ready', ['ready'], CaveStatus.success),
];

class _KitchenBoardScreenState extends ConsumerState<KitchenBoardScreen> {
  static const _stationKey = 'kitchen_board_station';
  List<OnlineOrder>? _orders;
  bool _offline = false;
  final Set<String> _busy = {};
  Set<String>? _seen;
  Timer? _timer;
  bool? _wasVisible;
  List<KitchenStation> _stations = const [];
  Map<String, String> _categoryOf = const {};
  String _station = 'all';

  @override
  void initState() {
    super.initState();
    _setup();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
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
        }
      });
    }
    _wasVisible = visible;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _setup() async {
    final stations = await RestaurantSettings.stations();
    final categories = await KitchenTickets.cloudCategoriesByProduct();
    final saved =
        await ref.read(preferencesServiceProvider).getString(_stationKey) ??
        'all';
    if (!mounted) return;
    setState(() {
      _stations = stations;
      _categoryOf = categories;
      _station =
          saved == 'all' ||
                  saved == 'other' ||
                  stations.any((s) => s.id == saved)
              ? saved
              : 'all';
    });
  }

  Future<void> _load() async {
    final orders =
        await ref.read(cloudSyncServiceProvider).fetchOpenOnlineOrders();
    if (!mounted) return;
    if (orders == null) {
      setState(() => _offline = true);
      return;
    }
    final ids = {for (final o in orders) o.id};
    final seen = _seen;
    if (seen != null && ids.difference(seen).isNotEmpty) {
      SystemSound.play(SystemSoundType.alert);
    }
    setState(() {
      _orders = orders;
      _seen = ids;
      _offline = false;
    });
  }

  Future<void> _advance(OnlineOrder o) async {
    final next = nextKitchenStatus(o.status, orderType: o.orderType);
    if (next == null) return;
    setState(() => _busy.add(o.id));
    final ok = await ref
        .read(cloudSyncServiceProvider)
        .moveOnlineOrder(o.id, next);
    if (!mounted) return;
    setState(() => _busy.remove(o.id));
    if (!ok) {
      CaveToast.show(context, AppLocalizations.of(context).tr('kitchenMoveFailed'));
    }
    await _load();
  }

  List<KitchenItem> _linesOf(OnlineOrder o, bool arabic) => kitchenLinesFor(
    [
      for (final it in o.items)
        (
          name: arabic && it.nameAr.isNotEmpty ? it.nameAr : it.name,
          qty: it.qty,
          note: it.note ?? '',
          categoryId: _categoryOf[it.productId],
        ),
    ],
    _stations,
    _station,
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final arabic = t.isRtl;
    final orders = _orders;
    final linked = ref.watch(cloudSyncEnabledProvider).valueOrNull;

    Widget body;
    if (linked == false) {
      body = Center(child: Text(t.tr('kitchenNeedsCloud')));
    } else if (orders == null) {
      body = Center(
        child:
            _offline
                ? Text(t.tr('kitchenOffline'))
                : const CircularProgressIndicator(),
      );
    } else {
      body = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (key, statuses, color) in _columns)
            Expanded(
              child: _Column(
                title: t.tr('kitchen_$key'),
                color: color,
                orders: [
                  for (final o in orders)
                    if (statuses.contains(o.status) &&
                        _linesOf(o, arabic).isNotEmpty)
                      o,
                ]..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
                lines: (o) => _linesOf(o, arabic),
                busy: _busy,
                nextLabel: t.tr(
                  key == 'new'
                      ? 'kitchenStart'
                      : key == 'preparing'
                      ? 'kitchenReady'
                      : 'kitchenServed',
                ),
                onNext: _advance,
              ),
            ),
        ],
      );
    }

    return AppShell(
      currentRoute: Routes.kitchen,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ResponsivePageHeader(
            title: t.tr('kitchenTitle'),
            actions: [
              if (_offline && orders != null)
                Chip(
                  avatar: const Icon(Icons.cloud_off, size: 16),
                  label: Text(t.tr('kitchenOffline')),
                ),
              IconButton(
                tooltip: t.tr('refresh'),
                icon: const Icon(Icons.refresh),
                onPressed: _load,
              ),
            ],
          ),
          if (_stations.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final (id, name) in [
                    ('all', t.tr('kitchenAllStations')),
                    for (final s in _stations) (s.id, s.name),
                    ('other', t.tr('kitchenOtherStation')),
                  ])
                    ChoiceChip(
                      label: Text(name),
                      selected: _station == id,
                      onSelected: (_) {
                        setState(() => _station = id);
                        ref
                            .read(preferencesServiceProvider)
                            .setString(_stationKey, id);
                      },
                    ),
                ],
              ),
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: body,
            ),
          ),
        ],
      ),
    );
  }
}

class _Column extends StatelessWidget {
  const _Column({
    required this.title,
    required this.color,
    required this.orders,
    required this.lines,
    required this.busy,
    required this.nextLabel,
    required this.onNext,
  });
  final String title;
  final Color color;
  final List<OnlineOrder> orders;
  final List<KitchenItem> Function(OnlineOrder) lines;
  final Set<String> busy;
  final String nextLabel;
  final void Function(OnlineOrder) onNext;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(14),
              ),
            ),
            child: Text(
              '$title (${orders.length})',
              style: TextStyle(fontWeight: FontWeight.w700, color: color),
            ),
          ),
          Expanded(
            child:
                orders.isEmpty
                    ? Center(
                      child: Text(
                        t.tr('kitchenEmpty'),
                        style: theme.textTheme.bodySmall,
                      ),
                    )
                    : ListView.separated(
                      padding: const EdgeInsets.all(10),
                      itemCount: orders.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, i) {
                        final o = orders[i];
                        final minutes = DateTime.now()
                            .difference(o.createdAt)
                            .inMinutes
                            .clamp(0, 9999);
                        final wait =
                            minutes >= 20
                                ? theme.colorScheme.error
                                : minutes >= 10
                                ? const Color(0xFFDD6B20)
                                : theme.colorScheme.onSurfaceVariant;
                        final title =
                            o.table?.isNotEmpty == true
                                ? t
                                    .tr('kitchenTable')
                                    .replaceAll('{table}', o.table!)
                                : (o.customerName?.isNotEmpty == true
                                    ? o.customerName!
                                    : (o.number ?? ''));
                        return Card(
                          margin: EdgeInsets.zero,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        title,
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                    ),
                                    Icon(Icons.schedule, size: 15, color: wait),
                                    const SizedBox(width: 4),
                                    Text(
                                      t
                                          .tr('kitchenMinutes')
                                          .replaceAll('{count}', '$minutes'),
                                      style: TextStyle(
                                        color: wait,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                                const Divider(height: 16),
                                for (final it in lines(o))
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 2,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${it.qty == it.qty.roundToDouble() ? it.qty.toInt() : it.qty} × ${it.name}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 15,
                                          ),
                                        ),
                                        if (it.note.isNotEmpty)
                                          Text(
                                            '↳ ${it.note}',
                                            style: const TextStyle(
                                              color: Color(0xFFDD6B20),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                if (o.note?.isNotEmpty == true) ...[
                                  const SizedBox(height: 6),
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                      color: const Color(
                                        0xFFDD6B20,
                                      ).withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(o.note!),
                                  ),
                                ],
                                const SizedBox(height: 10),
                                SizedBox(
                                  width: double.infinity,
                                  child: FilledButton(
                                    onPressed:
                                        busy.contains(o.id)
                                            ? null
                                            : () => onNext(o),
                                    child:
                                        busy.contains(o.id)
                                            ? const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                            : Text(nextLabel),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
          ),
        ],
      ),
    );
  }
}
