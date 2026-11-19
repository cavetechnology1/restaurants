import 'order_stock_provenance.dart';
import '../models/restaurant_ingredient.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/utils/money.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'inventory_service.dart';
import 'inventory_ledger.dart';
import 'product_service.dart';
import 'cloud_sync_service.dart';
import 'cloud_operational_port.dart';
import '../utils/firestore_value.dart';

part 'sale_return_cloud.dart';

class ReturnLine {
  const ReturnLine(this.itemId, this.quantity, {required this.restock});
  final int itemId;
  final double quantity;
  final bool restock;
  Map<String, Object?> toMap() => {
    'itemId': itemId,
    'quantity': quantity,
    'restock': restock,
  };
}

class ReturnQuote {
  ReturnQuote(this.header, this.items);
  final Map<String, Object?> header;
  final List<Map<String, Object?>> items;
  double get amount => (header['amount'] as num).toDouble();
}

/// A local credit note, not a payment-provider refund. Original sales and
/// returned quantities are immutable; idempotency and stock commit atomically.
class SaleReturnService {
  SaleReturnService({CloudOperationalPort? cloud})
    : cloud = cloud ?? CloudSyncService();
  final CloudOperationalPort cloud;
  final _db = AppDatabase.instance;
  static Future<bool> hasPendingStockReturn(
    DatabaseExecutor tx,
    int productId,
  ) async {
    if ((await tx.rawQuery(
      '''SELECT 1 FROM sale_return_items i LEFT JOIN return_sync s ON s.id=i.return_id
      WHERE i.product_id=? AND i.restock=1 AND s.canonical_id IS NULL LIMIT 1''',
      [productId],
    )).isNotEmpty) {
      return true;
    }
    final product =
        (await tx.query(
          'products',
          where: 'id=?',
          whereArgs: [productId],
        )).firstOrNull;
    if (product?['cloud_id'] == null) return false;
    final pending = await tx.query(
      'return_sync',
      where:
          "canonical_id IS NULL AND status<>'cancelled' AND quote_json IS NOT NULL",
    );
    return pending.any(
      (r) =>
          ((jsonDecode(r['quote_json'] as String) as Map)['items'] as List).any(
            (l) =>
                l['productId'] == product!['cloud_id'] && l['restock'] == true,
          ),
    );
  }

  static Future<bool> hasUnconfirmedLocalReturns(DatabaseExecutor db) async =>
      (await db.rawQuery('''SELECT 1 FROM sale_returns r LEFT JOIN return_sync s
      ON s.id=r.id WHERE s.canonical_id IS NULL LIMIT 1''')).isNotEmpty;
  static Future<bool> hasLocalReturns(DatabaseExecutor db) async =>
      (await db.query('sale_returns', columns: ['id'], limit: 1)).isNotEmpty;

  Future<List<Map<String, Object?>>> history(int orderId) => _db.db.query(
    'sale_returns',
    where: 'order_id=?',
    whereArgs: [orderId],
    orderBy: 'created_at,id',
  );
  Future<Map<int, double>> returnedQuantities(int orderId) async {
    final rows = await _db.db.rawQuery(
      '''SELECT i.order_item_id,SUM(i.qty) qty
      FROM sale_return_items i JOIN sale_returns r ON r.id=i.return_id
      WHERE r.order_id=? GROUP BY i.order_item_id''',
      [orderId],
    );
    return {
      for (final r in rows)
        r['order_item_id'] as int: (r['qty'] as num).toDouble(),
    };
  }

  Future<List<Map<String, Object?>>> credits({DateTime? from, DateTime? to}) =>
      _db.db.rawQuery(
        '''SELECT r.*,o.receipt_number,o.customer_id,o.customer_name
      FROM sale_returns r JOIN orders o ON o.id=r.order_id
      WHERE 1=1 ${from == null ? '' : 'AND r.created_at>=?'} ${to == null ? '' : 'AND r.created_at<=?'}
      ORDER BY r.created_at,r.id''',
        [
          if (from != null) from.toIso8601String(),
          if (to != null) to.toIso8601String(),
        ],
      );

  Future<ReturnQuote> quote({
    required int actorId,
    required int orderId,
    required List<ReturnLine> lines,
  }) async {
    if (await _requiresCloud(orderId)) {
      return _cloudQuote(actorId: actorId, orderId: orderId, lines: lines);
    }
    return _db.db.transaction((tx) async {
      await InventoryService.requireActor(tx, actorId, ownerOnly: true);
      return _quote(tx, orderId, lines);
    });
  }

