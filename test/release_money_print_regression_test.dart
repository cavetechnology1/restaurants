// Regression coverage uses isolated SQLite and a synthetic printing platform only.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/utils/money.dart';
import 'package:cave_restaurants/core/utils/restaurant.dart';
import 'package:printing/printing.dart';
import 'package:printing/src/interface.dart';
import 'package:pdf/pdf.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _CancelledPrinter extends Fake
    with MockPlatformInterfaceMixin
    implements PrintingPlatform {
  _CancelledPrinter({this.throwError = false});
  final bool throwError;
  @override
  Future<List<Printer>> listPrinters() async => [
    const Printer(url: 'audit:synthetic', name: 'Audit Thermal'),
  ];
  @override
  Future<bool> layoutPdf(
    Printer? printer,
    LayoutCallback onLayout,
    String name,
    PdfPageFormat format,
    bool dynamicLayout,
    bool usePrinterSettings,
    OutputType outputType,
    bool forceCustomPrintPaper,
  ) async {
    if (throwError) throw StateError('Synthetic printer failure');
    return false;
  }
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late int userId;
  late ProductEntity product;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('cave_release_audit_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    userId = (await db.query('users', limit: 1)).first['id'] as int;
    final id = await db.insert('products', {
      'name': 'Synthetic audit product',
      'sku': 'AUDIT',
      'barcode': 'AUDIT',
      'cost_price': 0,
      'sell_price': 0.1,
      'stock_qty': 10,
      'currency_code': 'USD',
    });
    product = ProductEntity.fromMap(
      (await db.query('products', where: 'id = ?', whereArgs: [id])).first,
    );
    await db.insert('currencies', {
      'code': 'LBP',
      'name': 'Lebanese Pound',
      'symbol': 'LBP',
      'rate_to_base': 90000.0,
    });
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });
  Future<OrderEntity> sale({
    double quantity = 3,
    double paid = 0.3,
    String currency = 'USD',
    double rate = 1,
  }) => OrderService().createOrder(
    items: [CartItem(product: product, qty: quantity, unitPrice: 0.1)],
    userId: userId,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: paid,
    paymentMethod: 'card',
    currencyCode: currency,
    exchangeRate: rate,
  );
  test('exact displayed 0.30 payment settles without phantom due', () async {
    final order = await sale();
    expect(order.status, 'completed');
    expect(order.dueAmount, 0);
    expect(
      (await OrderService().listDueOrders()).map((o) => o.id),
      isNot(contains(order.id)),
    );
  });
  test(
    'base amounts retain authoritative shop currency despite display label',
    () async {
      final order = await sale(
        quantity: 10,
        paid: 1,
        currency: 'LBP',
        rate: 90000,
      );
      expect(order.totalAmount, 1);
      expect(order.currencyCode, 'USD');
      expect(order.exchangeRate, 1);
    },
  );
  test('settled due cannot be paid again from a stale view', () async {
    final order = await sale(quantity: 10, paid: 0);
    final service = OrderService();
    await service.recordDuePayment(
      orderId: order.id,
      amount: 1,
      method: 'cash',
      userId: userId,
    );
    await expectLater(
      service.recordDuePayment(
        orderId: order.id,
        amount: 1,
        method: 'cash',
        userId: userId,
      ),
      throwsStateError,
    );
    final saved = (await service.getById(order.id))!;
    expect(saved.paidAmount, 1);
    expect(saved.dueAmount, 0);
    expect(await service.getDuePayments(order.id), hasLength(1));
  });
  test('false print result produces a local fallback receipt', () async {
    final previous = PrintingPlatform.instance;
    PrintingPlatform.instance = _CancelledPrinter();
    try {
      final order = await sale(quantity: 10, paid: 1);
      final service = PrintService();
      final result = await service.printReceiptResult(
        sale: order,
        items: await OrderService().getItems(order.id),
        shop: const ShopProfile(
          name: 'Synthetic Audit Shop',
          baseCurrency: 'USD',
        ),
        receiptSettings: const ReceiptSettings(),
        preferredPrinterName: 'Audit Thermal',
      );
      expect(result.physical, ReceiptPhysicalOutcome.unknown);
      expect(result.hasExport, true);
      expect(service.lastUsedFallback, true);
      expect(await File(service.lastFallbackPdfPath!).exists(), true);
    } finally {
      PrintingPlatform.instance = previous;
    }
  });
  test(
    'control: thrown synthetic print failure produces a fallback PDF',
    () async {
      final previous = PrintingPlatform.instance;
      PrintingPlatform.instance = _CancelledPrinter(throwError: true);
      try {
        final order = await sale(quantity: 10, paid: 1);
        final service = PrintService();
        final result = await service.printReceiptResult(
          sale: order,
          items: await OrderService().getItems(order.id),
          shop: const ShopProfile(
            name: 'Synthetic Audit Shop',
            baseCurrency: 'USD',
          ),
          receiptSettings: const ReceiptSettings(),
          preferredPrinterName: 'Audit Thermal',
        );
        expect(result.physical, ReceiptPhysicalOutcome.unknown);
      expect(result.hasExport, true);
        expect(service.lastUsedFallback, true);
        expect(await File(service.lastFallbackPdfPath!).exists(), true);
      } finally {
        PrintingPlatform.instance = previous;
      }
    },
  );
  test(
    'same due operation ID is retry-safe, including concurrent requests',
    () async {
      final order = await sale(quantity: 10, paid: 0);
      final service = OrderService();
      final ids = await Future.wait(
        List.generate(
          2,
          (_) => service.recordDuePayment(
            orderId: order.id,
            amount: 1,
            method: 'cash',
            userId: userId,
            operationId: 'payment-001',
          ),
        ),
      );
      expect(ids[0], ids[1]);
      expect(await service.getDuePayments(order.id), hasLength(1));
      expect((await service.getById(order.id))!.dueAmount, 0);
      await expectLater(
        service.recordDuePayment(
          orderId: order.id,
          amount: 0.5,
          method: 'cash',
          userId: userId,
          operationId: 'payment-001',
        ),
        throwsStateError,
      );
    },
  );
  test(
    'overpayment/nonfinite/negative due entry cannot alter the transaction',
    () async {
      final order = await sale(quantity: 10, paid: 0);
      final service = OrderService();
      await expectLater(
        service.recordDuePayment(
          orderId: order.id,
          amount: 1.01,
          method: 'cash',
          userId: userId,
        ),
        throwsStateError,
      );
      for (final amount in [double.nan, double.infinity, -1.0, 0.0]) {
        await expectLater(
          service.recordDuePayment(
            orderId: order.id,
            amount: amount,
            method: 'cash',
            userId: userId,
          ),
          throwsArgumentError,
        );
      }
      expect(await service.getDuePayments(order.id), isEmpty);
      expect((await service.getById(order.id))!.dueAmount, 1);
    },
  );
  test(
    'three-decimal currency snapshot survives later settings changes',
    () async {
      final db = AppDatabase.instance.db;
      await db.insert('currencies', {
        'code': 'JOD',
        'name': 'Jordanian Dinar',
        'symbol': 'JOD',
        'rate_to_base': 1,
        'decimal_places': 3,
      });
      await db.update('shop_profile', {'base_currency': 'JOD'}, where: 'id=1');
      final order = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 1.001)],
        userId: userId,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 1,
        paymentMethod: 'card',
        currencyCode: 'JOD',
        exchangeRate: 1,
      );
      expect(order.totalAmount, 1.001);
      expect(order.dueAmount, 0.001);
      expect(order.currencyDecimalPlaces, 3);
      await db.update(
        'currencies',
        {'decimal_places': 2},
        where: 'code=?',
        whereArgs: ['JOD'],
      );
      await OrderService().recordDuePayment(
        orderId: order.id,
        amount: 0.001,
        method: 'cash',
        userId: userId,
      );
      expect((await OrderService().getById(order.id))!.dueAmount, 0);
    },
  );
  test(
    'v24 upgrade preserves monetary rows and adds retry/precision metadata',
    () async {
      final order = await sale(quantity: 10, paid: 0);
      final db = AppDatabase.instance.db;
      await db.execute('DROP INDEX idx_due_payment_operation');
      await db.execute('ALTER TABLE due_payments DROP COLUMN operation_id');
      await db.execute(
        'ALTER TABLE orders DROP COLUMN currency_decimal_places',
      );
      await db.execute('PRAGMA user_version=24');
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final restored = (await OrderService().getById(order.id))!;
      expect(restored.totalAmount, 1);
      expect(restored.dueAmount, 1);
      expect(restored.currencyDecimalPlaces, isNull);
      await OrderService().recordDuePayment(
        orderId: order.id,
        amount: 1,
        method: 'cash',
        userId: userId,
        operationId: 'after-upgrade-001',
      );
      expect((await OrderService().getById(order.id))!.dueAmount, 0);
      expect(
        (await AppDatabase.instance.db.rawQuery(
          'PRAGMA user_version',
        )).first.values.first,
        AppDatabase.schemaVersion,
      );
    },
  );
  test('v28 upgrade preserves unbound order and payment rows without inferring identity', () async {
    await AppDatabase.instance.close();
    for (final suffix in ['', '-wal', '-shm']) {
      final file = File('${root.path}/cave_restaurants.db$suffix');
      if (await file.exists()) await file.delete();
    }
    final old=await databaseFactoryFfi.openDatabase('${root.path}/cave_restaurants.db',options:OpenDatabaseOptions(version:28,onCreate:(db,_) async {
      await db.execute('CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT, display_name TEXT, role TEXT, is_active INTEGER)');
      await db.execute("INSERT INTO users VALUES (1,'existing','Existing','owner',1)");
      await db.execute('CREATE TABLE currencies (code TEXT PRIMARY KEY)');await db.execute("INSERT INTO currencies VALUES ('USD')");
      await db.execute('CREATE TABLE shop_profile (id INTEGER PRIMARY KEY)');await db.execute('INSERT INTO shop_profile VALUES (1)');
      await db.execute('CREATE TABLE orders (id INTEGER PRIMARY KEY, total_amount REAL, paid_amount REAL, due_amount REAL)');
      await db.execute('INSERT INTO orders VALUES (1,1,0.5,0.5)');
      await db.execute('CREATE TABLE due_payments (id INTEGER PRIMARY KEY, order_id INTEGER, amount REAL, sync_status TEXT)');
      await db.execute("INSERT INTO due_payments VALUES (1,1,0.5,'pending')");
    }));
    await old.close();await AppDatabase.instance.init();
    final restored=(await AppDatabase.instance.db.query('orders',where:'id=?',whereArgs:[1])).single;
    final due=(await AppDatabase.instance.db.query('due_payments',where:'id=?',whereArgs:[1])).single;
    expect(restored['cloud_actor_uid'],isNull);expect(restored['cloud_shop_id'],isNull);
    expect(due['cloud_actor_uid'],isNull);expect(due['cloud_shop_id'],isNull);
    expect(due['sync_status'],'pending');expect(due['amount'],0.5);
    expect(restored['due_amount'],0.5);
  });
  test(
    'rounded invoice lines and tax sum to the amount charged by the cart',
    () async {
      final order = await OrderService().createOrder(
        items: List.generate(
          3,
          (_) => CartItem(product: product, qty: 0.333, unitPrice: 0.1),
        ),
        userId: userId,
        discountAmount: 0,
        taxAmount: 0.005,
        paidAmount: 0.1,
        paymentMethod: 'card',
        currencyCode: 'USD',
        exchangeRate: 1,
      );
      expect(order.subtotal, 0.09);
      expect(order.taxAmount, 0.01);
      expect(order.totalAmount, 0.1);
      expect(order.dueAmount, 0);
      final lines = await OrderService().getItems(order.id);
      expect(lines.map((line) => line.lineTotal), everyElement(0.03));
    },
  );
  for (final convertedWeighted in [false, true]) {
    test(
      'raw discount survives ${convertedWeighted ? 'inherited weighted' : 'decimal'} line persistence',
      () async {
        final saleProduct =
            convertedWeighted
                ? productForBaseCurrency(
                  product: product.copyWith(
                    sellPrice: 2.01,
                    currencyCode: 'USD',
                  ),
                  baseCurrency: 'USD',
                  currencies: const [
                    CurrencyEntity(
                      code: 'USD',
                      name: 'Dollar',
                      symbol: r'$',
                      rateToBase: 1,
                    ),
                    CurrencyEntity(
                      code: 'LBP',
                      name: 'Pound',
                      symbol: 'LBP',
                      rateToBase: 90000,
                    ),
                  ],
                )
                : product;
        final item = CartItem(
          product: saleProduct,
          qty: convertedWeighted ? 0.5 : 1,
          unitPrice: convertedWeighted ? saleProduct.sellPrice : 1.005,
          discount: 0.004,
        );
        final service = OrderService();
        final order = await service.createOrder(
          items: [item],
          userId: userId,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 1,
          paymentMethod: 'card',
          currencyCode: 'USD',
          exchangeRate: 1,
        );
        final line = (await service.getItems(order.id)).single;
        expect(order.totalAmount, 1);
        expect(order.dueAmount, 0);
        expect(line.discount, item.discount);
        expect(line.unitPrice, item.unitPrice);
        expect(line.lineTotal, 1);
        // The gateway recomputes the canonical rounded line from the saved
        // historical inputs; they must reproduce the original charge.
        expect(
          MoneyPrecision(
            order.currencyDecimalPlaces!,
          ).round(line.unitPrice * line.qty - line.discount),
          line.lineTotal,
        );
      },
    );
  }
  test(
    'JOD discounted service quote persists its three-decimal total',
    () async {
      final db = AppDatabase.instance.db;
      await db.insert('currencies', {
        'code': 'JOD',
        'name': 'Jordanian Dinar',
        'symbol': 'JOD',
        'rate_to_base': 1,
        'decimal_places': 3,
      });
      await db.update('shop_profile', {'base_currency': 'JOD'}, where: 'id=1');
      final precision = MoneyPrecision(3);
      final base = precision.round(1.105 - precision.round(0.1));
      final serviceCharge = serviceChargeFor(base, 10, decimalPlaces: 3);
      final order = await OrderService().createOrder(
        items: [CartItem(product: product, qty: 1, unitPrice: 1.105)],
        userId: userId,
        discountAmount: 0.1,
        taxAmount: 0,
        serviceCharge: serviceCharge,
        serviceChargePercent: 10,
        paidAmount: 1.106,
        paymentMethod: 'card',
        currencyCode: 'JOD',
        exchangeRate: 1,
      );
      expect(order.serviceCharge, 0.101);
      expect(order.totalAmount, 1.106);
      expect(order.dueAmount, 0);
      expect(order.currencyDecimalPlaces, 3);
    },
  );
}
