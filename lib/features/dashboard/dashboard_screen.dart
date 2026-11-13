import 'package:flutter/material.dart';
import 'package:cave_restaurants/features/shared/registration_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/shortcuts/shortcut_keys.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'setup_checklist.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  List<Map<String, dynamic>> _dailyData = [];
  Map<String, double> _totals = {};
  bool _chartsLoading = true;

  @override
  void initState() {
    super.initState();
    _loadChartData();
  }

  Future<void> _loadChartData() async {
    final analytics = ref.read(analyticsServiceProvider);
    final now = DateTime.now();
    final weekAgo = now.subtract(const Duration(days: 7));

    final daily = await analytics.dailyRevenue(from: weekAgo, to: now);
    final totals = await analytics.orderTotals(from: weekAgo, to: now);
    if (mounted) {
      setState(() {
        _dailyData = daily;
        _totals = totals;
        _chartsLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final productsAsync = ref.watch(productListProvider);
    final duesAsync = ref.watch(dueOrdersProvider);
    final salesAsync = ref.watch(allOrderCountProvider);
    final cs = Theme.of(context).colorScheme;
    final t = AppLocalizations.of(context);
    final health =
        user?.role == 'owner'
            ? ref.watch(localStorageHealthProvider).valueOrNull
            : null;

    String roleLabel(String? role) {
      switch (role) {
        case 'owner':
          return t.tr('adminRole');
        case 'manager':
          return t.tr('shopAdminRole');
        case 'cashier':
          return t.tr('cashier');
        default:
          return role ?? '';
      }
    }

    final welcomeText =
        user == null
            ? t.tr('welcomeUser').replaceAll('{name}', t.tr('guest'))
            : t.tr('welcomeUser').replaceAll('{name}', user.displayName);

    return AppShell(
      currentRoute: Routes.dashboard,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const RegistrationCard(),
            if (health?.maintenanceRecommended == true)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.tr('maintenanceSuggested'),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(t.tr('maintenanceSuggestedBody')),
                      TextButton(
                        onPressed:
                            () => Navigator.of(context).pushNamed(
                              Routes.settings,
                              arguments: 'maintenance',
                            ),
                        child: Text(t.tr('archiveTitle')),
                      ),
                    ],
                  ),
                ),
              ),
            // Header with logo
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.asset(
                    'assets/images/cave_restaurants_logo.png',
                    width: 36,
                    height: 36,
                    errorBuilder:
                        (_, __, ___) =>
                            Icon(Icons.storefront, size: 36, color: cs.primary),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.tr('dashboard'),
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        welcomeText,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      if (user != null)
                        Text(
                          '${t.tr('role')}: ${roleLabel(user.role)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                // Shortcuts hint chip
                ActionChip(
                  avatar: const Icon(Icons.keyboard, size: 16),
                  label: Text(t.tr('shortcutsHint')),
                  onPressed: () => showShortcutsDialog(context, t.tr),
                ),
              ],
            ),
            const SizedBox(height: 24),

            const SetupChecklist(),

            // Quick stats row
            Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                _StatCard(
                  icon: Icons.inventory_2,
                  label: t.tr('totalProducts'),
                  value: productsAsync.when(
                    data: (p) => '${p.length}',
                    loading: () => '...',
                    error: (_, __) => '–',
                  ),
                  color: cs.primary,
                  onTap:
                      () => Navigator.of(
                        context,
                      ).pushReplacementNamed(Routes.products),
                ),
                _StatCard(
                  icon: Icons.warning_amber,
                  label: t.tr('lowStockAlerts'),
                  value: productsAsync.when(
                    data: (p) => '${p.where((x) => x.isLowStock).length}',
                    loading: () => '...',
                    error: (_, __) => '–',
                  ),
                  color: CaveStatus.warning,
                  onTap:
                      () => Navigator.of(
                        context,
                      ).pushReplacementNamed(Routes.products),
                ),
                _StatCard(
                  icon: Icons.money_off,
                  label: t.tr('openDues'),
                  value: duesAsync.when(
                    data: (d) => '${d.length}',
                    loading: () => '...',
                    error: (_, __) => '–',
                  ),
                  color: CaveStatus.error,
                  onTap:
                      () => Navigator.of(
                        context,
                      ).pushReplacementNamed(Routes.dues),
                ),
                _StatCard(
                  icon: Icons.receipt_long,
                  label: t.tr('totalOrdersCount'),
                  value: salesAsync.when(
                    data: (count) => '$count',
                    loading: () => '...',
                    error: (_, __) => '–',
                  ),
                  color: CaveStatus.success,
                  onTap:
                      () => Navigator.of(
                        context,
                      ).pushReplacementNamed(Routes.orderHistory),
                ),
                _StatCard(
                  icon: Icons.attach_money,
                  label: t.tr('weeklyRevenue'),
                  value:
                      _chartsLoading
                          ? '...'
                          : ref.watch(moneyFormatterProvider)(
                            (_totals['total_revenue'] ?? 0).toDouble(),
                          ),
                  color: cs.tertiary,
                ),
              ],
            ),
            const SizedBox(height: 32),

            // Daily Revenue Chart
            Text(
              t.tr('dailyRevenue'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 250,
              child:
                  _chartsLoading
                      ? const Center(child: CircularProgressIndicator())
                      : _dailyData.isEmpty
                      ? CaveEmptyState(icon: Icons.inbox_outlined, title: t.tr('noOrdersData'))
                      : _DailyRevenueChart(
                        money: ref.watch(moneyFormatterProvider),
                        data: _dailyData,
                        cs: cs,
                      ),
            ),
            const SizedBox(height: 32),

            // Quick actions
            Text(
              t.tr('quickActions'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _ActionChip(
                  icon: Icons.point_of_sale,
                  label: '${t.tr('newOrder')} (F2)',
                  onTap:
                      () => Navigator.of(
                        context,
                      ).pushReplacementNamed(Routes.pos),
                ),
                _ActionChip(
                  icon: Icons.add_box,
                  label: t.tr('addProduct'),
                  onTap:
                      () => Navigator.of(context).pushNamed(Routes.productForm),
                ),
                _ActionChip(
                  icon: Icons.person_add,
                  label: t.tr('addCustomer'),
                  onTap:
                      () =>
                          Navigator.of(context).pushNamed(Routes.customerForm),
                ),
                _ActionChip(
                  icon: Icons.analytics,
                  label: t.tr('analytics'),
                  onTap:
                      () => Navigator.of(
                        context,
                      ).pushReplacementNamed(Routes.analytics),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Card(
        child: Container(
          width: 180,
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: color, size: 28),
              const SizedBox(height: 12),
              Text(
                value,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(label, style: Theme.of(context).textTheme.bodyMedium),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionChip extends StatelessWidget {
  const _ActionChip({required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: Icon(icon, size: 18),
      label: Text(label),
      onPressed: onTap,
    );
  }
}

// ── Daily Revenue Chart ─────────────────────

class _DailyRevenueChart extends StatelessWidget {
  const _DailyRevenueChart({
    required this.data,
    required this.cs,
    required this.money,
  });

  final String Function(double) money;
  final List<Map<String, dynamic>> data;
  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    final spots = <FlSpot>[];
    final labels = <String>[];

    for (int i = 0; i < data.length; i++) {
      final revenue = (data[i]['revenue'] as num?)?.toDouble() ?? 0;
      spots.add(FlSpot(i.toDouble(), revenue));
      final day = data[i]['day']?.toString() ?? '';
      // Show short date: MM/DD
      labels.add(
        day.length >= 10
            ? '${day.substring(5, 7)}/${day.substring(8, 10)}'
            : day,
      );
    }

    if (spots.isEmpty) {
      return CaveEmptyState(icon: Icons.inbox_outlined, title: AppLocalizations.of(context).tr('noData'));
    }

    final maxY = spots.map((s) => s.y).reduce((a, b) => a > b ? a : b);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LineChart(
          LineChartData(
            gridData: FlGridData(
              show: true,
              drawVerticalLine: false,
              horizontalInterval: maxY > 0 ? maxY / 4 : 1,
              getDrawingHorizontalLine:
                  (_) => FlLine(
                    color: cs.outlineVariant,
                    strokeWidth: 1,
                    dashArray: [3, 4],
                  ),
            ),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(
                sideTitles: SideTitles(showTitles: false),
              ),
              rightTitles: const AxisTitles(
                sideTitles: SideTitles(showTitles: false),
              ),
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 30,
                  interval: 1,
                  getTitlesWidget: (value, meta) {
                    final idx = value.toInt();
                    if (idx < 0 || idx >= labels.length) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        labels[idx],
                        style: const TextStyle(fontSize: 10),
                      ),
                    );
                  },
                ),
              ),
              leftTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 50,
                  getTitlesWidget: (value, meta) {
                    return Text(
                      value.toStringAsFixed(0),
                      style: const TextStyle(fontSize: 10),
                    );
                  },
                ),
              ),
            ),
            borderData: FlBorderData(show: false),
            lineBarsData: [
              // As the web and phone: a teal line over an area that fades
              // to nothing, the latest day marked.
              LineChartBarData(
                spots: spots,
                isCurved: true,
                preventCurveOverShooting: true,
                color: cs.primary,
                barWidth: 2.6,
                isStrokeCapRound: true,
                dotData: FlDotData(
                  show: true,
                  checkToShowDot: (spot, _) => spot.x == spots.last.x,
                  getDotPainter:
                      (spot, percent, barData, index) => FlDotCirclePainter(
                        radius: 5,
                        color: cs.surface,
                        strokeWidth: 2.6,
                        strokeColor: cs.primary,
                      ),
                ),
                belowBarData: BarAreaData(
                  show: true,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      cs.primary.withValues(
                        alpha:
                            Theme.of(context).brightness == Brightness.dark
                                ? 0.4
                                : 0.3,
                      ),
                      cs.primary.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ],
            lineTouchData: LineTouchData(
              touchTooltipData: LineTouchTooltipData(
                getTooltipItems: (touchedSpots) {
                  return touchedSpots.map((spot) {
                    return LineTooltipItem(
                      '${labels[spot.spotIndex]}\n${money(spot.y)}',
                      TextStyle(
                        color: cs.onPrimary,
                        fontWeight: FontWeight.bold,
                      ),
                    );
                  }).toList();
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
