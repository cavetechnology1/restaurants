import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/sale_return_service.dart';

Future<void> showSaleReturnDialog(BuildContext context, OrderEntity sale) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ReturnDialog(sale: sale),
    );

class _ReturnDialog extends ConsumerStatefulWidget {
  const _ReturnDialog({required this.sale});
  final OrderEntity sale;
  @override
  ConsumerState<_ReturnDialog> createState() => _ReturnDialogState();
}

class _ReturnDialogState extends ConsumerState<_ReturnDialog> {
  late final service = SaleReturnService(
    cloud: ref.read(cloudSyncServiceProvider),
  );
  final operation = 'return_${const Uuid().v4()}';
  final reason = TextEditingController();
  final qty = <int, TextEditingController>{};
  final restock = <int, bool>{};
  List<OrderItemEntity> items = [];
  List<Map<String, Object?>> history = [];
  Map<int, double> returned = {};
  ReturnQuote? quote;
  bool busy = false, ready = false;
  String method = 'cash';
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    reason.dispose();
    for (final c in qty.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> load() async {
    try {
      final loaded = await ref
          .read(orderServiceProvider)
          .getItems(widget.sale.id);
      final previous = await service.history(widget.sale.id);
      final previousQuantities = await service.returnedQuantities(
        widget.sale.id,
      );
      if (!mounted) return;
      setState(() {
        items = loaded;
        history = previous;
        returned = previousQuantities;
        ready = true;
        for (final item in items) {
          qty[item.id] = TextEditingController(text: '0');
          restock[item.id] = false;
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          error = '$e';
          ready = true;
        });
      }
    }
  }

  List<ReturnLine> lines() => [
    for (final item in items)
      if ((double.tryParse(
                qty[item.id]!.text.trim().isEmpty ? '0' : qty[item.id]!.text,
              ) ??
              double.nan) !=
          0)
        ReturnLine(
          item.id,
          double.tryParse(qty[item.id]!.text) ?? double.nan,
          restock: restock[item.id]!,
        ),
  ];
  Future<void> preview() async {
    setState(() {
      busy = true;
      error = null;
      quote = null;
    });
    try {
      final result = await service.quote(
        actorId: ref.read(currentUserProvider)!.id,
        orderId: widget.sale.id,
        lines: lines(),
      );
      if (mounted) setState(() => quote = result);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> record() async {
    if (busy || quote == null) return;
    setState(() {
      busy = true;
      error = null;
    });
    final t = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('returnConfirmTitle')),
            content: Text(
              '${t.tr('returnConfirm')}\n${quote!.amount} ${widget.sale.currencyCode}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.tr('confirm')),
              ),
            ],
          ),
    );
    if (!mounted) return;
    if (confirmed != true) {
      setState(() => busy = false);
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await service.record(
        operationId: operation,
        actorId: ref.read(currentUserProvider)!.id,
        orderId: widget.sale.id,
        lines: lines(),
        reason: reason.text,
        method: method,
        expectedAmount: quote!.amount,
      );
      ref.invalidate(localOrderDataProvider);
      ref.invalidate(productListProvider);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final message = switch (error) {
      final String e when e.contains('RETURN_PENDING') => 'returnPending',
      final String e when e.contains('RETURN_ORIGINAL_SYNC_REQUIRED') =>
        'returnOriginalSync',
      final String e
          when e.contains('RETURN_RESTOCK_PROOF_REQUIRED') ||
              e.contains('RETURN_STOCK_SCOPE_CHANGED') =>
        'returnRestockUnavailable',
      final String e when e.contains('SHOP_OWNER_REQUIRED') =>
        'returnOwnerOnly',
      final String e when e.contains('RETURN_BACKEND_REQUIRED') =>
        'returnBackendRequired',
      final String e when e.contains('RETURN_QUANTITY_EXCEEDED') =>
        'returnQuantityExceeded',
      final String e when e.contains('RETURN_RESTOCK_NOT_AVAILABLE') =>
        'returnRestockUnavailable',
      final String e when e.contains('INVENTORY_NOT_ALLOWED') =>
        'returnOwnerOnly',
      final String e when e.contains('RETURN_SALE_REVIEW_REQUIRED') =>
        'returnReviewRequired',
      _ => 'returnInvalid',
    };
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text('${t.tr('returnTitle')} · ${widget.sale.receiptNumber}'),
        content: SizedBox(
          width: 620,
          child:
              !ready
                  ? const Center(child: CircularProgressIndicator())
                  : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t.tr('returnScope')),
                        const SizedBox(height: 12),
                        for (final r in history)
                          Text(
                            '${r['created_at']} · ${r['amount']} ${r['currency_code']} · ${r['reason']} · #${r['id']}',
                          ),
                        for (final item in items)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${item.productName} · ${t.tr('returnOriginallySold')}: ${item.qty} · ${t.tr('returnRemaining')}: ${item.qty - (returned[item.id] ?? 0)}',
                                ),
                                TextField(
                                  controller: qty[item.id],
                                  enabled: !busy,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                  decoration: InputDecoration(
                                    labelText: t.tr('returnQuantity'),
                                  ),
                                  onChanged:
                                      (_) => setState(() => quote = null),
                                ),
                                CheckboxListTile(
                                  contentPadding: EdgeInsets.zero,
                                  value: restock[item.id],
                                  title: Text(t.tr('returnRestock')),
                                  onChanged:
                                      busy
                                          ? null
                                          : (v) => setState(() {
                                            restock[item.id] = v ?? false;
                                            quote = null;
                                          }),
                                ),
                              ],
                            ),
                          ),
                        TextField(
                          controller: reason,
                          enabled: !busy,
                          decoration: InputDecoration(
                            labelText: t.tr('invReason'),
                          ),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: method,
                          decoration: InputDecoration(
                            labelText: t.tr('returnMethod'),
                          ),
                          items: [
                            DropdownMenuItem(
                              value: 'cash',
                              child: Text(t.tr('returnCash')),
                            ),
                            DropdownMenuItem(
                              value: 'manual',
                              child: Text(t.tr('returnManual')),
                            ),
                          ],
                          onChanged:
                              busy
                                  ? null
                                  : (v) => setState(() => method = v ?? 'cash'),
                        ),
                        if (quote != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Text(
                              '${t.tr('returnCredit')}: ${quote!.amount} ${widget.sale.currencyCode}',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                        if (error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(t.tr(message)),
                          ),
                        if (busy) const LinearProgressIndicator(),
                      ],
                    ),
                  ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(t.tr('close')),
          ),
          OutlinedButton(
            onPressed: busy ? null : preview,
            child: Text(t.tr('returnPreview')),
          ),
          FilledButton(
            onPressed: busy || quote == null ? null : record,
            child: Text(t.tr('returnRecord')),
          ),
        ],
      ),
    );
  }
}
