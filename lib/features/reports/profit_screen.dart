import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/services/reports_service.dart';
import 'package:cave_restaurants/core/utils/expenses.dart';
import 'package:cave_restaurants/core/utils/profit_report.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Profit: what was sold, what it cost, and what the shop kept - from this
/// computer's own sales, so it works offline.
class ProfitScreen extends ConsumerStatefulWidget {
  const ProfitScreen({super.key});

  @override
  ConsumerState<ProfitScreen> createState() => _ProfitScreenState();
}

const _periods = ['today', '7d', '30d', 'month', 'lastMonth', 'all'];

class _ProfitScreenState extends ConsumerState<ProfitScreen> {
  String _period = '30d';
  String _group = 'product';
  ProfitReport? _report;
  Map<String, String> _categories = const {};
  int _withoutCost = 0;
  double _expenses = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  (DateTime?, DateTime?) _range() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    return switch (_period) {
      'today' => (today, tomorrow),
      '7d' => (today.subtract(const Duration(days: 6)), tomorrow),
      '30d' => (today.subtract(const Duration(days: 29)), tomorrow),
      'month' => (DateTime(now.year, now.month), tomorrow),
      'lastMonth' => (
        DateTime(now.year, now.month - 1),
        DateTime(now.year, now.month),
      ),
      _ => (null, null),
    };
  }

  Future<void> _load() async {
    final svc = ReportsService();
    final (from, to) = _range();
    final report = await svc.profit(from: from, to: to);
    final categories = await svc.categoryNames();
    final withoutCost = await svc.productsWithoutCost();
    // Like the sales here: this computer's branch (with the shop-wide
    // ones), or every expense when it has no branch.
    final branch = await ThisBranch.load();
    final expenses = [
      for (final e in await ExpenseService().list(from: from, to: to))
        if (branch == null || e.branchId == null || e.branchId == branch.id)
          e.line,
    ];
    if (!mounted) return;
    setState(() {
      _report = report;
      _categories = categories;
      _withoutCost = withoutCost;
      _expenses = sumExpenses(expenses).total;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final money = ref.watch(moneyFormatterProvider);
    final r = _report;
    String pct(double? v) =>
        v == null ? '-' : '${(v * 100).toStringAsFixed(1)}%';
    final rows = switch (_group) {
      'category' => r?.byCategory,
      'day' => r?.byDay,
      _ => r?.byProduct,
    };
    String rowName(ProfitRow row) => switch (_group) {
      'category' =>
        row.key == 'none' || row.key == 'null'
            ? t.tr('profitNoCategory')
            : (_categories[row.key] ?? '-'),
      _ => row.name,
    };

    Widget stat(String label, String value, {Color? color}) => SizedBox(
      width: 220,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Theme.of(context).textTheme.bodyMedium),
              const SizedBox(height: 6),
              Text(
                value,
                // Amounts read left to right, so -\$5.00 keeps its sign first.
                textDirection: TextDirection.ltr,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return AppShell(
      currentRoute: Routes.profit,
      body:
          r == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Text(
                    t.tr('profitTitle'),
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(t.tr('profitSubtitle')),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final p in _periods)
                        ChoiceChip(
                          label: Text(t.tr('profitPeriod_$p')),
                          selected: _period == p,
                          onSelected: (_) {
                            setState(() => _period = p);
                            _load();
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      stat(t.tr('profitSales'), money(r.sales)),
                      stat(t.tr('profitCost'), money(r.cost)),
                      stat(
                        t.tr('profitProfit'),
                        money(r.profit),
                        color: r.profit >= 0 ? CaveStatus.success : CaveStatus.error,
                      ),
                      stat(t.tr('profitMargin'), pct(r.margin)),
                      stat(t.tr('profitExpenses'), money(_expenses)),
                      stat(
                        t.tr('profitNet'),
                        money(netProfit(r.profit, _expenses)),
                        color:
                            netProfit(r.profit, _expenses) >= 0
                                ? CaveStatus.success
                                : CaveStatus.error,
                      ),
                    ],
                  ),
                  if (r.unknownSales > 0) ...[
                    const SizedBox(height: 12),
                    Card(
                      color: CaveStatus.warning.withValues(alpha: 0.12),
                      child: ListTile(
                        leading: Icon(
                          Icons.warning_amber,
                          color: CaveStatus.warning,
                        ),
                        title: Text(
                          t
                              .tr('profitUnknownCost')
                              .replaceAll('{amount}', money(r.unknownSales))
                              .replaceAll('{count}', '$_withoutCost'),
                        ),
                        trailing: TextButton(
                          onPressed:
                              () => Navigator.pushReplacementNamed(
                                context,
                                Routes.products,
                              ),
                          child: Text(t.tr('profitSetCosts')),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'product',
                        label: Text(t.tr('profitByProduct')),
                      ),
                      ButtonSegment(
                        value: 'category',
                        label: Text(t.tr('profitByCategory')),
                      ),
                      ButtonSegment(
                        value: 'day',
                        label: Text(t.tr('profitByDay')),
                      ),
                    ],
                    selected: {_group},
                    onSelectionChanged: (v) => setState(() => _group = v.first),
                  ),
                  const SizedBox(height: 8),
                  if (rows == null || rows.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: CaveEmptyState(icon: Icons.inbox_outlined, title: t.tr('profitEmpty')),
                    )
                  else
                    Card(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          columns: [
                            DataColumn(label: Text(t.tr('profitCol_$_group'))),
                            if (_group == 'product')
                              DataColumn(
                                label: Text(t.tr('profitQty')),
                                numeric: true,
                              ),
                            DataColumn(
                              label: Text(t.tr('profitSales')),
                              numeric: true,
                            ),
                            DataColumn(
                              label: Text(t.tr('profitCost')),
                              numeric: true,
                            ),
                            DataColumn(
                              label: Text(t.tr('profitProfit')),
                              numeric: true,
                            ),
                            DataColumn(
                              label: Text(t.tr('profitMargin')),
                              numeric: true,
                            ),
                          ],
                          rows: [
                            for (final row in rows)
                              DataRow(
                                cells: [
                                  DataCell(Text(rowName(row))),
                                  if (_group == 'product')
                                    DataCell(
                                      Text(
                                        row.qty == row.qty.roundToDouble()
                                            ? '${row.qty.toInt()}'
                                            : row.qty.toStringAsFixed(3),
                                      ),
                                    ),
                                  DataCell(Text(money(row.sales))),
                                  DataCell(
                                    Text(
                                      row.knownSales > 0
                                          ? money(row.cost)
                                          : t.tr('profitNoCost'),
                                    ),
                                  ),
                                  DataCell(
                                    Text(
                                      row.knownSales > 0
                                          ? money(row.profit)
                                          : '-',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color:
                                            row.profit < 0 ? CaveStatus.error : null,
                                      ),
                                    ),
                                  ),
                                  DataCell(Text(pct(row.margin))),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
    );
  }
}
