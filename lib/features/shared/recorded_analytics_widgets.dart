// Display-only recorded analytics. No current rates, currency settings,
// inferred precision or scalar monetary totals enter these widgets.
import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/services/analytics_service.dart';

String recordedCodeLabel(String code, AppLocalizations t) =>
    code.trim().isEmpty ? t.tr('recordedMissingCurrency') : code;
String _keyCode(String code) => code.trim().isEmpty ? 'missing' : code;

class RecordedCurrencyCard extends StatelessWidget {
  const RecordedCurrencyCard({
    super.key,
    required this.totals,
    required this.prefix,
    this.fields = const ['revenue', 'paid', 'due'],
  });
  final RecordedCurrencyTotals totals;
  final String prefix;
  final List<String> fields;
  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final code = totals.currencyCode, keyCode = _keyCode(totals.currencyCode);
    final amounts = {
      'revenue': totals.revenue,
      'paid': totals.paid,
      'due': totals.due,
      'discount': totals.discount,
      'tax': totals.tax,
    };
    final usable = totals.available && fields.every((f) => amounts[f] != null);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              recordedCodeLabel(code, t),
              key: ValueKey('$prefix-currency-$keyCode'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              t
                  .tr('recordedEntries')
                  .replaceAll('{count}', '${totals.entryCount}'),
            ),
            if (usable)
              Wrap(
                spacing: 20,
                runSpacing: 8,
                children: [
                  for (final field in fields)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t.tr(field == 'due' ? 'outstanding' : field)),
                        Text(
                          '$code ${amounts[field]}',
                          key: ValueKey('$prefix-$field-$keyCode'),
                          textDirection: TextDirection.ltr,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ],
                    ),
                ],
              )
            else
              Text(
                t
                    .tr('recordedMoneyUnavailable')
                    .replaceAll('{count}', '${totals.unavailableCount}'),
                key: ValueKey('$prefix-unavailable-$keyCode'),
              ),
          ],
        ),
      ),
    );
  }
}

class RecordedPeriodPanel extends StatelessWidget {
  const RecordedPeriodPanel({
    super.key,
    required this.period,
    required this.prefix,
    this.showMethods = false,
    this.revenueOnly = false,
    this.savedDates,
  });
  final RecordedPeriod period;
  final RecordedSavedDatePeriod? savedDates;
  final String prefix;
  final bool showMethods, revenueOnly;
  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.tr('recordedAmountsNotice')),
        if (savedDates != null) ...[
          Text(
            t.tr('recordedSavedDatesNotice'),
            key: ValueKey('$prefix-saved-dates-notice'),
          ),
          Text(
            '${savedDates!.range.start.key} - ${savedDates!.range.end.key}',
            key: ValueKey('$prefix-saved-date-range'),
            textDirection: TextDirection.ltr,
          ),
          Text(
            t
                .tr('recordedDateCount')
                .replaceAll('{count}', '${savedDates!.range.dateCount}'),
            key: ValueKey('$prefix-saved-date-count'),
          ),
          if (savedDates!.noZoneSuffixEntryCount > 0)
            Text(
              t
                  .tr('recordedNoZoneSuffix')
                  .replaceAll(
                    '{count}',
                    '${savedDates!.noZoneSuffixEntryCount}',
                  ),
              key: ValueKey('$prefix-no-zone'),
            ),
        ],
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${t.tr('salesCount2')}: '),
                Text(
                  '${period.saleCount}',
                  key: ValueKey('$prefix-sale-count'),
                ),
              ],
            ),
            Text(
              t
                  .tr('recordedReturns')
                  .replaceAll('{count}', '${period.returnCount}'),
            ),
          ],
        ),
        if (period.undatedEntryCount > 0)
          Text(
            t
                .tr(
                  savedDates == null
                      ? 'recordedUndated'
                      : 'recordedUnassignedSavedDates',
                )
                .replaceAll('{count}', '${period.undatedEntryCount}'),
            key: ValueKey('$prefix-undated'),
          ),
        if (period.entryCount == 0)
          Text(t.tr('noData'), key: ValueKey('$prefix-empty')),
        for (final totals in period.currencies)
          RecordedCurrencyCard(
            totals: totals,
            prefix: prefix,
            fields:
                revenueOnly
                    ? const ['revenue']
                    : const ['revenue', 'paid', 'due'],
          ),
        const SizedBox(height: 16),
        Text(
          t.tr(
            savedDates == null ? 'dailyRevenue' : 'recordedRevenueBySavedDate',
          ),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        for (final totals in period.currencies)
          if (totals.available && period.undatedEntryCount == 0)
            RecordedDailyChart(period: period, totals: totals, prefix: prefix),
        if (showMethods) ...[
          const SizedBox(height: 16),
          Text(
            t.tr('recordedMethodRevenue'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          // Signed sale/return revenue by method, not physical cash/tender flow.
          for (var i = 0; i < period.methods.length; i++) ...[
            Text(
              period.methods[i].method,
              key: ValueKey('$prefix-method-$i'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final totals in period.methods[i].currencies)
              RecordedCurrencyCard(
                totals: totals,
                prefix: '$prefix-method-$i',
                fields: const ['revenue'],
              ),
          ],
        ],
      ],
    );
  }
}

