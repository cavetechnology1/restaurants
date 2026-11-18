// Actual PDF output with standard built-in fonts; no printer or customer data.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:printing/printing.dart';
import 'package:printing/src/interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/currency_service.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/utils/saved_receipt_money.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _NoPrinter extends Fake
    with MockPlatformInterfaceMixin
    implements PrintingPlatform {
  int calls = 0;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls++;
    throw StateError('No platform output allowed');
  }

  @override
  Future<List<Printer>> listPrinters() async {
    calls++;
    throw StateError('No actual printer access');
  }
}

// Read only this package's generated standard-font content streams. This is
// a regression oracle, not a general PDF parser. Lengths preserve binary data;
// unsupported content must fail rather than silently yielding empty text.
String _pdfText(List<int> bytes) {
  final encoded = latin1.decode(bytes);
  final chunks = <String>[];
  for (final marker in RegExp(r'\bstream\r?\n').allMatches(encoded)) {
    final objectStart = encoded.lastIndexOf(' obj', marker.start);
    if (objectStart < 0) continue;
    final header = encoded.substring(objectStart, marker.start);
    final length = RegExp(r'/Length\s+(\d+)\b').firstMatch(header);
    if (length == null) continue;
    final size = int.parse(length[1]!);
    final stream = bytes.sublist(marker.end, marker.end + size);
    final decoded =
        header.contains('/FlateDecode')
            ? ZLibDecoder().convert(stream)
            : stream;
    final content = latin1.decode(decoded);
    if (!content.contains('BT')) continue;
    for (final value in RegExp(r'\(((?:\\.|[^\\)])*)\)').allMatches(content)) {
      chunks.add(
        value[1]!.replaceAllMapped(RegExp(r'\\([0-7]{1,3}|.)'), (m) {
          final octal = int.tryParse(m[1]!, radix: 8);
          return octal == null ? m[1]! : String.fromCharCode(octal);
        }),
      );
    }
  }
  expect(chunks, isNotEmpty, reason: 'Actual generated PDF must contain text');
  return chunks.join(' ').replaceAll(RegExp(r'\s+'), ' ');
}