  static List<ReturnLine> _lines(List<ReturnLine> input) {
    final lines = [...input]..sort((a, b) => a.itemId.compareTo(b.itemId));
    if (lines.isEmpty ||
        lines.map((l) => l.itemId).toSet().length != lines.length ||
        lines.any(
          (l) => !l.quantity.isFinite || l.quantity <= 0 || l.quantity > 1e9,
        )) {
      throw ArgumentError('RETURN_INVALID_QUANTITY');
    }
    return lines;
  }

  static List<int> _allocate(int total, List<double> weights) {
    final sum = weights.fold(0.0, (a, b) => a + b);
    var cumulative = 0.0, previous = 0;
    return [
      for (final weight in weights)
        () {
          cumulative += weight;
          final next = sum == 0 ? 0 : (total * cumulative / sum).round();
          final allocated = next - previous;
          previous = next;
          return allocated;
        }(),
    ];
  }

  Future<ReturnQuote> _quote(
    DatabaseExecutor tx,
    int orderId,
    List<ReturnLine> input,
  ) async {
    final lines = _lines(input);
    final orders = await tx.query(
      'orders',
      where: 'id=?',
      whereArgs: [orderId],
    );
    if (orders.isEmpty) throw StateError('RETURN_SALE_NOT_FOUND');
    final order = orders.single;
    final linked = await tx.query(
      'app_settings',
      where: "key='cloud_sync_shop_id' AND value<>''",
    );
    final cloudState = await tx.query(
      'cloud_order_state',
      where: 'order_id=?',
      whereArgs: [orderId],
      limit: 1,
    );
    if (linked.isNotEmpty ||
        cloudState.isNotEmpty ||
        order['sync_status'] == 'synced' ||
        order['source'] != 'pos') {
      throw StateError('RETURN_BACKEND_REQUIRED');
    }
    final shop = (await tx.query('shop_profile', where: 'id=1')).single;
    if (!['completed', 'paid'].contains(order['status']) ||
        (order['due_amount'] as num) > 0 ||
        (order['paid_amount'] as num) < (order['total_amount'] as num) ||
        order['currency_code'] != shop['base_currency'] ||
        order['loyalty_redeemed'] == 1 ||
        [
          'cancelled',
          'canceled',
          'void',
          'voided',
        ].contains(order['fulfillment_status'])) {
      throw StateError('RETURN_SALE_REVIEW_REQUIRED');
    }
    final currencies = await tx.query(
      'currencies',
      where: 'code=?',
      whereArgs: [order['currency_code']],
    );
    final places =
        (order['currency_decimal_places'] ??
                currencies.firstOrNull?['decimal_places'])
            as int?;
    if (places == null) throw StateError('RETURN_SALE_REVIEW_REQUIRED');
    final money = MoneyPrecision(places);
    int units(String key) => money.units((order[key] as num).toDouble());
    final total = units('total_amount'),
        tax = units('tax_amount'),
        discount = units('discount_amount'),
        service = units('service_charge'),
        delivery = units('delivery_fee');
    if (total < 0 ||
        tax < 0 ||
        discount < 0 ||
        service < 0 ||
        delivery < 0 ||
        units('subtotal') - discount + tax + service + delivery != total) {
      throw StateError('RETURN_SALE_REVIEW_REQUIRED');
    }
    final sold = await tx.query(
      'order_items',
      where: 'order_id=?',
      whereArgs: [orderId],
      orderBy: 'id',
    );
    final weights =
        sold.map((l) => (l['line_total'] as num).toDouble()).toList();
    if (weights.any((w) => !w.isFinite || w < 0) ||
        (total > 0 && weights.fold(0.0, (a, b) => a + b) <= 0)) {
      throw StateError('RETURN_SALE_REVIEW_REQUIRED');
    }
    final amounts = _allocate(total, weights),
        taxes = _allocate(tax, weights),
        discounts = _allocate(discount, weights),
        services = _allocate(service, weights),
        deliveries = _allocate(delivery, weights);
    final items = <Map<String, Object?>>[];
    var refundUnits = 0,
        taxUnits = 0,
        discountUnits = 0,
        serviceUnits = 0,
        deliveryUnits = 0;
    for (final line in lines) {
      final index = sold.indexWhere((l) => l['id'] == line.itemId);
      if (index < 0) throw StateError('RETURN_INVALID_QUANTITY');
      final original = sold[index];
      final quantity = (original['qty'] as num).toDouble();
      if (!quantity.isFinite || quantity <= 0) {
        throw StateError('RETURN_SALE_REVIEW_REQUIRED');
      }
      final prior = await tx.rawQuery(
        '''SELECT COALESCE(SUM(qty),0) qty FROM sale_return_items
        WHERE order_item_id=?''',
        [line.itemId],
      );
      final previous = (prior.single['qty'] as num).toDouble(),
          next = previous + line.quantity;
      if (next > quantity + 1e-9) throw StateError('RETURN_QUANTITY_EXCEEDED');
      int credit(int allocated) =>
          (allocated * (next / quantity).clamp(0, 1)).round() -
          (allocated * (previous / quantity).clamp(0, 1)).round();
      final amount = credit(amounts[index]), itemTax = credit(taxes[index]);
      refundUnits += amount;
      taxUnits += itemTax;
      discountUnits += credit(discounts[index]);
      serviceUnits += credit(services[index]);
      deliveryUnits += credit(deliveries[index]);
      final products = await tx.query(
        'products',
        where: 'id=?',
        whereArgs: [original['product_id']],
      );
      final product = products.firstOrNull;
      if ((product?['cloud_id'] as String?)?.isNotEmpty == true) {
        throw StateError('RETURN_BACKEND_REQUIRED');
      }
      final originalSource = await OrderStockProvenance.sourceForReturn(
        tx,
        orderId: orderId,
        itemId: line.itemId,
      );
      final canRestock =
          originalSource == null
              ? order['stock_applied'] == 1
              : originalSource == OrderStockSource.finished;
      if (line.restock && (!canRestock || product == null)) {
        throw StateError('RETURN_RESTOCK_NOT_AVAILABLE');
      }
      items.add({
        'order_item_id': line.itemId,
        'product_id': original['product_id'],
        'product_name': original['product_name'],
        'qty': line.quantity,
        'restock': line.restock ? 1 : 0,
        'amount': money.value(amount),
        'tax_amount': money.value(itemTax),
        'unit_cost': original['unit_cost'] ?? 0,
        'net_sales': money.value(amount - itemTax),
        'line_total': money.value(
          credit(money.units((original['line_total'] as num).toDouble())),
        ),
      });
    }
    final previous = await tx.rawQuery(
      'SELECT COALESCE(SUM(amount),0) amount FROM sale_returns WHERE order_id=?',
      [orderId],
    );
    if (money.units((previous.single['amount'] as num).toDouble()) +
            refundUnits >
        total) {
      throw StateError('RETURN_AMOUNT_EXCEEDED');
    }
    return ReturnQuote({
      'order_id': orderId,
      'currency_code': order['currency_code'],
      'decimal_places': places,
      'amount': money.value(refundUnits),
      'tax_amount': money.value(taxUnits),
      'discount_amount': money.value(discountUnits),
      'service_charge': money.value(serviceUnits),
      'delivery_fee': money.value(deliveryUnits),
      'subtotal': money.value(
        refundUnits + discountUnits - taxUnits - serviceUnits - deliveryUnits,
      ),
    }, items);
  }

