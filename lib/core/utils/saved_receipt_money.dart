import 'package:cave_restaurants/core/models/entities.dart';
import 'saved_money.dart';

/// Display-only immutable receipt input. No current currency rows, conversion,
/// persistence or output side effects. Foreign tenders have no saved precision.
class SavedReceiptMoney {
  SavedReceiptMoney({
    required this.sale,
    required Iterable<OrderItemEntity> items,
    required Iterable<OrderTenderEntity> tenders,
  }) : items = List<OrderItemEntity>.unmodifiable(items),
       tenders = List<OrderTenderEntity>.unmodifiable(tenders);

  final OrderEntity sale;
  final List<OrderItemEntity> items;
  final List<OrderTenderEntity> tenders;
  late final precision = SavedMoneyPrecision(sale.currencyDecimalPlaces, [
    sale.subtotal,
    sale.discountAmount,
    sale.taxAmount,
    sale.serviceCharge,
    sale.totalAmount,
    sale.paidAmount,
    sale.dueAmount,
    for (final item in items) ...[item.unitPrice, item.lineTotal],
    for (final tender in tenders)
      if (_sameRecordedCurrency(tender.currencyCode)) tender.amount,
  ]);
  late final valid =
      precision.hasFiniteAmounts &&
      sale.serviceChargePercent.isFinite &&
      items.every((item) => item.qty.isFinite) &&
      tenders.every(
        (tender) => tender.amount.isFinite && tender.amountInBase.isFinite,
      );
  bool get missingCurrency => sale.currencyCode.trim().isEmpty;
  bool _sameRecordedCurrency(String code) =>
      !missingCurrency && code == sale.currencyCode;
  bool get hasUnqualifiedTenders =>
      tenders.any((tender) => !_sameRecordedCurrency(tender.currencyCode));

  // A missing sale code does not invalidate its own saved precision, but
  // matching blank codes do not establish a tender's currency identity.
  String format(
    double amount,
    String code, {
    bool withCode = true,
    bool tender = false,
    String missingCurrencyLabel = 'Currency not recorded',
  }) {
    if (!valid || !amount.isFinite) {
      throw ArgumentError('Invalid recorded receipt amounts');
    }
    final number =
        (tender ? _sameRecordedCurrency(code) : code == sale.currencyCode)
            ? precision.formatNumber(amount)
            : amount.toString();
    final label = code.trim().isEmpty ? missingCurrencyLabel : code;
    return withCode ? '$label $number' : number;
  }
}
