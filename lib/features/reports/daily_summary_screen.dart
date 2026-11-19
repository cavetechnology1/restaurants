import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/core/auth/permissions.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/app/theme.dart';

/// Daily summary: the shop's whole day (every till, the online store, the
/// phones) as the server sums it up - today so far and the last 30 days.
/// Turned on and timed on the web or phone. Needs internet.
class DailySummaryScreen extends ConsumerStatefulWidget {
  const DailySummaryScreen({super.key});

  @override
  ConsumerState<DailySummaryScreen> createState() => _DailySummaryScreenState();
}

class _DailySummaryScreenState extends ConsumerState<DailySummaryScreen> {
  Map<String, dynamic>? _today;
  List<Map<String, dynamic>>? _history;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!PosProductBoundary.legacyShopsEnabled) return;
    final cloud = ref.read(cloudSyncServiceProvider);
    if (!await cloud.isSyncEnabled()) {
      if (mounted) setState(() => _error = 'summaryNotLinked');
      return;
    }
    try {
      final results = await Future.wait([
        cloud.previewDailySummary(),
        cloud.fetchDailySummaries(),
      ]);
      if (!mounted) return;
      setState(() {
        _today = results[0] as Map<String, dynamic>;
        _history = results[1] as List<Map<String, dynamic>>;
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'summaryLoadFailed');
    }
  }

  Widget _view(Map<String, dynamic> s, AppLocalizations t) {
    final money = ref.read(moneyFormatterProvider);
    double num_(String k) => (s[k] as num?)?.toDouble() ?? 0;
    Widget stat(String label, String value, {Color? color}) => SizedBox(
      width: 170,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label),
          Text(
            value,
            textDirection: TextDirection.ltr,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
    final top = s['topItems'] as List? ?? const [];
    final low = (s['lowStock'] as Map?) ?? const {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 16,
          runSpacing: 12,
          children: [
            stat(t.tr('profitSales'), money(num_('sales'))),
            stat(
              t.tr('profitProfit'),
              money(num_('profit')),
              color:
                  num_('profit') >= 0 ? CaveStatus.success : CaveStatus.error,
            ),
            stat(t.tr('profitExpenses'), money(num_('expenses'))),
            stat(
              t.tr('profitNet'),
              money(num_('net')),
              color: num_('net') >= 0 ? CaveStatus.success : CaveStatus.error,
            ),
            stat(t.tr('summaryOrders'), '${num_('orders').toInt()}'),
            stat(t.tr('summaryAverage'), money(num_('averageOrder'))),
          ],
        ),
        if (top.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            t.tr('summaryTopItems'),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final r in top)
                Chip(label: Text('${(r as Map)['name']} × ${r['qty']}')),
            ],
          ),
        ],
        if (((low['count'] as num?) ?? 0) > 0) ...[
          const SizedBox(height: 12),
          Text(
            t.tr('summaryLowStock').replaceAll('{count}', '${low['count']}'),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final name in (low['items'] as List? ?? const []))
                Chip(
                  backgroundColor: CaveStatus.warning.withValues(alpha: 0.15),
                  label: Text('$name'),
                ),
            ],
          ),
        ],
      ],
    );
  }

  void _openLocalReport(String route) {
    if (roleCanReachRoute(ref.read(currentUserProvider)?.role, route)) {
      navigateWorkspace(context, route);
    }
  }

  Widget _localAvailability(AppLocalizations t) {
    final canReport = roleCan(
      ref.watch(currentUserProvider)?.role,
      Permission.viewAnalytics,
    );
    return AppShell(
      currentRoute: Routes.dailySummary,
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            t.tr('summaryLocalTitle'),
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          Text(t.tr('summaryLocalBody')),
          const SizedBox(height: 16),
          if (canReport)
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                FilledButton.icon(
                  key: const Key('summary-local-dashboard'),
                  onPressed: () => _openLocalReport(Routes.dashboard),
                  icon: const Icon(Icons.dashboard_outlined),
                  label: Text(t.tr('navDashboard')),
                ),
                OutlinedButton.icon(
                  key: const Key('summary-local-analytics'),
                  onPressed: () => _openLocalReport(Routes.analytics),
                  icon: const Icon(Icons.analytics_outlined),
                  label: Text(t.tr('navAnalytics')),
                ),
              ],
            )
          else
            Text(t.tr('summaryLocalRestricted')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    if (!PosProductBoundary.legacyShopsEnabled) return _localAvailability(t);
    final money = ref.watch(moneyFormatterProvider);
    final theme = Theme.of(context);
    final history = _history;
    return AppShell(
      currentRoute: Routes.dailySummary,
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.tr('summaryTitle'),
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(t.tr('summarySubtitle')),
                  ],
                ),
              ),
              IconButton(
                tooltip: t.tr('refresh'),
                onPressed: _load,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_error != null)
            Card(
              child: ListTile(
                leading: const Icon(Icons.cloud_off),
                title: Text(t.tr(_error!)),
              ),
            )
          else ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.tr('summaryToday'),
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_today == null)
                      const Center(child: CircularProgressIndicator())
                    else
                      _view(_today!, t),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              t.tr('summaryHistory'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            if (history != null && history.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(t.tr('summaryNoHistory')),
              ),
            for (final s in history ?? const <Map<String, dynamic>>[])
              Card(
                child: ExpansionTile(
                  title: Text(
                    MaterialLocalizations.of(context).formatFullDate(
                      DateTime.tryParse('${s['date']}T12:00:00') ??
                          DateTime.now(),
                    ),
                  ),
                  subtitle: Text(
                    '${t.tr('profitSales')} ${money(((s['sales'] as num?) ?? 0).toDouble())} · '
                    '${t.tr('profitNet')} ${money(((s['net'] as num?) ?? 0).toDouble())}',
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: [_view(s, t)],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