  Future<Map<String, Object?>> record({
    required String operationId,
    required int actorId,
    required int orderId,
    required List<ReturnLine> lines,
    required String reason,
    required String method,
    required double expectedAmount,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_.:-]{6,100}$').hasMatch(operationId) ||
        reason.trim().isEmpty ||
        reason.trim().length > 500 ||
        !['cash', 'manual'].contains(method) ||
        !expectedAmount.isFinite ||
        expectedAmount < 0) {
      throw ArgumentError('RETURN_INVALID_REQUEST');
    }
    if (await _requiresCloud(orderId)) {
      return _cloudRecord(
        operationId: operationId,
        actorId: actorId,
        orderId: orderId,
        lines: lines,
        reason: reason.trim(),
        method: method,
        expectedAmount: expectedAmount,
      );
    }
    final payload = {
      'orderId': orderId,
      'actorId': actorId,
      'lines': _lines(lines).map((l) => l.toMap()).toList(),
      'reason': reason.trim(),
      'method': method,
      'expectedAmount': expectedAmount,
    };
    final fingerprint =
        sha256.convert(utf8.encode(jsonEncode(payload))).toString();
    final receipt = await _db.db.transaction((tx) async {
      final actor = await InventoryService.requireActor(
        tx,
        actorId,
        ownerOnly: true,
      );
      final existing = await tx.query(
        'sale_returns',
        where: 'id=?',
        whereArgs: [operationId],
      );
      if (existing.isNotEmpty) {
        if (existing.single['fingerprint'] != fingerprint) {
          throw StateError('RETURN_OPERATION_CONFLICT');
        }
        return existing.single;
      }
      final quote = await _quote(tx, orderId, lines);
      final money = MoneyPrecision(quote.header['decimal_places'] as int);
      if (money.units(expectedAmount) != money.units(quote.amount)) {
        throw StateError('RETURN_QUOTE_CHANGED');
      }
      final created = DateTime.now().toIso8601String();
      final header = {
        ...quote.header,
        'id': operationId,
        'fingerprint': fingerprint,
        'actor_id': actorId,
        'actor_name': actor['display_name'],
        'reason': reason.trim(),
        'method': method,
        'created_at': created,
        'sync_status': 'local',
      };
      await tx.insert('sale_returns', header);
      await InventoryLedger.begin(
        tx,
        kind: 'return',
        reason: reason.trim(),
        reference: operationId,
        actorId: actorId,
      );
      for (final item in quote.items) {
        await tx.insert('sale_return_items', {
          'return_id': operationId,
          ...item,
        });
        if (item['restock'] == 1) {
          final source = await OrderStockProvenance.sourceForReturn(
            tx,
            orderId: orderId,
            itemId: item['order_item_id'] as int,
          );
          if (source == OrderStockSource.finished) {
            final products = await tx.query(
              'products',
              columns: ['stock_qty'],
              where: 'id=?',
              whereArgs: [item['product_id']],
            );
            final stock = products.singleOrNull?['stock_qty'];
            if (stock is! num || !stock.isFinite || stock < 0) {
              throw StateError('MANAGED_STOCK_INVALID_BALANCE');
            }
            final before =
                IngredientQuantity.parse(
                  stock.toString(),
                  IngredientUnit.count,
                ).microUnits;
            final returned =
                IngredientQuantity.parse(
                  item['qty'].toString(),
                  IngredientUnit.count,
                ).microUnits;
            if (returned <= 0) {
              throw StateError('MANAGED_STOCK_INVALID_RETURN');
            }
            final after = IngredientQuantity.bounded(
              BigInt.from(before) + BigInt.from(returned),
            );
            final changed = await tx.update(
              'products',
              {'stock_qty': after / IngredientQuantity.scale},
              where: 'id=?',
              whereArgs: [item['product_id']],
            );
            if (changed != 1) {
              throw StateError('MANAGED_STOCK_PRODUCT_MISSING');
            }
          } else {
            await tx.rawUpdate(
              'UPDATE products SET stock_qty=stock_qty+? WHERE id=?',
              [item['qty'], item['product_id']],
            );
          }
        } else {
          final products = await tx.query(
            'products',
            where: 'id=?',
            whereArgs: [item['product_id']],
          );
          final p = products.firstOrNull;
          await tx.insert('stock_movements', {
            'product_id': item['product_id'] ?? 0,
            'product_name': item['product_name'],
            'sku': p?['sku'] ?? '',
            'kind': 'return_no_restock',
            'delta': 0,
            'before_qty': p?['stock_qty'],
            'after_qty': p?['stock_qty'] ?? 0,
            'reference': operationId,
            'actor_id': actorId,
            'actor_name': actor['display_name'],
            'reason': reason.trim(),
            'created_at': created,
          });
        }
      }
      await InventoryLedger.end(tx);
      await tx.insert('audit_log', {
        'user_id': actorId,
        'action': 'sale_return',
        'detail':
            '$operationId, original sale $orderId, ${quote.amount} ${quote.header['currency_code']}, $method; ${reason.trim()}',
      });
      final order =
          (await tx.query(
            'orders',
            where: 'id=?',
            whereArgs: [orderId],
          )).single;
      if (order['customer_id'] != null) {
        await tx.rawUpdate(
          'UPDATE customers SET total_spent=MAX(0,total_spent-?) WHERE id=?',
          [quote.amount, order['customer_id']],
        );
      }
      return header;
    });
    ProductService.invalidateGlobalCache();
    return receipt;
  }
}
