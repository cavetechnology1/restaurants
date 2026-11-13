import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';

class MissingOnlineOrderProducts implements Exception {
  MissingOnlineOrderProducts(this.names);
  final List<String> names;
}

/// Resolve the complete source before touching a bill, printing or changing its
/// remote status. Never silently drop an unmapped product from the charge.
Future<List<CartItem>> resolveOnlineOrderCart(
  TableOrder order,
  Future<ProductEntity?> Function(String) productForCloudId,
) async {
  if (order.items.isEmpty ||
      order.items.any(
        (item) =>
            item.productId.isEmpty ||
            !item.qty.isFinite ||
            item.qty <= 0 ||
            !item.unitPrice.isFinite ||
            item.unitPrice < 0,
      )) {
    throw ArgumentError('Invalid online order lines');
  }
  final items = <CartItem>[];
  final missing = <String>[];
  for (final item in order.items) {
    final product = await productForCloudId(item.productId);
    if (product == null) {
      missing.add(item.name);
    } else {
      items.add(
        CartItem(
          product: product,
          qty: item.qty,
          unitPrice: item.unitPrice,
          note: item.note,
        ),
      );
    }
  }
  if (missing.isNotEmpty) {
    throw MissingOnlineOrderProducts(List.unmodifiable(missing));
  }
  return items;
}
