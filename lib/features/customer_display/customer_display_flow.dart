import 'dart:async';

import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';

/// Builds what the customer may see from the till's own state. Pure: money
/// arrives already converted by [money], and only customer-safe fields are
/// read from a product (its name and picture; never cost, stock or SKU).
class DisplaySnapshotBuilder {
  DisplaySnapshotBuilder({required this.money, this.showCustomerName = false});

  /// Formats an amount in the currency the till is showing.
  final String Function(double amount) money;
  final bool showCustomerName;

  static String qtyText(double qty, {String? unit}) {
    final whole = qty == qty.roundToDouble();
    var text = whole ? qty.toStringAsFixed(0) : qty.toStringAsFixed(3);
    if (!whole) {
      text = text
          .replaceFirst(RegExp(r'0+$'), '')
          .replaceFirst(RegExp(r'\.$'), '');
    }
    return unit == null || unit.trim().isEmpty ? text : '$text ${unit.trim()}';
  }

  DisplayLine line(CartItem item) => DisplayLine(
    name: item.product.name,
    qtyText: qtyText(
      item.qty,
      unit: item.product.isWeightBased ? item.product.unit : null,
    ),
    unitText: money(item.unitPrice),
    totalText: money(item.lineTotal),
    imagePath: item.product.imagePath,
    discountText: item.discount > 0 ? '-${money(item.discount)}' : null,
    note: (item.note ?? '').trim().isEmpty ? null : item.note!.trim(),
  );

  /// The line that changed between two carts: the one added, or whose
  /// quantity or discount moved. Falls back to the last line.
  static int? changedIndex(List<CartItem> before, List<CartItem> after) {
    if (after.isEmpty) return null;
    final prev = {for (final i in before) i.product.id: i};
    for (var k = 0; k < after.length; k++) {
      final old = prev[after[k].product.id];
      if (old == null ||
          old.qty != after[k].qty ||
          old.discount != after[k].discount) {
        return k;
      }
    }
    return after.length - 1;
  }

  DisplaySnapshot selling({
    required List<CartItem> cart,
    required double subtotal,
    required double discount,
    required double tax,
    required double serviceCharge,
    required double total,
    int? changed,
    String? customerName,
  }) {
    if (cart.isEmpty) return DisplaySnapshot.idle;
    return DisplaySnapshot(
      stage: DisplayStage.selling,
      lines: [for (final i in cart) line(i)],
      changedIndex: changed,
      itemCount: cart.fold<int>(0, (a, i) => a + i.qty.ceil()),
      subtotalText: money(subtotal),
      discountText: discount > 0 ? '-${money(discount)}' : null,
      taxText: tax > 0 ? money(tax) : null,
      serviceText: serviceCharge > 0 ? money(serviceCharge) : null,
      totalText: money(total),
      customerName: showCustomerName ? _clean(customerName) : null,
    );
  }

  DisplaySnapshot paying(
    DisplaySnapshot bill, {
    required DisplayPayment payment,
    String? totalText,
    String? tenderedText,
    String? changeText,
    String? whishQrPath,
    String? whishQrBase64,
    String? whishPhone,
    String? customerName,
  }) => DisplaySnapshot(
    stage: DisplayStage.paying,
    lines: bill.lines,
    itemCount: bill.itemCount,
    subtotalText: bill.subtotalText,
    discountText: bill.discountText,
    taxText: bill.taxText,
    serviceText: bill.serviceText,
    totalText: totalText ?? bill.totalText,
    payment: payment,
    tenderedText: tenderedText,
    changeText: changeText,
    whishQrPath: whishQrPath,
    whishQrBase64: whishQrBase64,
    whishPhone: whishPhone,
    customerName: showCustomerName ? _clean(customerName) : null,
  );

  DisplaySnapshot thanks({
    String? changeText,
    String? receiptNumber,
    String? pointsText,
    String? reviewUrl,
  }) => DisplaySnapshot(
    stage: DisplayStage.thanks,
    changeText: changeText,
    receiptNumber: receiptNumber,
    pointsText: pointsText,
    reviewUrl: reviewUrl,
  );

  static String? _clean(String? v) {
    final t = (v ?? '').trim();
    return t.isEmpty ? null : t;
  }
}

/// Where the customer display's messages go (the service, or a fake in tests).
typedef DisplayPublish = void Function(DisplaySnapshot snapshot);

/// Decides what the customer sees as the cashier moves through a sale: the
/// bill while items are added, the payment while the customer pays, the
/// thank-you afterwards. The till's screen rebuilds constantly; this keeps
/// those rebuilds from pulling the customer back to the bill mid-payment.
class CustomerDisplayFlow {
  CustomerDisplayFlow({
    required this.publish,
    this.thanksFor = const Duration(seconds: 8),
  });

  final DisplayPublish publish;
  Duration thanksFor;

  DisplayStage _mode = DisplayStage.idle;
  Timer? _thanksTimer;

  DisplayStage get mode => _mode;

  /// The bill changed (or nothing is being sold).
  void selling(DisplaySnapshot bill) {
    if (_mode == DisplayStage.paying) return; // the payment screen stays
    if (_mode == DisplayStage.thanks) {
      // The thank-you stays up until it times out, unless a new sale starts.
      if (bill.lines.isEmpty) return;
      _thanksTimer?.cancel();
    }
    _mode = bill.lines.isEmpty ? DisplayStage.idle : DisplayStage.selling;
    publish(bill);
  }

  /// The customer is paying: shown until the sale completes or is cancelled.
  void paying(DisplaySnapshot snapshot) {
    _thanksTimer?.cancel();
    _mode = DisplayStage.paying;
    publish(snapshot);
  }

  /// The payment was cancelled: back to the bill.
  void cancelPaying(DisplaySnapshot bill) {
    if (_mode != DisplayStage.paying) return;
    _mode = bill.lines.isEmpty ? DisplayStage.idle : DisplayStage.selling;
    publish(bill);
  }

  /// The sale is done.
  void thanks(DisplaySnapshot snapshot) {
    _mode = DisplayStage.thanks;
    publish(snapshot);
    _thanksTimer?.cancel();
    _thanksTimer = Timer(thanksFor, () {
      if (_mode != DisplayStage.thanks) return;
      _mode = DisplayStage.idle;
      publish(DisplaySnapshot.idle);
    });
  }

  void dispose() => _thanksTimer?.cancel();
}
