import '../../core/services/analytics_service.dart';
import '../shared/recorded_analytics_widgets.dart';
import 'package:flutter/material.dart';
import 'package:cave_restaurants/features/shared/registration_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/shortcuts/shortcut_keys.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'setup_checklist.dart';
import 'package:cave_restaurants/app/theme.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key, this.calendarToday});

  /// Optional displayed civil date for deterministic embedded/test reporting.
  final DateTime? calendarToday;

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  RecordedSavedDatePeriod? _period;
  bool _chartsLoading = true, _chartsFailed = false;
  int _chartGeneration = 0;

  @override
  void initState() {
    super.initState();
    _loadChartData();
  }

  Future<void> _loadChartData() async {
    final generation = ++_chartGeneration;
    final analytics = ref.read(analyticsServiceProvider);
    final range = SavedDateRange.trailingDays(
      widget.calendarToday ?? DateTime.now(),
      7,
    );
    setState(() {
      _chartsLoading = true;
      _chartsFailed = false;
      _period = null;
    });
    try {
      final period = await analytics.recordedSavedDatePeriod(range);
      if (!mounted || generation != _chartGeneration) return;
      setState(() {
        _period = period;
        _chartsLoading = false;
      });
    } catch (_) {
      if (!mounted || generation != _chartGeneration) return;
      setState(() {
        _period = null;
        _chartsLoading = false;
        _chartsFailed = true;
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
fit: BoxFit.contain,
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
              ],
            ),
            const SizedBox(height: 32),

            Text(
              t.tr('recordedSevenDates'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            IconButton(
              key: const ValueKey('dashboard-refresh'),
              onPressed: _loadChartData,
              tooltip: t.tr('retry'),
              icon: const Icon(Icons.refresh),
            ),
            if (_chartsLoading)
              const Center(
                child: CircularProgressIndicator(
                  key: ValueKey('dashboard-loading'),
                ),
              )
            else if (_chartsFailed) ...[
              Text(
                t.tr('recordedSummaryLoadFailed'),
                key: const ValueKey('dashboard-error'),
              ),
              TextButton(
                key: const ValueKey('dashboard-retry'),
                onPressed: _loadChartData,
                child: Text(t.tr('retry')),
              ),
            ] else if (_period != null)
              RecordedPeriodPanel(
                period: _period!.period,
                savedDates: _period,
                prefix: 'dashboard',
                revenueOnly: true,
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
