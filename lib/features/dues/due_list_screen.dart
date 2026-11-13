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
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/responsive_page_header.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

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

    final amountCtrl = TextEditingController(
      text: formatAmount(
        sale.dueAmount,
        decimalPlaces: sale.currencyDecimalPlaces,
        currency: currencyByCode(
          ref.read(currencyListProvider).valueOrNull ?? const [],
          sale.currencyCode,
        ),
      ),
    );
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
                          '${t.tr('outstanding')}: ${formatMoney(sale.dueAmount, currencyByCode(ref.read(currencyListProvider).valueOrNull ?? const [], sale.currencyCode), code: sale.currencyCode, decimalPlaces: sale.currencyDecimalPlaces)}',
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: amountCtrl,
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

      if (result != true) return;

      final amount = double.tryParse(amountCtrl.text) ?? 0;
      if (!amount.isFinite || amount <= 0) {
        if (mounted) CaveToast.show(context, t.tr('paymentBalanceChanged'));
        return;
      }

      final paymentId = await ref
          .read(orderServiceProvider)
          .recordDuePayment(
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
        ref
            .read(cloudSyncServiceProvider)
            .pushDuePaymentToCloud(
              orderId: sale.id,
              localPaymentId: paymentId,
              amount: amount,
              method: method,
              userId: user.id,
            ),
      );

      ref.invalidate(dueOrdersProvider);
      ref.invalidate(orderListProvider);

      if (mounted) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('paymentRecorded'),
        );
      }
    } on StateError catch (error) {
      ref.invalidate(dueOrdersProvider);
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
    } finally {
      amountCtrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final money = ref.watch(moneyFormatterProvider);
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

                final totalDue = sales.fold<double>(
                  0,
                  (s, e) => s + e.dueAmount,
                );

                return Column(
                  children: [
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 24),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: CaveTone.error(Theme.of(context).brightness).bg,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.money_off, color: CaveStatus.error),
                          const SizedBox(width: 12),
                          Text(
                            '${t.tr('totalOutstanding')}: ${money(totalDue)}',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: CaveStatus.error,
                            ),
                          ),
                          const Spacer(),
                          Text('${sales.length} ${t.tr('ordersCount')}'),
                        ],
                      ),
                    ),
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
                                        DataCell(LtrText(s.receiptNumber)),
                                        DataCell(
                                          Text(formatDateTime(s.createdAt)),
                                        ),
                                        DataCell(Text(money(s.totalAmount))),
                                        DataCell(Text(money(s.paidAmount))),
                                        DataCell(
                                          Text(
                                            money(s.dueAmount),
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
