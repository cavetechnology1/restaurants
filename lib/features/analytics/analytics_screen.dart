import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/app/theme.dart';

class AnalyticsScreen extends ConsumerStatefulWidget {
  const AnalyticsScreen({super.key});

  @override
  ConsumerState<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends ConsumerState<AnalyticsScreen> {
  DateTimeRange _range = DateTimeRange(
    start: DateTime.now().subtract(const Duration(days: 30)),
    end: DateTime.now(),
  );

  Map<String, double>? _totals;
  List<Map<String, dynamic>>? _daily;
  List<Map<String, dynamic>>? _topProducts;
  List<Map<String, dynamic>>? _topCustomers;
  List<Map<String, dynamic>>? _paymentMix;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final svc = ref.read(analyticsServiceProvider);
    final totals = await svc.orderTotals(from: _range.start, to: _range.end);
    final daily = await svc.dailyRevenue(from: _range.start, to: _range.end);
    final topProd = await svc.topProducts();
    final topCust = await svc.topCustomers();
    final payMix = await svc.paymentMethodBreakdown(
      from: _range.start,
      to: _range.end,
    );

    if (mounted) {
      setState(() {
        _totals = totals;
        _daily = daily;
        _topProducts = topProd;
        _topCustomers = topCust;
        _paymentMix = payMix;
        _loading = false;
      });
    }
  }

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: _range,
    );
    if (picked != null) {
      _range = picked;
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final money = ref.watch(moneyFormatterProvider);
    final t = AppLocalizations.of(context);
    return AppShell(
      currentRoute: Routes.analytics,
      body:
          _loading
              ? const Center(child: CircularProgressIndicator())
              : SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Header
                    Row(
                      children: [
                        Text(
                          t.tr('analytics'),
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
                        OutlinedButton.icon(
                          onPressed: _pickRange,
                          icon: const Icon(Icons.calendar_today, size: 16),
                          label: Text(
                            '${_fmtDate(_range.start)} – ${_fmtDate(_range.end)}',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),

                    // Summary cards
                    if (_totals != null) ...[
                      Wrap(
                        spacing: 16,
                        runSpacing: 16,
                        children: [
                          _SummaryCard(
                            label: t.tr('salesCount2'),
                            value: '${_totals!['sale_count']?.toInt() ?? 0}',
                            icon: Icons.receipt,
                          ),
                          _SummaryCard(
                            label: t.tr('revenue'),
                            value: money(
                              (_totals!['total_revenue'] ?? 0).toDouble(),
                            ),
                            icon: Icons.attach_money,
                          ),
                          _SummaryCard(
                            label: t.tr('paid'),
                            value: money(
                              (_totals!['total_paid'] ?? 0).toDouble(),
                            ),
                            icon: Icons.payments,
                          ),
                          _SummaryCard(
                            label: t.tr('outstanding'),
                            value: money(
                              (_totals!['total_due'] ?? 0).toDouble(),
                            ),
                            icon: Icons.money_off,
                            color: CaveStatus.error,
                          ),
                        ],
                      ),
                      const SizedBox(height: 32),
                    ],

                    // Daily revenue chart
                    if (_daily != null && _daily!.isNotEmpty) ...[
                      Text(
                        t.tr('dailyRevenue'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 250,
                        child: BarChart(
                          BarChartData(
                            barGroups:
                                _daily!.asMap().entries.map((e) {
                                  final rev =
                                      (e.value['revenue'] as num?)
                                          ?.toDouble() ??
                                      0;
                                  return BarChartGroupData(
                                    x: e.key,
                                    barRods: [
                                      BarChartRodData(
                                        toY: rev,
                                        color:
                                            Theme.of(
                                              context,
                                            ).colorScheme.primary,
                                        width: 12,
                                        borderRadius:
                                            const BorderRadius.vertical(
                                              top: Radius.circular(4),
                                            ),
                                      ),
                                    ],
                                  );
                                }).toList(),
                            titlesData: FlTitlesData(
                              bottomTitles: AxisTitles(
                                sideTitles: SideTitles(
                                  showTitles: true,
                                  getTitlesWidget: (value, _) {
                                    final idx = value.toInt();
                                    if (idx < 0 || idx >= _daily!.length) {
                                      return const SizedBox.shrink();
                                    }
                                    final day =
                                        _daily![idx]['day']?.toString() ?? '';
                                    return Text(
                                      day.length >= 10 ? day.substring(5) : day,
                                      style: const TextStyle(fontSize: 9),
                                    );
                                  },
                                ),
                              ),
                              leftTitles: const AxisTitles(
                                sideTitles: SideTitles(
                                  showTitles: true,
                                  reservedSize: 60,
                                ),
                              ),
                              topTitles: const AxisTitles(
                                sideTitles: SideTitles(showTitles: false),
                              ),
                              rightTitles: const AxisTitles(
                                sideTitles: SideTitles(showTitles: false),
                              ),
                            ),
                            gridData: const FlGridData(show: true),
                            borderData: FlBorderData(show: false),
                          ),
                        ),
                      ),
                      const SizedBox(height: 32),
                    ],

                    // Top products + Top customers side by side
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Top Products
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t.tr('topProducts'),
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                              const SizedBox(height: 8),
                              if (_topProducts != null)
                                ...(_topProducts!.map(
                                  (p) => ListTile(
                                    dense: true,
                                    title: Text(
                                      p['product_name']?.toString() ?? '',
                                    ),
                                    trailing: Text(
                                      '${t.tr('qty')}: ${p['total_qty']}  •  ${money(((p['total_revenue'] as num?) ?? 0).toDouble())}',
                                    ),
                                  ),
                                )),
                            ],
                          ),
                        ),
                        const SizedBox(width: 24),
                        // Top Customers
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t.tr('topCustomers'),
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                              const SizedBox(height: 8),
                              if (_topCustomers != null)
                                ...(_topCustomers!.map(
                                  (c) => ListTile(
                                    dense: true,
                                    title: Text(c['name']?.toString() ?? ''),
                                    trailing: Text(
                                      money(
                                        ((c['total_spend'] as num?) ?? 0)
                                            .toDouble(),
                                      ),
                                    ),
                                  ),
                                )),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 32),

                    // Payment method mix
                    if (_paymentMix != null && _paymentMix!.isNotEmpty) ...[
                      Text(
                        t.tr('paymentMethods'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 200,
                        child: PieChart(
                          PieChartData(
                            sections:
                                _paymentMix!.asMap().entries.map((entry) {
                                  final m = entry.value;
                                  final sliceColor = CaveChart.series(
                                    entry.key,
                                    Theme.of(context).brightness,
                                  );
                                  final total =
                                      (m['total'] as num?)?.toDouble() ?? 0;
                                  final method =
                                      m['payment_method']?.toString() ?? '';
                                  return PieChartSectionData(
                                    value: total,
                                    color: sliceColor,
                                    title:
                                        '$method\n\$${total.toStringAsFixed(0)}',
                                    titleStyle: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                      color: CaveTokens.on(sliceColor),
                                    ),
                                    radius: 80,
                                  );
                                }).toList(),
                            sectionsSpace: 2,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
    );
  }

  String _fmtDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.label,
    required this.value,
    required this.icon,
    this.color,
  });
  final String label;
  final String value;
  final IconData icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return Card(
      child: Container(
        width: 180,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: c),
            const SizedBox(height: 8),
            Text(
              value,
              style: Theme.of(
                context,
              ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
            ),
            Text(label),
          ],
        ),
      ),
    );
  }
}