class RecordedDailyChart extends StatelessWidget {
  const RecordedDailyChart({
    super.key,
    required this.period,
    required this.totals,
    required this.prefix,
  });
  final RecordedPeriod period;
  final RecordedCurrencyTotals totals;
  final String prefix;
  @override
  Widget build(BuildContext context) {
    final points = <({String day, String exact, double geometry})>[];
    // Suppress the complete series on any period conflict, never bridge a bad
    // observation or replace an unavailable day with a zero.
    if (!totals.available || period.undatedEntryCount > 0) {
      return const SizedBox();
    }
    for (final day in period.daily) {
      for (final group in day.currencies) {
        if (group.currencyCode != totals.currencyCode) continue;
        final raw = group.revenue;
        final geometry = raw == null ? null : double.tryParse(raw);
        if (!group.available || geometry == null || !geometry.isFinite) {
          return const SizedBox();
        }
        points.add((day: day.day, exact: raw!, geometry: geometry));
      }
    }
    if (points.isEmpty) return const SizedBox();
    final values = [0.0, ...points.map((p) => p.geometry)];
    final min = values.reduce((a, b) => a < b ? a : b);
    final max = values.reduce((a, b) => a > b ? a : b);
    final extent = max - min, code = totals.currencyCode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(code, textDirection: TextDirection.ltr),
        SizedBox(
          height: 220,
          child: LineChart(
            key: ValueKey('$prefix-chart-${_keyCode(code)}'),
            LineChartData(
              minY: min == max ? min - 1 : min,
              maxY: min == max ? max + 1 : max,
              gridData: FlGridData(
                horizontalInterval: extent > 0 ? extent / 4 : 1,
              ),
              titlesData: const FlTitlesData(show: false),
              lineBarsData: [
                LineChartBarData(
                  isCurved: false,
                  spots: [
                    for (var i = 0; i < points.length; i++)
                      FlSpot(i.toDouble(), points[i].geometry),
                  ],
                  dotData: const FlDotData(show: true),
                ),
              ],
              lineTouchData: LineTouchData(
                touchTooltipData: LineTouchTooltipData(
                  getTooltipColor:
                      (_) =>
                          Theme.of(context).colorScheme.surfaceContainerHighest,
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                  getTooltipItems:
                      (spots) => [
                        for (final spot in spots)
                          LineTooltipItem(
                            '${points[spot.spotIndex].day}\n$code ${points[spot.spotIndex].exact}',
                            TextStyle(
                              color: Theme.of(context).colorScheme.onSurface,
                            ),
                          ),
                      ],
                ),
              ),
            ),
          ),
        ),
        // Exact source-derived values remain accessible without hover or charts.
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            for (final point in points)
              Text(
                '${point.day} · $code ${point.exact}',
                key: ValueKey('$prefix-day-${point.day}-${_keyCode(code)}'),
                textDirection: TextDirection.ltr,
              ),
          ],
        ),
      ],
    );
  }
}

class RecordedLeadersPanel extends StatelessWidget {
  const RecordedLeadersPanel({
    super.key,
    required this.leaders,
    required this.prefix,
  });
  final RecordedLeaders leaders;
  final String prefix;
  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          t.tr('recordedAllTime'),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (leaders.incompleteImportedCount > 0)
          Text(
            t
                .tr('recordedImportedUnavailable')
                .replaceAll('{count}', '${leaders.incompleteImportedCount}'),
            key: ValueKey('$prefix-imported-unavailable'),
          ),
        if (leaders.unavailableProductCount > 0)
          Text(
            t
                .tr('recordedProductsUnavailable')
                .replaceAll('{count}', '${leaders.unavailableProductCount}'),
            key: ValueKey('$prefix-products-unavailable'),
          ),
        Text(
          t.tr('topProducts'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        Text(t.tr('recordedLineRevenue')),
        for (final product in leaders.products) ...[
          Text(product.name),
          if (!product.aggregationComplete)
            Text(
              t.tr('recordedProductAggregationIncomplete'),
              key: ValueKey('$prefix-product-${product.identity}-incomplete'),
            ),
          Text(
            product.quantity == null
                ? t
                    .tr('recordedQuantityUnavailable')
                    .replaceAll(
                      '{count}',
                      '${product.unavailableQuantityCount}',
                    )
                : '${t.tr('qty')}: ${product.quantity}',
            key: ValueKey('$prefix-product-${product.identity}-quantity'),
          ),
          for (final totals in product.currencies)
            RecordedCurrencyCard(
              totals: totals,
              prefix: '$prefix-product-${product.identity}',
              fields: const ['revenue'],
            ),
        ],
        const SizedBox(height: 16),
        Text(
          t.tr('topCustomers'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        for (final currency in leaders.customers)
          Column(
            key: ValueKey(
              '$prefix-customer-currency-${_keyCode(currency.currencyCode)}',
            ),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(recordedCodeLabel(currency.currencyCode, t)),
              if (!currency.rankingAvailable)
                Text(
                  t
                      .tr('recordedRankingUnavailable')
                      .replaceAll('{count}', '${currency.unavailableCount}'),
                  key: ValueKey(
                    '$prefix-ranking-unavailable-${_keyCode(currency.currencyCode)}',
                  ),
                ),
              for (final customer in currency.customers) ...[
                Text(
                  currency.rankingAvailable && customer.rank != null
                      ? '${customer.rank}. ${customer.name}'
                      : customer.name,
                ),
                RecordedCurrencyCard(
                  totals: customer.totals,
                  prefix: '$prefix-customer-${customer.customerId}',
                  fields: const ['revenue'],
                ),
              ],
            ],
          ),
      ],
    );
  }
}
