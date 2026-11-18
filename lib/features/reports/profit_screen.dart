import 'package:cave_restaurants/core/utils/saved_calendar_date.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/reports_service.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

final recordedProfitServiceProvider = Provider((_) => ReportsService());

/// Reports all locally stored branches and shop-wide expenses together. It is
/// not an online-consolidated report and never infers missing historical units.
class ProfitScreen extends ConsumerStatefulWidget {
  const ProfitScreen({super.key});
  @override
  ConsumerState<ProfitScreen> createState() => _ProfitScreenState();
}

const _periods = ['today', '7d', '30d', 'month', 'lastMonth', 'all'];

class _ProfitScreenState extends ConsumerState<ProfitScreen> {
  String _period = '30d', _group = 'product';
  RecordedProfitReport? _report;
  RecordedProfitDates? _dates;
  Map<String, String> _categories = const {};
  int _generation = 0;
  bool _failed = false;
  late final ProviderSubscription<UserSession?> _session;
  @override
  void initState() {
    super.initState();
    _session = ref.listenManual(currentUserProvider, (before, after) {
      if (!identical(before, after)) _load();
    });
    _load();
  }

  @override
  void dispose() {
    _generation++;
    _session.close();
    super.dispose();
  }

  bool _current(int generation) => mounted && generation == _generation;
  SavedDateRange? _range() {
    final captured = DateTime.now();
    final today = SavedCalendarDate.fromDateTime(captured);
    final month = SavedCalendarDate(today.year, today.month, 1);
    final priorEnd = month.shiftDays(-1);
    return switch (_period) {
      'today' => SavedDateRange(start: today, end: today),
      '7d' => SavedDateRange(start: today.shiftDays(-6), end: today),
      '30d' => SavedDateRange(start: today.shiftDays(-29), end: today),
      'lastMonth' => SavedDateRange(
        start: SavedCalendarDate(priorEnd.year, priorEnd.month, 1),
        end: priorEnd,
      ),
      'year' => SavedDateRange(
        start: SavedCalendarDate(today.year, 1, 1),
        end: today,
      ),
      'month' => SavedDateRange(start: month, end: today),
      _ => null,
    };
  }

  Future<void> _load() async {
    if (!mounted) return;
    final generation = ++_generation, range = _range();
    final service = ref.read(recordedProfitServiceProvider);
    setState(() {
      _report = null;
      _dates = null;
      _categories = const {};
      _failed = false;
    });
    try {
      // No branch-only expense subtraction from all-local sales.
      final report = await service.recordedSavedDateProfit(range);
      if (!_current(generation)) return;
      final categories = await service.categoryNames();
      if (!_current(generation)) return;
      setState(() {
        _report = report.report;
        _dates = report;
        _categories = categories;
      });
    } catch (_) {
      if (_current(generation)) {
        setState(() {
          _report = null;
          _dates = null;
          _categories = const {};
          _failed = true;
        });
      }
    }
  }

