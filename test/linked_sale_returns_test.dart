import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/sale_return_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/analytics_service.dart';
import 'package:cave_restaurants/core/services/reports_service.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Cloud extends CloudSyncService {
  String? shop = 'shop';
  String actor = 'owner';
  bool ready = true, lose = false, corrupt = false;
  bool rejectBeforeCommit = false;
  final cancelled = <String>{};
  double quantity = 7;
  int calls = 0;
  final receipts = <String, Map<String, dynamic>>{};
  @override
  Future<String?> getLinkedShopId() async => shop;
  @override
  Future<String?> cachedCloudActorForIntent() async => actor;
  @override
  Future<bool> verifyReturnProtocol() async => ready;
  @override
  Future<CloudSyncResult> syncProductsFromCloud({
    SyncProgressCallback? onProgress,
  }) async {
    await AppDatabase.instance.db.update('products', {
      'stock_qty': quantity,
    }, where: "cloud_id='product'");
    return const CloudSyncResult(success: true);
  }

  Map<String, dynamic> preview(Map<String, dynamic> data) {
    final line = (data['lines'] as List).single as Map,
        qty = (line['quantity'] as num).toDouble();
    final amount = double.parse((10 * qty / 3).toStringAsFixed(2));
    return {
      'protocol': 'idempotent-order-returns-v1',
      'shopId': 'shop',
      'orderId': 'sale',
      'actorUid': 'owner',
      'currency': 'USD',
      'currencyDecimalPlaces': 2,
      'version': 0,
      'branchId': null,
      'stockInventoryMode': 'global',
      'quoteHash': 'a' * 64,
      'totalAmount': amount,
      'subtotal': amount,
      'discountAmount': 0,
      'tax': 0,
      'serviceCharge': 0,
      'deliveryFee': 0,
      'items': [
        {
          'lineIndex': 0,
          'quantity': qty,
          'restock': line['restock'],
          'productId': 'product',
          'productName': 'Part',
          'unitCost': 2,
          'totalAmount': amount,
          'subtotal': amount,
          'discountAmount': 0,
          'tax': 0,
          'serviceCharge': 0,
          'deliveryFee': 0,
        },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> callReturnFunction(
    String name,
    Map<String, dynamic> data,
  ) async {
    if (name == 'previewOrderReturn') return preview(data);
    if (name == 'readOrderReturns') {
      return {
        'protocol': 'idempotent-order-returns-v1',
        'shopId': 'shop',
        'orderId': 'sale',
        'receipts': receipts.values.toList(),
        'hasMore': false,
      };
    }
    if (name == 'resolveOrderReturn') {
      final operation = data['operationId'] as String;
      if (receipts.containsKey(operation)) return receipts[operation]!;
      cancelled.add(operation);
      return {
        'protocol': 'idempotent-order-returns-v1',
        'shopId': 'shop',
        'orderId': 'sale',
        'operationId': operation,
        'actorUid': 'owner',
        'status': 'cancelled',
      };
    }
    if (rejectBeforeCommit) throw StateError('RETURN_QUOTE_CHANGED');
    calls++;
    final id = data['operationId'] as String;
    final result = receipts.putIfAbsent(id, () {
      final p = preview(data);
      if (((data['lines'] as List).single as Map)['restock'] == true) {
        quantity +=
            (((data['lines'] as List).single as Map)['quantity'] as num)
                .toDouble();
      }
      return {
        ...p,
        'id': 'canonical-$id',
        'operationId': id,
        'actorUid': 'owner',
        'fingerprint': 'frozen',
        'reason': data['reason'],
        'method': data['method'],
        'sequence': 1,
        'createdAt': '2026-10-31T08:00:00.000Z',
        'stock': [],
      };
    });
    if (lose) {
      lose = false;
      throw const SocketException('Lost response');
    }
    return {...result, if (corrupt) 'totalAmount': 999};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform old;
  late _Cloud cloud;
  late SaleReturnService returns;
  late OrderEntity sale;
  late OrderItemEntity item;
  late Map<String, Object?> original;
  Future<void> link() async {
    final db = AppDatabase.instance.db;
    await db.update('products', {
      'cloud_id': 'product',
      'sync_status': 'synced',
    });
    await db.update(
      'orders',
      {'cloud_id': 'sale', 'sync_status': 'synced'},
      where: 'id=?',
      whereArgs: [sale.id],
    );
    final fields = encodeFirestoreFields({
      'shopId': 'shop',
      'currency': 'USD',
      'items': [
        {
          'productId': 'product',
          'productName': 'Part',
          'quantity': 3,
          'unitPrice': 10 / 3,
          'total': 10,
          'cost': 2,
          'stockDeducted': true,
        },
      ],
    });
    await db.insert('cloud_order_state', {
      'cloud_id': 'sale',
      'order_id': sale.id,
      'snapshot_json': jsonEncode(fields),
      'receipt_json': jsonEncode(fields),
    });
    cloud.shop = 'shop';
  }

  setUp(() async {
    old = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('linked_returns_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    await db.update('shop_profile', {'track_stock': 1}, where: 'id=1');
    final id = await db.insert('products', {
      'name': 'Part',
      'sku': 'part',
      'barcode': 'part',
      'stock_qty': 10,
      'sell_price': 10 / 3,
      'cost_price': 2,
    });
    final product = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [id])).single,
    );
    sale = await OrderService().createOrder(
      userId: 1,
      items: [CartItem(product: product, qty: 3, unitPrice: 10 / 3)],
      paidAmount: 10,
      discountAmount: 0,
      taxAmount: 0,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1,
    );
    item = (await OrderService().getItems(sale.id)).single;
    original = (await db.query('orders')).single;
    cloud = _Cloud()..shop = null;
    returns = SaleReturnService(cloud: cloud);
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = old;
    await root.delete(recursive: true);
  });
  List<ReturnLine> lines({bool restock = true}) => [
    ReturnLine(item.id, 1, restock: restock),
  ];
  Future<void> record(String id, {bool restock = true}) async {
    final selected = lines(restock: restock),
        quote = await returns.quote(
          actorId: 1,
          orderId: sale.id,
          lines: selected,
        );
    await returns.record(
      operationId: id,
      actorId: 1,
      orderId: sale.id,
      lines: selected,
      reason: 'Part returned',
      method: 'cash',
      expectedAmount: quote.amount,
    );
  }

  test(
    'lost acknowledgement persists request across restart, imports once and pulls current stock rather than readding',
    () async {
      await link();
      cloud.lose = true;
      await expectLater(
        record('return-lost'),
        throwsA(predicate((e) => '$e'.contains('RETURN_PENDING'))),
      );
      expect(await AppDatabase.instance.db.query('sale_returns'), isEmpty);
      expect(cloud.quantity, 8);
      await expectLater(
        AppDatabase.instance.db.update('return_sync', {'payload_json': '{}'}),
        throwsA(anything),
      );
      expect(
        await SaleReturnService.hasPendingStockReturn(
          AppDatabase.instance.db,
          item.productId,
        ),
        true,
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      // A later unrelated canonical sale occurred before recovery.
      cloud.quantity = 4;
      returns = SaleReturnService(cloud: cloud);
      await returns.synchronize();
      await returns.synchronize();
      final db = AppDatabase.instance.db;
      expect((await db.query('sale_returns')).length, 1);
      expect((await db.query('return_sync')).single['status'], 'synced');
      expect(
        await SaleReturnService.hasPendingStockReturn(db, item.productId),
        false,
      );
      expect((await db.query('products')).single['stock_qty'], 4);
      expect(
        (await db.query('orders')).single['total_amount'],
        original['total_amount'],
      );
      expect(
        (await db.query(
          'stock_movements',
          where: "kind='return_confirmed'",
        )).length,
        1,
      );
    },
  );
  test(
    'invalid acknowledgement cannot create local credit or stock movement',
    () async {
      await link();
      cloud.corrupt = true;
      await expectLater(
        record('return-invalid'),
        throwsA(predicate((e) => '$e'.contains('RETURN_RECEIPT_INVALID'))),
      );
      expect(await AppDatabase.instance.db.query('sale_returns'), isEmpty);
      expect(
        (await AppDatabase.instance.db.query('products')).single['stock_qty'],
        7,
      );
    },
  );
  test(
    'legacy local credit migrates without changing immutable history or adding local stock again',
    () async {
      await record('return-legacy');
      final db = AppDatabase.instance.db,
          header = (await AppDatabase.instance.db.query('sale_returns')).single;
      final items = await db.query('sale_return_items');
      await link();
      await returns.synchronize();
      expect((await db.query('sale_returns')).single, header);
      expect(await db.query('sale_return_items'), items);
      expect((await db.query('products')).single['stock_qty'], 8);
      expect(
        (await db.query('return_sync')).single['canonical_id'],
        'canonical-return-legacy',
      );
      expect(await SaleReturnService.hasUnconfirmedLocalReturns(db), false);
    },
  );
  test(
    'unavailable protocol preserves local credits and sync boundary',
    () async {
      await record('return-gated');
      await link();
      cloud.ready = false;
      await expectLater(
        returns.synchronize(),
        throwsA(predicate((e) => '$e'.contains('RETURN_BACKEND_REQUIRED'))),
      );
      expect(cloud.calls, 0);
      expect(
        await SaleReturnService.hasUnconfirmedLocalReturns(
          AppDatabase.instance.db,
        ),
        true,
      );
    },
  );
  test(
    'account change never replays a pending operation under another owner',
    () async {
      await link();
      cloud.lose = true;
      await expectLater(record('return-account'), throwsA(anything));
      cloud.actor = 'different';
      cloud.receipts.clear();
      await expectLater(
        returns.synchronize(),
        throwsA(predicate((e) => '$e'.contains('RETURN_ACCOUNT_CHANGED'))),
      );
      expect(cloud.calls, 1);
      expect(await AppDatabase.instance.db.query('sale_returns'), isEmpty);
    },
  );
  test(
    'imported other-till receipt credit appears once with positive original report lines',
    () async {
      await link();
      await AppDatabase.instance.db.update(
        'orders',
        {'source': 'web'},
        where: 'id=?',
        whereArgs: [sale.id],
      );
      await AppDatabase.instance.db.delete('order_items');
      final preview = cloud.preview({
        'lines': [
          {'quantity': 1, 'restock': true},
        ],
      });
      cloud.receipts['elsewhere'] = {
        ...preview,
        'id': 'canonical-foreign',
        'operationId': 'elsewhere',
        'actorUid': 'owner',
        'fingerprint': 'canonical',
        'reason': 'Other till',
        'method': 'cash',
        'sequence': 1,
        'createdAt': '2026-10-31T08:00:00.000Z',
      };
      final states = await AppDatabase.instance.db.query('cloud_order_state');
      final snapshot = Map<String, dynamic>.from(
        jsonDecode(states.single['snapshot_json'] as String) as Map,
      );
      snapshot.addAll(
        encodeFirestoreFields({
          'returnSummary': {'version': 1},
        }),
      );
      await AppDatabase.instance.db.update('cloud_order_state', {
        'snapshot_json': jsonEncode(snapshot),
      });
      await returns.synchronize();
      await returns.synchronize();
      final db = AppDatabase.instance.db;
      expect((await db.query('sale_returns')).length, 1);
      expect((await db.query('sale_returns')).single['actor_id'], 0);
      final totals = await AnalyticsService().topProducts();
      expect(totals.single['total_qty'], 2);
      expect(totals.single['total_revenue'], closeTo(6.67, .0001));
      final report = await ReportsService().profit();
      expect(report.orders, 1);
    },
  );
  test(
    'server-confirmed cancellation retains request and unblocks a fresh preview without credit or stock change',
    () async {
      await link();
      cloud.rejectBeforeCommit = true;
      await expectLater(record('return-cancel'), throwsA(anything));
      await returns.resolvePending(operationId: 'return-cancel', actorId: 1);
      final db = AppDatabase.instance.db;
      expect((await db.query('return_sync')).single['status'], 'cancelled');
      expect((await db.query('return_sync')).single['payload_json'], isNotNull);
      expect(await db.query('sale_returns'), isEmpty);
      expect(
        await SaleReturnService.hasPendingStockReturn(db, item.productId),
        false,
      );
      await returns.synchronize();
      cloud.rejectBeforeCommit = false;
      await record('return-after-cancel');
      expect((await db.query('sale_returns')).length, 1);
    },
  );
  test(
    'resolution of an already committed request recovers its original credit instead of cancelling it',
    () async {
      await link();
      cloud.lose = true;
      await expectLater(record('return-resolve'), throwsA(anything));
      await returns.resolvePending(operationId: 'return-resolve', actorId: 1);
      expect(cloud.cancelled, isEmpty);
      expect((await AppDatabase.instance.db.query('sale_returns')).length, 1);
      expect(
        (await AppDatabase.instance.db.query('products')).single['stock_qty'],
        8,
      );
    },
  );
  test(
    'imported delivery income and a full canonical credit balance without losing delivery or product quantities',
    () async {
      await link();
      final db = AppDatabase.instance.db;
      await db.update(
        'orders',
        {
          'source': 'web',
          'total_amount': 12,
          'paid_amount': 12,
          'delivery_fee': 2,
        },
        where: 'id=?',
        whereArgs: [sale.id],
      );
      await db.delete('order_items');
      final state = (await db.query('cloud_order_state')).single;
      final fields = Map<String, dynamic>.from(
        jsonDecode(state['receipt_json'] as String) as Map,
      )..addAll(
        encodeFirestoreFields({
          'deliveryFee': 2,
          'returnSummary': {'version': 1},
        }),
      );
      await db.update('cloud_order_state', {
        'receipt_json': jsonEncode(fields),
        'snapshot_json': jsonEncode(fields),
      });
      var report = await ReportsService().profit();
      expect(report.sales, 12);
      expect(report.deliveryFees, 2);
      final preview = cloud.preview({
        'lines': [
          {'quantity': 3, 'restock': true},
        ],
      });
      final line = Map<String, dynamic>.from(
        (preview['items'] as List).single as Map,
      )..addAll({'totalAmount': 12, 'deliveryFee': 2});
      cloud.receipts['full-delivery'] = {
        ...preview,
        'totalAmount': 12,
        'deliveryFee': 2,
        'items': [line],
        'id': 'canonical-delivery',
        'operationId': 'full-delivery',
        'actorUid': 'owner',
        'fingerprint': 'delivery',
        'reason': 'Full return',
        'method': 'cash',
        'sequence': 1,
        'createdAt': '2026-10-31T08:00:00.000Z',
      };
      await returns.synchronize();
      report = await ReportsService().profit();
      expect(report.sales, 0);
      expect(report.profit, 0);
      expect(report.deliveryFees, 0);
      expect((await AnalyticsService().topProducts()).single['total_qty'], 0);
      final entries = await db.query('pos_financial_entries');
      expect(entries.map((r) => r['delivery_fee']).toSet(), {2.0, -2.0});
    },
  );
  test(
    'schema 27 migration restores original delivery fee from frozen cloud receipt without changing sale money',
    () async {
      await link();
      final db = AppDatabase.instance.db;
      await db.update(
        'orders',
        {'source': 'web', 'total_amount': 12, 'paid_amount': 12},
        where: 'id=?',
        whereArgs: [sale.id],
      );
      final state = (await db.query('cloud_order_state')).single;
      final fields = Map<String, dynamic>.from(
        jsonDecode(state['receipt_json'] as String) as Map,
      )..addAll(encodeFirestoreFields({'deliveryFee': 2}));
      await db.update('cloud_order_state', {
        'receipt_json': jsonEncode(fields),
      });
      await db.execute('DROP VIEW pos_financial_entries');
      await db.execute('DROP TRIGGER returned_sale_immutable');
      await db.execute('ALTER TABLE orders DROP COLUMN delivery_fee');
      await db.execute('ALTER TABLE sale_returns DROP COLUMN delivery_fee');
      await db.execute('PRAGMA user_version=27');
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final migrated = (await AppDatabase.instance.db.query('orders')).single;
      expect(migrated['total_amount'], 12);
      expect(migrated['delivery_fee'], 2);
      expect(
        (await AppDatabase.instance.db.query('pos_financial_entries')).length,
        1,
      );
    },
  );
}
