import 'package:cave_restaurants/core/utils/order_date_time.dart';
import 'dart:async';
import 'package:cave_restaurants/features/shared/cloud_error.dart';
import 'package:uuid/uuid.dart';
import 'package:cave_restaurants/core/utils/single_flight_action.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/features/shared/table_scroll_view.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/utils/saved_money.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/responsive_page_header.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

// The callback belongs to the provider scope, not a particular screen. A
// completed payment still invalidates live caches after navigation, but never
// accesses a disposed WidgetRef or a destroyed provider scope.
final _duePaymentRefreshProvider = Provider<_DuePaymentRefresh>((ref) {
  final refresh = _DuePaymentRefresh(() {
    ref.invalidate(dueOrdersProvider);
    ref.invalidate(localOrderDataProvider);
  });
  ref.onDispose(refresh.dispose);
  return refresh;
});

class _DuePaymentRefresh {
  _DuePaymentRefresh(this._invalidate);
  final void Function() _invalidate;
  bool _active = true;
  void dispose() => _active = false;
  void refresh() {
    if (_active) _invalidate();
  }
}

class DueListScreen extends ConsumerStatefulWidget {
  const DueListScreen({super.key});

  @override
  ConsumerState<DueListScreen> createState() => _DueListScreenState();
}

class _DueListScreenState extends ConsumerState<DueListScreen> {
  late final _paymentFlight = SingleFlightAction(
    onChanged: () {
      if (mounted) setState(() {});
    },
  );
  Future<void> _payDue(OrderEntity sale) =>
      _paymentFlight.run(() => _collectDue(sale));

