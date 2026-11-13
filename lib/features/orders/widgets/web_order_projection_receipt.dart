import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:cave_restaurants/core/services/web_order_projection_store.dart';

/// A saved, read-only Shops receipt. No conversion, collection, return, stock,
/// print or checkout callback is exposed. Route/authentication remain external.
class WebOrderProjectionReceipt extends StatelessWidget {
  const WebOrderProjectionReceipt({super.key, required this.projection});
  final WebOrderReceiptProjection projection;

  @override
  Widget build(BuildContext context) {
    final ar = Localizations.localeOf(context).languageCode == 'ar';
    String tr(String en, String arabic) => ar ? arabic : en;
    Map<String, dynamic>? receipt;
    Map<String, dynamic>? order;
    try {
      receipt =
          jsonDecode(projection.acknowledgementJson) as Map<String, dynamic>;
      order = receipt['order'] as Map<String, dynamic>;
      if (receipt['protocol'] != webOrderProjectionProtocol ||
          receipt['receiptId'] != projection.receiptId ||
          receipt['canFinalize'] != false ||
          receipt['economicOwner'] != 'shops-original-order' ||
          receipt['stockAction'] != 'none' ||
          receipt['paymentAction'] != 'none' ||
          receipt['bookkeepingAction'] != 'none' ||
          order['items'] is! List ||
          order['currency'] is! String ||
          order['currencyDecimalPlaces'] is! int ||
          (order['currencyDecimalPlaces'] as int) < 0 ||
          (order['currencyDecimalPlaces'] as int) > 4) {
        order = null;
      }
    } catch (_) {
      order = null;
    }
    if (order == null) {
      return Text(
        tr(
          'Saved receipt unavailable.',
          'النسخة المحفوظة من الإيصال غير متاحة.',
        ),
      );
    }
    final snapshot = order;
    final places = snapshot['currencyDecimalPlaces'] as int;
    String amount(Object? value) =>
        value is num && value.isFinite && value >= 0
            ? '${value.toStringAsFixed(places)} ${snapshot['currency']}'
            : tr('Unavailable', 'غير متاح');
    Widget fact(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelLarge),
          Text(value),
        ],
      ),
    );
    final status = switch (snapshot['status']) {
      'paid' => tr('Paid', 'مدفوع'),
      'partially_paid' => tr('Partially paid', 'مدفوع جزئياً'),
      'unpaid' => tr('Unpaid', 'غير مدفوع'),
      _ => tr('Unavailable', 'غير متاح'),
    };
    return Directionality(
      textDirection: ar ? TextDirection.rtl : TextDirection.ltr,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      tr('Original Cave Shops order', 'طلب متاجر كهف الأصلي'),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      tr(
                        'Read-only saved copy. This is not a new POS sale. Stock, payments and accounting remain with the original Shops order.',
                        'نسخة محفوظة للقراءة فقط، وليست عملية بيع جديدة في نقطة المبيع. يبقى المخزون والدفع والمحاسبة مرتبطاً بطلب المتجر الأصلي.',
                      ),
                    ),
                    const SizedBox(height: 12),
                    fact(
                      tr('Original invoice', 'الفاتورة الأصلية'),
                      snapshot['invoiceId'] is String &&
                              (snapshot['invoiceId'] as String).isNotEmpty
                          ? snapshot['invoiceId'] as String
                          : tr('Not assigned', 'غير محددة'),
                    ),
                    fact(
                      tr('Saved payment status', 'حالة الدفع المحفوظة'),
                      status,
                    ),
                    const Divider(height: 24),
                    Text(
                      tr('Original order items', 'منتجات الطلب الأصلي'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    for (final raw in snapshot['items'] as List)
                      if (raw is Map)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                raw['productName'] is String
                                    ? raw['productName'] as String
                                    : tr('Product', 'منتج'),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${tr('Quantity', 'الكمية')}: ${raw['quantity']} · ${amount(raw['total'])}',
                              ),
                            ],
                          ),
                        ),
                    const Divider(height: 24),
                    fact(
                      tr('Original total', 'الإجمالي الأصلي'),
                      amount(snapshot['totalAmount']),
                    ),
                    fact(
                      tr('Recorded paid', 'المبلغ المدفوع المحفوظ'),
                      amount(snapshot['paidAmount']),
                    ),
                    fact(
                      tr('Recorded due', 'المبلغ المستحق المحفوظ'),
                      amount(snapshot['dueAmount']),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      tr(
                        'Amounts reflect the saved snapshot, not a new charge or a live balance.',
                        'تعكس المبالغ النسخة المحفوظة، وليست رسوماً جديدة أو رصيداً مباشراً.',
                      ),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
