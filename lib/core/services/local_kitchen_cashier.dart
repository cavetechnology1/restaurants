import '../utils/money.dart';
import '../models/restaurant_ingredient.dart';
import 'package:uuid/uuid.dart';
import '../models/entities.dart';
import 'local_kitchen_fulfillment.dart';
import 'local_kitchen_ticket.dart';

class KitchenAmendmentRequired implements Exception {
  const KitchenAmendmentRequired();
}

/// Main-process, queue-protected cashier adapter. No printer/payment calls.
class LocalKitchenCashier {
  LocalKitchenCashier(this.store);
  final LocalKitchenFulfillmentStore store;
  static int micros(double qty) {
    if (!qty.isFinite || qty <= 0) {
      throw ArgumentError('Invalid kitchen quantity');
    }
    return IngredientQuantity.parse(
      qty.toString(),
      IngredientUnit.count,
    ).microUnits;
  }

  /// Explicitly approved extra food only. Refuse any change in rounded sale economics.
  static List<CartItem> splitAdditional(
    CartItem item,
    int retainedMicros,
    MoneyPrecision precision,
  ) {
    final total = micros(item.qty);
    if (retainedMicros < 0 || retainedMicros >= total) {
      throw ArgumentError('Invalid retained quantity');
    }
    final retainedQty = retainedMicros / 1000000;
    final retainedDiscount = item.discount * retainedQty / item.qty;
    final retained = item.copyWith(
      qty: retainedQty,
      discount: retainedDiscount,
    );
    final extra = item.copyWith(
      kitchenLineId: const Uuid().v4(),
      qty: (total - retainedMicros) / 1000000,
      discount: item.discount - retainedDiscount,
    );
    if (precision.units(item.lineTotal) !=
            (retainedMicros > 0 ? precision.units(retained.lineTotal) : 0) +
                precision.units(extra.lineTotal) ||
        precision.units(retained.discount + extra.discount) !=
            precision.units(item.discount)) {
      throw StateError(
        'Additional kitchen split changes rounded totals; review quantities/discount before payment',
      );
    }
    return List.unmodifiable([if (retainedMicros > 0) retained, extra]);
  }

  static List<LocalKitchenCartLine> lines(List<CartItem> cart) => [
    for (final item in cart)
      LocalKitchenCartLine(
        lineId:
            item.kitchenLineId ??
            (throw StateError('Missing kitchen line identity')),
        productId: item.product.id,
        name: item.product.name,
        note: item.note ?? '',
        quantityMicros: micros(item.qty),
      ),
  ];

  Future<LocalKitchenFulfillment> synchronize({
    required String table,
    required int actorId,
    required List<CartItem> cart,
    String amendmentReason = '',
  }) async {
    final snapshot = List<CartItem>.unmodifiable(cart);
    final values = lines(snapshot);
    var state = await store.active(tableLabel: table, actorId: actorId);
    if (state == null) {
      final bill = const Uuid().v4();
      await store.create(
        operationId: const Uuid().v4(),
        billId: bill,
        tableLabel: table,
        actorId: actorId,
      );
      state = await store.project(billId: bill, actorId: actorId);
    }
    if (state.pendingOperation != null) {
      // Original operator only; authorization failure remains a visible block.
      await store.dispatch(
        operationId: state.pendingOperation!['operation_id'] as String,
        actorId: actorId,
      );
      state = await store.project(billId: state.billId, actorId: actorId);
    }
    final next = {for (final line in values) line.lineId: line};
    var same = next.length == state.baseline.length;
    var needsReason = false;
    for (final id in {...state.baseline.keys, ...next.keys}) {
      final qty = next[id]?.quantityMicros ?? 0;
      final old = state.baseline[id] ?? 0;
      if (qty != old) same = false;
      if (qty < old && (state.dispatched[id] ?? 0) > 0) needsReason = true;
      if (qty > old && state.retiredLineIds.contains(id)) {
        throw StateError(
          'Add new quantity as a new kitchen line, not a reduced dispatched line',
        );
      }
      final previous = state.ordered[id], current = next[id];
      if (previous != null &&
          current != null &&
          (previous.name != current.name ||
              previous.productId != current.productId ||
              previous.note != current.note)) {
        throw StateError('Kitchen line identity changed');
      }
    }
    if (same) return state;
    if (needsReason && amendmentReason.trim().isEmpty) {
      throw const KitchenAmendmentRequired();
    }
    await store.edit(
      operationId: const Uuid().v4(),
      billId: state.billId,
      actorId: actorId,
      expectedRevision: state.revision,
      cart: values,
      amendmentReason: amendmentReason,
    );
    return store.project(billId: state.billId, actorId: actorId);
  }

  Future<LocalKitchenTicket?> send({
    required LocalKitchenFulfillment state,
    required int actorId,
    String note = '',
  }) async {
    if (state.pendingOperation != null) {
      return store.dispatch(
        operationId: state.pendingOperation!['operation_id'] as String,
        actorId: actorId,
      );
    }
    if (!state.ordered.values.any(
      (l) => l.quantityMicros > (state.dispatched[l.lineId] ?? 0),
    )) {
      return null;
    }
    final op = const Uuid().v4();
    await store.prepareDispatch(
      operationId: op,
      billId: state.billId,
      actorId: actorId,
      expectedRevision: state.revision,
      note: note,
    );
    return store.dispatch(operationId: op, actorId: actorId);
  }
}
