import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/models/entities.dart';

/// Same ProviderScope lifetime as the active table and cart. A route change
/// must not discard the unpaid portion of a split or a settlement conflict.
final tableSplitRestProvider = StateProvider<List<CartItem>?>((ref) => null);
final tableCheckoutBusyProvider = StateProvider<bool>((ref) => false);
final tableConflictProvider = StateProvider<bool>((ref) => false);

List<CartItem> wholeTableBill(List<CartItem> now, List<CartItem>? rest) {
  final merged = <CartItem>[...?rest];
  for (final item in now) {
    final index = merged.indexWhere(
      (line) =>
          line.kitchenLineId == item.kitchenLineId &&
          line.product.id == item.product.id &&
          line.unitPrice == item.unitPrice &&
          line.note == item.note,
    );
    if (index < 0) {
      merged.add(item);
    } else {
      final old = merged[index];
      merged[index] = old.copyWith(
        qty: old.qty + item.qty,
        discount: old.discount + item.discount,
      );
    }
  }
  return List.unmodifiable(merged);
}
