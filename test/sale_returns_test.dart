import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/sale_return_service.dart';
import 'package:cave_restaurants/core/services/analytics_service.dart';
import 'package:cave_restaurants/core/services/reports_service.dart';
import 'package:cave_restaurants/core/services/shift_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/utils/accounting.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previous;
  late OrderEntity sale;
  late List<OrderItemEntity> items;
  late Map<String, Object?> original;
  final returns = SaleReturnService();
  setUp(() async {
    previous = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('sale_returns_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    await db.update('shop_profile', {'track_stock': 1}, where: 'id=1');
    final products = <ProductEntity>[];
    for (var i = 0; i < 2; i++) {
      final id = await db.insert('products', {
        'name': 'Part $i',
        'sku': 'sku-$i',
        'barcode': '$i',
        'stock_qty': 10,
        'sell_price': i == 0 ? 5 : 2,
        'cost_price': i == 0 ? 2 : 1,
      });
      products.add(
        ProductEntity.fromMap(
          (await db.query('products', where: 'id=?', whereArgs: [id])).single,
        ),
      );
    }
    sale = await OrderService().createOrder(
      userId: 1,
      items: [
        CartItem(product: products[0], qty: 3, unitPrice: 5),
        CartItem(product: products[1], qty: 1, unitPrice: 2),
      ],
      discountAmount: 1.01,
      taxAmount: 1.21,
      serviceCharge: .30,
      paidAmount: 17.50,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1,
    );
    items = await OrderService().getItems(sale.id);
    original = (await db.query('orders')).single;
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  Future<Map<String, Object?>> record(
    String id,
    List<ReturnLine> lines, {
    String method = 'cash',
  }) async {
    final quote = await returns.quote(
      actorId: 1,
      orderId: sale.id,
      lines: lines,
    );
    return returns.record(
      operationId: id,
      actorId: 1,
      orderId: sale.id,
      lines: lines,
      reason: 'Customer returned part',
      method: method,
      expectedAmount: quote.amount,
    );
  }

  test(
    'top products keep distinct SKUs with the same display name separate',
    () async {
      await AppDatabase.instance.db.update('order_items', {
        'product_name': 'Shared name',
      });
      final rows = await AnalyticsService().topProducts();
      expect(rows.length, 2);
      expect(rows.map((r) => r['total_qty']).toSet(), {1.0, 3.0});
    },
  );

  test(
    'partial then full returns allocate cents exactly, retain sale and restock only chosen units',
    () async {
      final first = [ReturnLine(items[0].id, 1, restock: true)];
      final quote = await returns.quote(
        actorId: 1,
        orderId: sale.id,
        lines: first,
      );
      final receipt = await record('return-first', first);
      expect(receipt['amount'], quote.amount);
      final retry = await returns.record(
        operationId: 'return-first',
        actorId: 1,
        orderId: sale.id,
        lines: first,
        reason: 'Customer returned part',
        method: 'cash',
        expectedAmount: quote.amount,
      );
      expect(retry['id'], receipt['id']);
      await expectLater(
        returns.record(
          operationId: 'return-first',
          actorId: 1,
          orderId: sale.id,
          lines: first,
          reason: 'Changed reason',
          method: 'cash',
          expectedAmount: quote.amount,
        ),
        throwsStateError,
      );
      await record('return-second', [
        ReturnLine(items[0].id, 2, restock: false),
      ]);
      await record('return-third', [ReturnLine(items[1].id, 1, restock: true)]);
      final db = AppDatabase.instance.db;
      expect(
        (await db.query('products', orderBy: 'id')).map((r) => r['stock_qty']),
        [8, 10],
      );
      expect((await db.query('orders')).single, original);
      final credits = await returns.history(sale.id);
      expect(
        credits.fold(0.0, (sum, r) => sum + (r['amount'] as num).toDouble()),
        17.50,
      );
      expect(
        credits.fold(
          0.0,
          (sum, r) => sum + (r['tax_amount'] as num).toDouble(),
        ),
        closeTo(1.21, 1e-8),
      );
      final movements = await db.query(
        'stock_movements',
        where: "kind LIKE 'return%'",
      );
      expect(movements.length, 3);
      expect(movements.map((m) => m['delta']), [1, 0, 1]);
      await expectLater(
        returns.quote(actorId: 1, orderId: sale.id, lines: first),
        throwsStateError,
      );
      await expectLater(
        db.update('sale_returns', {'reason': 'rewrite'}),
        throwsA(anything),
      );
      await expectLater(
        db.update(
          'orders',
          {'total_amount': 1},
          where: 'id=?',
          whereArgs: [sale.id],
        ),
        throwsA(anything),
      );
      final totals = await AnalyticsService().orderTotals(
        from: DateTime(2000),
        to: DateTime(2100),
      );
      expect(totals['total_revenue'], closeTo(0, 1e-8));
      expect(totals['order_count'], 1);
      final profit = await ReportsService().profit();
      expect(profit.sales, closeTo(0, 1e-8));
      expect(profit.profit, closeTo(-4, 1e-8));
      expect(profit.orders, 1);
      final entries = await OrderService().listOrders(financialEntries: true);
      final vat = vatSummary([
        for (final o in entries)
          (
            date: DateTime.parse(o.createdAt),
            total: o.totalAmount,
            tax: o.taxAmount,
            status: o.status,
            currencyCode: o.currencyCode,
            decimalPlaces: o.currencyDecimalPlaces,
          ),
      ], rate: 11);
      expect(vat.total.sales, closeTo(0, 1e-8));
      expect(vat.total.vat, closeTo(0, 1e-8));
      expect(vat.total.orders, 1);
      expect(
        (await OrderService().getItems(
          entries.firstWhere((o) => o.id < 0).id,
        )).single.qty,
        isNegative,
      );
    },
  );
  test(
    'contradictory legacy return and due balance hold new payments but retain exact retry',
    () async {
      final db = AppDatabase.instance.db;
      // A synthetic imported inconsistency: normal return creation requires a
      // fully paid original and cannot produce this combination.
      await db.update(
        'orders',
        {'paid_amount': 16.5, 'due_amount': 1.0, 'status': 'due'},
        where: 'id=?',
        whereArgs: [sale.id],
      );
      final service = OrderService();
      final paymentId = await service.recordDuePayment(
        orderId: sale.id,
        amount: 0.5,
        method: 'cash',
        userId: 1,
        operationId: 'prior-payment-1',
      );
      await db.insert('sale_returns', {
        'id': 'legacy-credit',
        'fingerprint': 'fixture',
        'order_id': sale.id,
        'actor_id': 1,
        'actor_name': 'Owner',
        'reason': 'fixture',
        'method': 'manual',
        'currency_code': 'USD',
        'decimal_places': 2,
        'amount': 1.0,
        'tax_amount': 0.0,
        'discount_amount': 0.0,
        'subtotal': 1.0,
        'service_charge': 0.0,
        'created_at': '2026-01-01T00:00:00Z',
      });
      final before = await db.query(
        'orders',
        where: 'id=?',
        whereArgs: [sale.id],
      );
      final payments = await db.query('due_payments');
      final credits = await db.query('sale_returns');
      expect(
        await service.recordDuePayment(
          orderId: sale.id,
          amount: 0.5,
          method: 'cash',
          userId: 1,
          operationId: 'prior-payment-1',
        ),
        paymentId,
      );
      await expectLater(
        service.recordDuePayment(
          orderId: sale.id,
          amount: 0.5,
          method: 'cash',
          userId: 1,
          operationId: 'new-payment-123',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'RETURNED_SALE_IMMUTABLE',
          ),
        ),
      );
      expect(
        await db.query('orders', where: 'id=?', whereArgs: [sale.id]),
        before,
      );
      expect(await db.query('due_payments'), payments);
      expect(await db.query('sale_returns'), credits);
    },
  );
  test(
    'uncertain return blocks new payment until confirmed cancelled',
    () async {
      final db = AppDatabase.instance.db;
      await db.update(
        'orders',
        {
          'paid_amount': 16.5,
          'due_amount': 1.0,
          'status': 'due',
          'cloud_id': 'synthetic-order',
        },
        where: 'id=?',
        whereArgs: [sale.id],
      );
      await db.insert('return_sync', {
        'id': 'uncertain-return',
        'order_id': sale.id,
        'actor_id': 1,
        'shop_id': 'synthetic-shop',
        'actor_uid': 'synthetic-owner',
        'status': 'pending',
        'created_at': '2026-01-01T00:00:00Z',
      });
      final before = await db.query(
        'orders',
        where: 'id=?',
        whereArgs: [sale.id],
      );
      await expectLater(
        OrderService().recordDuePayment(
          orderId: sale.id,
          amount: 0.5,
          method: 'cash',
          userId: 1,
          operationId: 'pending-return-pay',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'RETURNED_SALE_IMMUTABLE',
          ),
        ),
      );
      expect(
        await db.query('orders', where: 'id=?', whereArgs: [sale.id]),
        before,
      );
      expect(await db.query('due_payments'), isEmpty);
      // Simulate a server-confirmed cancellation in this disposable fixture.
      await db.update(
        'return_sync',
        {'status': 'cancelled'},
        where: 'id=?',
        whereArgs: ['uncertain-return'],
      );
      await expectLater(
        OrderService().recordDuePayment(
          orderId: sale.id,
          amount: 0.5,
          method: 'cash',
          userId: 1,
          operationId: 'missing-evidence-pay',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'RETURNED_SALE_IMMUTABLE',
          ),
        ),
      );
      final evidence = {
        'protocol': 'idempotent-order-returns-v1',
        'status': 'cancelled',
        'orderId': 'another-order',
        'operationId': 'uncertain-return',
        'shopId': 'synthetic-shop',
        'actorUid': 'synthetic-owner',
      };
      await db.update(
        'return_sync',
        {'receipt_json': jsonEncode(evidence)},
        where: 'id=?',
        whereArgs: ['uncertain-return'],
      );
      await expectLater(
        OrderService().recordDuePayment(
          orderId: sale.id,
          amount: 0.5,
          method: 'cash',
          userId: 1,
          operationId: 'mismatch-evidence-pay',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'RETURNED_SALE_IMMUTABLE',
          ),
        ),
      );
      evidence['orderId'] = 'synthetic-order';
      await db.update(
        'return_sync',
        {'receipt_json': jsonEncode(evidence)},
        where: 'id=?',
        whereArgs: ['uncertain-return'],
      );
      final paymentId = await OrderService().recordDuePayment(
        orderId: sale.id,
        amount: 0.5,
        method: 'cash',
        userId: 1,
        operationId: 'cancelled-return-pay',
      );
      expect(paymentId, greaterThan(0));
    },
  );
  test(
    'concurrent different operations cannot return a sold quantity twice',
    () async {
      final lines = [ReturnLine(items[0].id, 3, restock: true)];
      final q = await returns.quote(actorId: 1, orderId: sale.id, lines: lines);
      final results = await Future.wait([
        for (final id in ['concurrent-a', 'concurrent-b'])
          returns
              .record(
                operationId: id,
                actorId: 1,
                orderId: sale.id,
                lines: lines,
                reason: 'Return',
                method: 'cash',
                expectedAmount: q.amount,
              )
              .then<Object>((r) => r)
              .catchError((Object e) => e),
      ]);
      expect(results.whereType<Map>().length, 1);
      expect((await returns.history(sale.id)).length, 1);
    },
  );
  test(
    'linked sales, unpaid sales, invalid quantities and unauthorized actors cannot mutate stock',
    () async {
      final lines = [ReturnLine(items[0].id, 1, restock: true)];
      await expectLater(
        returns.quote(actorId: 999, orderId: sale.id, lines: lines),
        throwsStateError,
      );
      await expectLater(
        returns.quote(
          actorId: 1,
          orderId: sale.id,
          lines: [ReturnLine(items[0].id, double.nan, restock: false)],
        ),
        throwsArgumentError,
      );
      await AppDatabase.instance.db.insert('app_settings', {
        'key': 'cloud_sync_shop_id',
        'value': 'linked',
      });
      await expectLater(
        returns.quote(actorId: 1, orderId: sale.id, lines: lines),
        throwsStateError,
      );
      expect(await returns.history(sale.id), isEmpty);
      expect(
        (await AppDatabase.instance.db.query(
          'products',
          orderBy: 'id',
        )).first['stock_qty'],
        7,
      );
    },
  );
  test(
    'local return history blocks data sync without blocking license-only linking',
    () async {
      await record('local-credit', [
        ReturnLine(items[0].id, 1, restock: false),
      ]);
      // With no session, linking follows its normal sign-in requirement.
      // A local return must not replace that path with a data-migration gate.
      expect(
        (await CloudSyncService().linkShop('shop', 'Shop')).error,
        isNot('RETURN_BACKEND_REQUIRED'),
      );
      expect(
        (await CloudSyncService().enableSync()).error,
        'RETURN_BACKEND_REQUIRED',
      );
      expect(await CloudSyncService().isSyncEnabled(), false);
    },
  );
  test(
    'cash refund is deducted from the recording owner’s drawer only',
    () async {
      await AppDatabase.instance.db.update(
        'orders',
        {
          'created_at':
              DateTime.now()
                  .subtract(const Duration(days: 1))
                  .toIso8601String(),
        },
        where: 'id=?',
        whereArgs: [sale.id],
      );
      final shift = await ShiftService().openShift(userId: 1, openingCash: 100);
      final credit = await record('cash-credit', [
        ReturnLine(items[0].id, 1, restock: true),
      ]);
      final summary = await ShiftService().buildCloseSummary(
        userId: 1,
        shift: shift,
      );
      // The original sale predates this shift; only this shift’s refund reduces cash.
      expect(
        summary.expectedCash,
        closeTo(100 - (credit['amount'] as num).toDouble(), 1e-8),
      );
    },
  );
  test(
    'failed stock update rolls back the entire credit and retry restocks once',
    () async {
      final db = AppDatabase.instance.db;
      final lines = [ReturnLine(items[0].id, 1, restock: true)];
      final q = await returns.quote(actorId: 1, orderId: sale.id, lines: lines);
      await db.execute(
        "CREATE TRIGGER synthetic_return_failure BEFORE UPDATE OF stock_qty ON products BEGIN SELECT RAISE(ABORT,'synthetic disk error'); END",
      );
      await expectLater(
        returns.record(
          operationId: 'retry-atomic',
          actorId: 1,
          orderId: sale.id,
          lines: lines,
          reason: 'Returned part',
          method: 'cash',
          expectedAmount: q.amount,
        ),
        throwsA(anything),
      );
      expect(await returns.history(sale.id), isEmpty);
      expect(await db.query('sale_return_items'), isEmpty);
      expect(await db.query('inventory_context'), isEmpty);
      expect((await db.query('products', orderBy: 'id')).first['stock_qty'], 7);
      await db.execute('DROP TRIGGER synthetic_return_failure');
      await returns.record(
        operationId: 'retry-atomic',
        actorId: 1,
        orderId: sale.id,
        lines: lines,
        reason: 'Returned part',
        method: 'cash',
        expectedAmount: q.amount,
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      await returns.record(
        operationId: 'retry-atomic',
        actorId: 1,
        orderId: sale.id,
        lines: lines,
        reason: 'Returned part',
        method: 'cash',
        expectedAmount: q.amount,
      );
      expect(
        (await AppDatabase.instance.db.query(
          'products',
          orderBy: 'id',
        )).first['stock_qty'],
        8,
      );
      expect((await returns.history(sale.id)).length, 1);
    },
  );
}