  Future<void> _collectDue(OrderEntity sale) async {
    final operationId = const Uuid().v4();
    final user = ref.read(currentUserProvider);
    if (user == null) return;
    final t = AppLocalizations.of(context);
    final refresh = ref.read(_duePaymentRefreshProvider);

    final precision = _duePrecision(sale);
    final label = _dueLabel(sale, t);
    final notice = _dueNotice(sale, precision, t);
    // Editing a payment must start from the recorded debt, not today's format.
    // The payment service remains responsible for validating settlement.
    var amountText = precision.formatNumber(sale.dueAmount);
    String method = 'cash';

    try {
      final result = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => StatefulBuilder(
              builder:
                  (ctx, setDialogState) => AlertDialog(
                    title: Text(t.tr('recordPayment')),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('${t.tr('receipt')}: ${sale.receiptNumber}'),
                        Text(
                          '${t.tr('outstanding')}: $label ${precision.formatNumber(sale.dueAmount)}',
                        ),
                        if (notice.isNotEmpty) Text(notice),
                        const SizedBox(height: 16),
                        TextFormField(
                          initialValue: amountText,
                          onChanged: (value) => amountText = value,
                          decoration: InputDecoration(
                            labelText: t.tr('amountToPay'),
                          ),
                          keyboardType: TextInputType.number,
                        ),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          initialValue: method,
                          decoration: InputDecoration(
                            labelText: t.tr('method'),
                          ),
                          items: [
                            DropdownMenuItem(
                              value: 'cash',
                              child: Text(t.tr('cash')),
                            ),
                            DropdownMenuItem(
                              value: 'card',
                              child: Text(t.tr('card')),
                            ),
                            // A customer settling a due by Whish transfer.
                            DropdownMenuItem(
                              value: 'whish',
                              child: Text(t.tr('whish')),
                            ),
                          ],
                          onChanged:
                              (v) => setDialogState(() => method = v ?? 'cash'),
                        ),
                      ],
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: Text(t.tr('cancel')),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(t.tr('pay')),
                      ),
                    ],
                  ),
            ),
      );

      if (result != true ||
          !mounted ||
          !identical(user, ref.read(currentUserProvider))) {
        return;
      }

      final amount = double.tryParse(amountText) ?? 0;
      if (!amount.isFinite || amount <= 0) {
        if (mounted) CaveToast.show(context, t.tr('paymentBalanceChanged'));
        return;
      }

      final orders = ref.read(orderServiceProvider);
      final cloud = ref.read(cloudSyncServiceProvider);
      final paymentId = await orders.recordDuePayment(
        orderId: sale.id,
        operationId: operationId,
        amount: amount,
        method: method,
        userId: user.id,
      );

      // Best-effort: reflect this payment in the cloud order's payment
      // history (and the linked customer's balance) if cloud sync is set up.
      // Never blocks the UI on network - the local record is already saved.
      unawaited(
        cloud.pushDuePaymentToCloud(
          orderId: sale.id,
          localPaymentId: paymentId,
          amount: amount,
          method: method,
          userId: user.id,
        ),
      );

      refresh.refresh();

      if (mounted) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('paymentRecorded'),
        );
      }
    } on StateError catch (error) {
      refresh.refresh();
      if (mounted) {
        CaveToast.show(
          context,
          error.toString().contains('CURRENCY_RECONCILIATION_REQUIRED') ||
                  error.toString().contains('RETURNED_SALE_IMMUTABLE')
              ? cloudErrorText(t, error)
              : t.tr('paymentBalanceChanged'),
        );
      }
    } on ArgumentError {
      if (mounted) CaveToast.show(context, t.tr('paymentBalanceChanged'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final duesAsync = ref.watch(dueOrdersProvider);
    final t = AppLocalizations.of(context);

    return AppShell(
      currentRoute: Routes.dues,
      body: Column(
        children: [
          ResponsivePageHeader(title: t.tr('dueList')),
          const SizedBox(height: 12),
          Expanded(
            child: duesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error:
                  (e, _) => CaveEmptyState(
                    icon: Icons.error_outline,
                    title: '${t.tr('error')}: $e',
                  ),
              data: (sales) {
                if (sales.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.check_circle,
                          size: 64,
                          color: CaveStatus.success,
                        ),
                        const SizedBox(height: 12),
                        Text(t.tr('noDues')),
                      ],
                    ),
                  );
                }

                return Column(
                  children: [
                    _SavedDueSummary(sales: sales),
                    const SizedBox(height: 12),
                    Expanded(
                      child: TableScrollView(
                        child: DataTable(
                          columns: [
                            DataColumn(label: Text(t.tr('receipt'))),
                            DataColumn(label: Text(t.tr('date'))),
                            DataColumn(
                              label: Text(t.tr('total')),
                              numeric: true,
                            ),
                            DataColumn(
                              label: Text(t.tr('paid')),
                              numeric: true,
                            ),
                            DataColumn(label: Text(t.tr('due')), numeric: true),
                            DataColumn(label: Text(t.tr('actions'))),
                          ],
                          rows:
                              sales
                                  .map(
                                    (s) => DataRow(
                                      cells: [
                                        DataCell(
                                          Tooltip(
                                            message: _dueNotice(
                                              s,
                                              _duePrecision(s),
                                              t,
                                            ),
                                            child: LtrText(s.receiptNumber),
                                          ),
                                        ),
                                        DataCell(
                                          Text(
                                            formatOrderDateTime(s.createdAt),
                                          ),
                                        ),
                                        DataCell(
                                          LtrText(
                                            '${_dueLabel(s, t)} ${_duePrecision(s).formatNumber(s.totalAmount)}',
                                          ),
                                        ),
                                        DataCell(
                                          LtrText(
                                            '${_dueLabel(s, t)} ${_duePrecision(s).formatNumber(s.paidAmount)}',
                                          ),
                                        ),
                                        DataCell(
                                          LtrText(
                                            '${_dueLabel(s, t)} ${_duePrecision(s).formatNumber(s.dueAmount)}',
                                            style: const TextStyle(
                                              color: CaveStatus.error,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                        DataCell(
                                          FilledButton(
                                            onPressed:
                                                _paymentFlight.busy
                                                    ? null
                                                    : () => _payDue(s),
                                            child: Text(t.tr('pay')),
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                  .toList(),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

SavedMoneyPrecision _duePrecision(OrderEntity sale) => SavedMoneyPrecision(
  sale.currencyDecimalPlaces,
  [sale.totalAmount, sale.paidAmount, sale.dueAmount],
);
String _dueLabel(OrderEntity sale, AppLocalizations t) =>
    sale.currencyCode.trim().isEmpty
        ? t.tr('historyCurrencyMissing')
        : sale.currencyCode;
String _dueNotice(
  OrderEntity sale,
  SavedMoneyPrecision precision,
  AppLocalizations t,
) =>
    !precision.hasFiniteAmounts
        ? t.tr('historyInvalidAmounts')
        : !precision.usable
        ? t.tr('historyRawAmounts')
        : sale.currencyCode.trim().isEmpty
        ? t.tr('historyCurrencyMissingNotice')
        : '';

/// No FX inference: only compatible recorded units can share a total.
class _SavedDueSummary extends StatelessWidget {
  const _SavedDueSummary({required this.sales});
  final List<OrderEntity> sales;
  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final groups = <String, List<OrderEntity>>{};
    var missing = 0;
    for (final sale in sales) {
      if (sale.currencyCode.trim().isEmpty) {
        missing++;
      } else {
        (groups[sale.currencyCode] ??= []).add(sale);
      }
    }
    var incomplete = missing > 0;
    final rows = <Widget>[];
    for (final group in groups.entries) {
      final places = group.value.first.currencyDecimalPlaces;
      final compatible = group.value.every(
        (s) => s.currencyDecimalPlaces == places && _duePrecision(s).usable,
      );
      final total =
          compatible
              ? sumSavedMoney(group.value.map((s) => s.dueAmount), places)
              : null;
      incomplete |= total == null;
      rows.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                t
                    .tr('historyCurrencyOrders')
                    .replaceAll('{code}', group.key)
                    .replaceAll('{count}', '${group.value.length}'),
              ),
              if (total != null)
                LtrText(
                  '${group.key} $total',
                  key: ValueKey('dues-total-${group.key}'),
                )
              else
                Text(
                  t.tr('historyTotalsUnavailable'),
                  key: ValueKey('dues-unavailable-${group.key}'),
                ),
            ],
          ),
        ),
      );
    }
    if (missing > 0) {
      rows.add(
        Text(
          t
              .tr('historyCurrencyOrders')
              .replaceAll('{code}', t.tr('historyCurrencyMissing'))
              .replaceAll('{count}', '$missing'),
        ),
      );
    }
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 24),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: CaveTone.error(Theme.of(context).brightness).bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 160),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${t.tr('totalOutstanding')} · ${sales.length} ${t.tr('ordersCount')}',
              ),
              Text(t.tr('historyRecordedTotals')),
              if (sales.any((s) => !_duePrecision(s).hasFiniteAmounts))
                Text(t.tr('historyInvalidAmounts'))
              else if (sales.any((s) => !_duePrecision(s).usable))
                Text(t.tr('historyRawAmounts')),
              if (incomplete)
                Text(
                  t.tr('historyTotalsIncomplete'),
                  key: const ValueKey('dues-incomplete-totals'),
                ),
              ...rows,
            ],
          ),
        ),
      ),
    );
  }
}
