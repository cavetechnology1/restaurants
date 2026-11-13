// Mixed-currency tender persistence against a real temp SQLite database:
// order_tenders rows survive a real createOrder() call and read back
// correctly via getTenders(), exactly what the checkout dialog and the
// receipt/cloud-sync push both depend on.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/utils/cash_tender.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  late Directory tempDir;
  late OrderService orders;
  late int userId;
  late int productId;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_tenders_test_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();

    await AppDatabase.instance.db.insert('currencies', {
      'code': 'LBP',
      'name': 'Lebanese Pound',
      'symbol': 'LBP',
      'rate_to_base': 90000.0,
    });

    final adminRows = await AppDatabase.instance.db.query('users', limit: 1);
    userId = adminRows.first['id'] as int;

    final products = ProductService(CloudSyncService());
    final created = await products.create(
      const ProductEntity(
        id: 0,
        name: 'Water bottle',
        sku: 'W-1',
        barcode: '111',
        costPrice: 0.3,
        sellPrice: 1.0,
        stockQty: 100,
        lowStockThreshold: 5,
        currencyCode: 'USD',
      ),
    );
    productId = created.id!;
    orders = OrderService();
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<CartItem> cartItem(double qty) async {
    final product = (await ProductService(
      CloudSyncService(),
    ).listProducts()).firstWhere((p) => p.id == productId);
    return CartItem(product: product, qty: qty, unitPrice: product.sellPrice);
  }

  test('a plain sale (no tenders passed) writes no order_tenders rows', () async {
    final sale = await orders.createOrder(
      items: [await cartItem(1)],
      userId: userId,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: 1,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1.0,
    );
    expect(await orders.getTenders(sale.id), isEmpty);
    // Nothing about the pre-existing single-currency path changes.
    expect(sale.paidAmount, 1);
    expect(sale.dueAmount, 0);
  });

  test('pay 10 USD for a 7 USD sale, change given as LBP - rows round-trip', () async {
    final currencies = [
      const CurrencyEntity(code: 'USD', name: 'US Dollar', symbol: r'$', rateToBase: 1),
      const CurrencyEntity(code: 'LBP', name: 'Lebanese Pound', symbol: 'LBP', rateToBase: 90000),
    ];
    final tenderRows = buildTenderRows(
      orderId: 0,
      tenders: const [MoneyLine(currencyCode: 'USD', amount: 10)],
      change: const [MoneyLine(currencyCode: 'LBP', amount: 270000)],
      currencies: currencies,
      baseCurrencyCode: 'USD',
    );

    final sale = await orders.createOrder(
      items: [await cartItem(7)],
      userId: userId,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: 7, // 10 tendered - 3 (270,000 LBP) change = 7 net
      paymentMethod: 'mixed',
      currencyCode: 'USD',
      exchangeRate: 1.0,
      tenderRows: tenderRows,
    );

    final persisted = await orders.getTenders(sale.id);
    expect(persisted, hasLength(2));

    final tender = persisted.firstWhere((r) => r.kind == 'tender');
    expect(tender.orderId, sale.id);
    expect(tender.currencyCode, 'USD');
    expect(tender.amount, 10);
    expect(tender.amountInBase, 10);

    final change = persisted.firstWhere((r) => r.kind == 'change');
    expect(change.currencyCode, 'LBP');
    expect(change.amount, 270000);
    expect(change.amountInBase, closeTo(3, 0.0001));

    expect(sale.paidAmount, 7);
    expect(sale.paymentMethod, 'mixed');
  });

  test('rows are scoped to their own order, not leaked across sales', () async {
    final currencies = [
      const CurrencyEntity(code: 'USD', name: 'US Dollar', symbol: r'$', rateToBase: 1),
    ];
    final rows = buildTenderRows(
      orderId: 0,
      tenders: const [MoneyLine(currencyCode: 'USD', amount: 5)],
      change: const [],
      currencies: currencies,
      baseCurrencyCode: 'USD',
    );

    final saleA = await orders.createOrder(
      items: [await cartItem(1)],
      userId: userId,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: 1,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1.0,
    );
    final saleB = await orders.createOrder(
      items: [await cartItem(1)],
      userId: userId,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: 5,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1.0,
      tenderRows: rows,
    );

    expect(await orders.getTenders(saleA.id), isEmpty);
    expect(await orders.getTenders(saleB.id), hasLength(1));
  });
}