OrderEntity _sale({
  int? places = 3,
  String code = 'JOD',
  double total = 1.001,
  double paid = 1,
  double due = .001,
  double percent = 0,
}) => OrderEntity(
  id: 1,
  receiptNumber: 'SYNTHETIC-PDF',
  userId: 1,
  subtotal: total,
  discountAmount: 0,
  taxAmount: 0,
  totalAmount: total,
  paidAmount: paid,
  dueAmount: due,
  currencyCode: code,
  currencyDecimalPlaces: places,
  exchangeRate: 1,
  paymentMethod: 'cash',
  status: 'due',
  serviceChargePercent: percent,
  createdAt: '2026-11-18T12:00:00Z',
);
OrderItemEntity _item({
  String name = 'Original synthetic item',
  double price = 1.001,
  double qty = 1,
}) => OrderItemEntity(
  id: 1,
  orderId: 1,
  productId: 1,
  productName: name,
  qty: qty,
  unitPrice: price,
  discount: 0,
  lineTotal: price,
);
OrderTenderEntity _tender({
  String code = 'USD',
  double amount = .001,
  double base = .001,
}) => OrderTenderEntity(
  id: 1,
  orderId: 1,
  kind: 'tender',
  currencyCode: code,
  amount: amount,
  amountInBase: base,
);
const _shop = ShopProfile(name: 'Synthetic shop', baseCurrency: 'USD');
const _settings = ReceiptSettings(logoPosition: 'none');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform paths;
  late PrintingPlatform previousPrinter;
  late _NoPrinter printer;
  late List<Map<String, Object?>> currencies;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('saved-pdf-money-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    previousPrinter = PrintingPlatform.instance;
    printer = _NoPrinter();
    PrintingPlatform.instance = printer;
    await expectLater(printer.listPrinters(), throwsStateError);
    expect(printer.calls, 1);
    printer.calls = 0;
    // The real supported missing-font fallback keeps PDF glyphs readable by
    // this portable oracle. Existing bundled-font bidi tests remain unchanged.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (_) async => null);
    await AppDatabase.instance.init();
    await CurrencyService().upsert(
      const CurrencyEntity(
        code: 'JOD',
        name: 'Synthetic edited JOD',
        symbol: 'TODAY-JOD',
        rateToBase: 987,
        decimalPlaces: 2,
        symbolPosition: 'before',
      ),
    );
    expect(
      formatMoney(
        1.001,
        (await CurrencyService().listCurrencies()).firstWhere(
          (c) => c.code == 'JOD',
        ),
        code: 'JOD',
      ),
      'TODAY-JOD 1.00',
    );
    currencies = await AppDatabase.instance.db.query('currencies');
  });
  tearDown(() async {
    expect(printer.calls, 0);
    expect(await AppDatabase.instance.db.query('currencies'), currencies);
    expect(await AppDatabase.instance.db.query('orders'), isEmpty);
    expect(Directory('${root.path}/receipts').existsSync(), isFalse);
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = paths;
    PrintingPlatform.instance = previousPrinter;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
    await root.delete(recursive: true);
  });
  Future<String> render(
    OrderEntity sale, {
    List<OrderItemEntity>? items,
    List<OrderTenderEntity> tenders = const [],
    bool rtl = false,
  }) async => _pdfText(
    await PrintService().receiptPdfBytes(
      sale: sale,
      items: items ?? [_item()],
      tenders: tenders,
      shop: _shop,
      receiptSettings: _settings,
      receiptTexts: ReceiptTexts(isRtl: rtl),
    ),
  );

  for (final rtl in [false, true]) {
    test(
      'actual PDF keeps recorded JOD precision and code, rtl=$rtl',
      () async {
        final text = await render(_sale(), rtl: rtl);
        expect(text, contains('JOD 1.001'));
        expect(text, contains('JOD 1.000'));
        expect(text, contains('JOD 0.001'));
        expect(text, isNot(contains('TODAY-JOD')));
        expect(text, isNot(contains('Raw recorded')));
      },
    );
  }
  for (final places in <int?>[null, -1, 5, 2]) {
    test(
      'missing/invalid/conflicting precision $places preserves raw debt with notice',
      () async {
        final text = await render(_sale(places: places));
        expect(text, contains('JOD 0.001'));
        expect(text, contains('JOD 1.001'));
        expect(text, contains('Raw recorded amounts shown.'));
        expect(text, isNot(contains('JOD 0.00 ')));
      },
    );
  }
  test(
    'foreign tender has raw own unit and no invented current precision',
    () async {
      final text = await render(_sale(), tenders: [_tender()]);
      expect(text, contains('USD 0.001'));
      expect(text, contains('JOD 0.001'));
      expect(
        text,
        contains('without saved currency precision are shown as recorded.'),
      );
    },
  );
  test(
    'missing currency labels remain explicit without relabeling as base',
    () async {
      final text = await render(_sale(code: ''));
      expect(text, contains('Currency not recorded 0.001'));
      expect(text, contains('Amounts use the saved precision.'));
      expect(text, isNot(contains('USD')));
    },
  );
  test('unknown recorded unit retains its exact identity', () async {
    expect(await render(_sale(code: 'ZZZ')), contains('ZZZ 0.001'));
  });
  test(
    'accepted binary noise displays .30 but real tiny fractions do not disappear',
    () async {
      final text = await render(
        _sale(places: 2, total: .1 + .2, paid: .3, due: 0),
        items: [_item(price: .1 + .2)],
      );
      expect(text, contains('JOD 0.30'));
      expect(text, isNot(contains('Raw recorded')));
    },
  );
  test(
    'item source conflict makes all receipt money raw without changing totals',
    () async {
      final text = await render(
        _sale(places: 2, total: 1, paid: 1, due: 0),
        items: [_item(price: .001)],
      );
      expect(text, contains('0.001'));
      expect(text, contains('Raw recorded amounts'));
    },
  );
  test('lists are snapshotted before asynchronous rendering starts', () async {
    final items = [_item()];
    final tenders = [_tender()];
    final future = PrintService().receiptPdfBytes(
      sale: _sale(),
      items: items,
      tenders: tenders,
      shop: _shop,
      receiptSettings: _settings,
    );
    items.clear();
    items.add(_item(name: 'Altered after request', price: 999));
    tenders.clear();
    tenders.add(_tender(code: 'WRONG', amount: 999));
    final text = _pdfText(await future);
    expect(text, contains('Original synthetic item'));
    expect(text, contains('USD 0.001'));
    expect(text, isNot(contains('Altered')));
    expect(text, isNot(contains('WRONG')));
  });
  const sourceColumns = {
    'subtotal': 'subtotal',
    'discount': 'discount_amount',
    'tax': 'tax_amount',
    'paid': 'paid_amount',
    'due': 'due_amount',
    'service': 'service_charge',
  };
  for (final field in [
    'total',
    'price',
    'qty',
    'tender',
    'base',
    'percent',
    ...sourceColumns.keys,
  ]) {
    test(
      'invalid $field cannot produce bytes, physical output or fallback files',
      () async {
        final sale = OrderEntity.fromMap({
          ..._sale(
            total: field == 'total' ? double.nan : 1.001,
            percent: field == 'percent' ? double.infinity : 0,
          ).toMap(),
          if (sourceColumns.containsKey(field))
            sourceColumns[field]!: double.negativeInfinity,
        });
        final items = [
          _item(
            price: field == 'price' ? double.nan : 1.001,
            qty: field == 'qty' ? double.infinity : 1,
          ),
        ];
        final tenders = [
          _tender(
            amount: field == 'tender' ? double.nan : .001,
            base: field == 'base' ? double.infinity : .001,
          ),
        ];
        final service = PrintService();
        await expectLater(
          service.receiptPdfBytes(
            sale: sale,
            items: items,
            tenders: tenders,
            shop: _shop,
            receiptSettings: _settings,
          ),
          throwsArgumentError,
        );
        final result = await service.printReceiptResult(
          sale: sale,
          items: items,
          tenders: tenders,
          shop: _shop,
          receiptSettings: _settings,
        );
        expect(result.physical, ReceiptPhysicalOutcome.notAttempted);
        expect(result.hasExport, isFalse);
        expect(result.invalidRecordedAmounts, isTrue);
        expect(result.message, contains('invalid recorded amounts'));
        expect(result.messageFor(true), contains('غير صالحة'));
        expect(service.lastUsedFallback, isFalse);
        expect(service.lastFallbackPdfPath, isNull);
        expect(service.lastFallbackImagePath, isNull);
        expect(printer.calls, 0);
      },
    );
  }
  for (final code in ['', 'JOD']) {
    test('unidentified tender stays raw when sale code is "$code"', () async {
      final text = await render(
        _sale(code: code, places: 2, total: 1, paid: 1, due: 0),
        items: [_item(price: 1)],
        tenders: [_tender(code: '', amount: .001)],
      );
      expect(text, contains('Currency not recorded 0.001'));
      expect(
        text,
        contains('without saved currency precision are shown as recorded.'),
      );
      expect(text, isNot(contains('Raw recorded amounts shown.')));
      expect(
        text,
        contains('${code.isEmpty ? 'Currency not recorded' : code} 1.00'),
      );
    });
  }
  test(
    'same nonblank recorded tender identity uses the sale precision',
    () async {
      final text = await render(
        _sale(),
        tenders: [_tender(code: 'JOD', amount: 2)],
      );
      expect(text, contains('JOD 2.000'));
      expect(text, isNot(contains('without saved currency precision')));
    },
  );
  test(
    'blank tender identity cannot qualify or contaminate own sale precision',
    () {
      final money = SavedReceiptMoney(
        sale: _sale(code: '', places: 2, total: 1, paid: 1, due: 0),
        items: [_item(price: 1)],
        tenders: [_tender(code: '', amount: .001)],
      );
      expect(money.precision.usable, isTrue);
      expect(money.format(1, ''), 'Currency not recorded 1.00');
      expect(
        money.format(.001, '', tender: true),
        'Currency not recorded 0.001',
      );
      expect(money.hasUnqualifiedTenders, isTrue);
    },
  );
  test('direct display model cannot format a nonfinite computed value', () {
    final money = SavedReceiptMoney(
      sale: _sale(),
      items: [_item()],
      tenders: const [],
    );
    expect(() => money.format(double.infinity, 'JOD'), throwsArgumentError);
  });
}