  String _amount(String code, String? value, AppLocalizations t) =>
      value == null ? t.tr('recordedUnavailable') : '$code $value';
  String _margin(String? profit, String? sales, AppLocalizations t) {
    final p = profit == null ? null : double.tryParse(profit),
        s = sales == null ? null : double.tryParse(sales);
    if (p == null || s == null || !p.isFinite || !s.isFinite || s <= 0) {
      return t.tr('recordedUnavailable');
    }
    final percent = p / s * 100;
    return percent.isFinite
        ? '${percent.toStringAsFixed(1)}%'
        : t.tr('recordedUnavailable');
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), report = _report;
    Widget stat(String label, String value, String key) => Padding(
      padding: const EdgeInsetsDirectional.only(end: 20, bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label),
          Text(
            value,
            key: ValueKey(key),
            textDirection: TextDirection.ltr,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ],
      ),
    );
    return AppShell(
      currentRoute: Routes.profit,
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (!_failed && report == null)
            const Center(
              child: CircularProgressIndicator(key: ValueKey('profit-loading')),
            ),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                t.tr('profitTitle'),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              IconButton(
                key: const ValueKey('profit-refresh'),
                onPressed: _load,
                tooltip: t.tr('retry'),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          Text(
            t.tr('recordedProfitLocalScope'),
            key: const ValueKey('profit-local-scope'),
          ),
          Text(t.tr('recordedAmountsNotice')),
          if ((_dates?.unassignedDateCount ?? 0) > 0)
            Text(
              t.tr('recordedPartialDateTotals'),
              key: const ValueKey('profit-date-warning'),
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in _periods)
                ChoiceChip(
                  key: ValueKey('profit-period-$p'),
                  label: Text(
                    t.tr(
                      p == 'all'
                          ? 'recordedAllValidSavedDates'
                          : 'profitPeriod_$p',
                    ),
                  ),
                  selected: _period == p,
                  onSelected: (_) {
                    setState(() => _period = p);
                    _load();
                  },
                ),
            ],
          ),
          const SizedBox(height: 16),
          if (_failed) ...[
            Text(
              t.tr('recordedSummaryLoadFailed'),
              key: const ValueKey('profit-error'),
            ),
            TextButton(
              key: const ValueKey('profit-retry'),
              onPressed: _load,
              child: Text(t.tr('retry')),
            ),
          ] else if (report == null)
            const SizedBox.shrink()
          else ...[
            Text(
              '${t.tr('salesCount2')}: ${report.saleCount} · ${t.tr('recordedReturns').replaceAll('{count}', '${report.returnCount}')}',
              key: const ValueKey('profit-counts'),
            ),
            if (report.unknownExpenseCount > 0)
              Text(
                t
                    .tr('recordedProfitUnknownExpenses')
                    .replaceAll('{count}', '${report.unknownExpenseCount}'),
                key: const ValueKey('profit-unknown-expenses'),
              ),
            if (report.unavailableSourceCount > 0)
              Text(
                t
                    .tr('recordedProfitUnknownSources')
                    .replaceAll('{count}', '${report.unavailableSourceCount}'),
                key: const ValueKey('profit-unknown-sources'),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final group in ['product', 'category', 'day'])
                  ChoiceChip(
                    key: ValueKey('profit-group-$group'),
                    label: Text(
                      t.tr(switch (group) {
                        'product' => 'profitByProduct',
                        'category' => 'profitByCategory',
                        _ => 'profitByDay',
                      }),
                    ),
                    selected: _group == group,
                    onSelected: (_) => setState(() => _group = group),
                  ),
              ],
            ),
            if (report.currencies.isEmpty)
              CaveEmptyState(
                icon: Icons.inbox_outlined,
                title: t.tr('profitEmpty'),
              ),
            for (final currency in report.currencies)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        currency.currencyCode.trim().isEmpty
                            ? t.tr('recordedMissingCurrency')
                            : currency.currencyCode,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        t
                            .tr('recordedEntries')
                            .replaceAll('{count}', '${currency.sourceCount}'),
                      ),
                      if (currency.unknownCostCount > 0 ||
                          currency.estimatedCostCount > 0)
                        Text(
                          t.tr('recordedHistoricalCostUnavailable'),
                          key: ValueKey(
                            'profit-cost-unknown-${currency.currencyCode}',
                          ),
                        ),
                      if (!currency.complete)
                        Text(
                          t.tr('recordedProfitIncomplete'),
                          key: ValueKey(
                            'profit-incomplete-${currency.currencyCode}',
                          ),
                        ),
                      Wrap(
                        children: [
                          stat(
                            t.tr('profitSales'),
                            _amount(currency.currencyCode, currency.sales, t),
                            'profit-sales-${currency.currencyCode}',
                          ),
                          stat(
                            t.tr('profitCost'),
                            _amount(
                              currency.currencyCode,
                              currency.unknownCostCount == 0 &&
                                      currency.estimatedCostCount == 0
                                  ? currency.estimatedCost
                                  : null,
                              t,
                            ),
                            'profit-cost-${currency.currencyCode}',
                          ),
                          stat(
                            t.tr('profitProfit'),
                            _amount(currency.currencyCode, currency.profit, t),
                            'profit-gross-${currency.currencyCode}',
                          ),
                          stat(
                            t.tr('profitMargin'),
                            _margin(currency.profit, currency.sales, t),
                            'profit-margin-${currency.currencyCode}',
                          ),
                          stat(
                            t.tr('profitExpenses'),
                            _amount(
                              currency.currencyCode,
                              currency.expenses,
                              t,
                            ),
                            'profit-expenses-${currency.currencyCode}',
                          ),
                          stat(
                            t.tr('profitNet'),
                            _amount(
                              currency.currencyCode,
                              currency.netProfit,
                              t,
                            ),
                            'profit-net-${currency.currencyCode}',
                          ),
                        ],
                      ),
                      if (currency.estimatedCostCount > 0) ...[
                        Text(
                          t.tr('recordedProfitEstimateNotice'),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Wrap(
                          children: [
                            stat(
                              t.tr('recordedEstimatedCost'),
                              _amount(
                                currency.currencyCode,
                                currency.estimatedCost,
                                t,
                              ),
                              'profit-estimated-cost-${currency.currencyCode}',
                            ),
                            stat(
                              t.tr('recordedEstimatedProfit'),
                              _amount(
                                currency.currencyCode,
                                currency.estimatedProfit,
                                t,
                              ),
                              'profit-estimated-gross-${currency.currencyCode}',
                            ),
                            stat(
                              t.tr('recordedEstimatedNet'),
                              _amount(
                                currency.currencyCode,
                                currency.estimatedNetProfit,
                                t,
                              ),
                              'profit-estimated-net-${currency.currencyCode}',
                            ),
                          ],
                        ),
                      ],
                      _table(currency, t),
                    ],
                  ),
                ),
              ),
          ],
          Text(t.tr('recordedSavedDatesNotice')),
          if (_dates != null) ...[
            Text(
              _dates!.range == null
                  ? t.tr('recordedAllValidSavedDates')
                  : '${_dates!.range!.start.key} – ${_dates!.range!.end.key}',
              key: const ValueKey('profit-saved-range'),
            ),
            Text(
              t
                  .tr('recordedNoZoneSuffix')
                  .replaceAll('{count}', '${_dates!.noZoneSuffixEntryCount}'),
              key: const ValueKey('profit-date-no-zone'),
            ),
            if (_dates!.unassignedDateCount > 0) ...[
              Text(
                t
                    .tr('recordedUnassignedSavedDates')
                    .replaceAll('{count}', '${_dates!.unassignedDateCount}'),
                key: const ValueKey('profit-date-unassigned'),
              ),
              Text(
                t.tr('recordedDateSubsetNotice'),
                key: const ValueKey('profit-date-partial'),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _table(RecordedProfitCurrency currency, AppLocalizations t) {
    final rows = switch (_group) {
      'category' => currency.byCategory,
      'day' => currency.byDay,
      _ => currency.byProduct,
    };
    if (rows.isEmpty) return const SizedBox();
    String name(RecordedProfitRow row) =>
        _group == 'category'
            ? (row.key == 'none' || row.key == 'null'
                ? t.tr('profitNoCategory')
                : _categories[row.key] ?? row.name)
            : row.name;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columns: [
          DataColumn(label: Text(t.tr('profitCol_$_group'))),
          if (_group == 'product') DataColumn(label: Text(t.tr('profitQty'))),
          DataColumn(label: Text(t.tr('profitSales'))),
          DataColumn(label: Text(t.tr('profitProfit'))),
          DataColumn(label: Text(t.tr('profitMargin'))),
          DataColumn(label: Text(t.tr('recordedEstimatedCost'))),
          DataColumn(label: Text(t.tr('recordedEstimatedProfit'))),
        ],
        rows: [
          for (final row in rows)
            DataRow(
              cells: [
                DataCell(Text(name(row))),
                if (_group == 'product')
                  DataCell(
                    Text(
                      row.quantity == null
                          ? t.tr('recordedUnavailable')
                          : '${row.quantity}',
                    ),
                  ),
                DataCell(
                  Text(
                    _amount(currency.currencyCode, row.sales, t),
                    textDirection: TextDirection.ltr,
                  ),
                ),
                DataCell(
                  Text(
                    _amount(currency.currencyCode, row.profit, t),
                    textDirection: TextDirection.ltr,
                  ),
                ),
                DataCell(Text(_margin(row.profit, row.sales, t))),
                DataCell(
                  Text(
                    _amount(
                      currency.currencyCode,
                      row.estimatedCostCount > 0 ? row.estimatedCost : null,
                      t,
                    ),
                    textDirection: TextDirection.ltr,
                  ),
                ),
                DataCell(
                  Text(
                    _amount(
                      currency.currencyCode,
                      row.estimatedCostCount > 0 ? row.estimatedProfit : null,
                      t,
                    ),
                    textDirection: TextDirection.ltr,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
