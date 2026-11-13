/// Purchases (stock receiving) - the same rules as the web
/// (src/features/purchases/purchases.js) and phone apps. A purchase is an
/// order to a supplier; receiving it (the receivePurchase function) adds
/// each item's quantity to stock and makes its unit cost the product's cost.
library;

import 'receipt_text.dart';
import 'money.dart';

class PurchaseItem {
  const PurchaseItem({
    required this.productId,
    required this.name,
    required this.qty,
    this.unitCost = 0,
    this.localId,
  });

  /// The product's cloud id ('' for a product not synced yet).
  final String productId;

  /// The product on this computer.
  final int? localId;
  final String name;
  final double qty;
  final double unitCost;

  factory PurchaseItem.fromMap(Map<String, dynamic> m) => PurchaseItem(
    productId: m['productId'] as String? ?? '',
    name: m['name'] as String? ?? '',
    qty: (m['qty'] as num?)?.toDouble() ?? 0,
    unitCost: (m['unitCost'] as num?)?.toDouble() ?? 0,
    localId: (m['localId'] as num?)?.toInt(),
  );

  /// As stored online (no local id).
  Map<String, dynamic> toMap() => {
    'productId': productId,
    'name': name,
    'qty': qty,
    'unitCost': unitCost,
  };

  /// As kept on this computer.
  Map<String, dynamic> toLocalMap() => {...toMap(), 'localId': localId};
}

double _round(double v) => (v * 1000).roundToDouble() / 1000;

/// Lines worth keeping: a product and a quantity above 0.
List<PurchaseItem> cleanPurchaseItems(Iterable<PurchaseItem> items) => [
  for (final it in items)
    if ((it.productId.isNotEmpty || it.localId != null) && it.qty > 0)
      PurchaseItem(
        productId: it.productId,
        name: it.name,
        qty: _round(it.qty),
        unitCost: it.unitCost < 0 ? 0 : it.unitCost,
        localId: it.localId,
      ),
];

double purchaseTotal(Iterable<PurchaseItem> items, {int decimalPlaces = 3}) =>
    MoneyPrecision(decimalPlaces).productSum(
      items.map((item) => (quantity: item.qty, price: item.unitCost)),
    );

/// 10, 2.5 - not 10.0.
String qtyText(num v) =>
    v == v.roundToDouble() ? '${v.toInt()}' : '${_round(v.toDouble())}';

/// The order as a message for the supplier (WhatsApp).
String purchaseOrderText({
  required String shopName,
  String? supplierName,
  required Iterable<({String name, num qty})> items,
  String? note,
  String lang = 'en',
}) {
  final ar = lang == 'ar';
  return [
    ar ? 'طلبية من $shopName' : 'Order from $shopName',
    if (supplierName != null && supplierName.isNotEmpty)
      ar ? 'إلى: $supplierName' : 'To: $supplierName',
    '',
    for (final it in items) '- ${it.name}: ${qtyText(it.qty)}',
    if (note != null && note.isNotEmpty) '\n$note',
    '',
    ar ? 'شكراً!' : 'Thank you!',
  ].join('\n');
}

/// wa.me link for [phone] (any format) with [text].
Uri purchaseWhatsAppUri(String? phone, String text) => Uri.parse(
  'https://wa.me/${whatsappNumber(phone)}',
).replace(queryParameters: {'text': text});
