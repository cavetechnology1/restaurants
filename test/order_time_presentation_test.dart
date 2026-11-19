// PROPOSED causal presenter regressions. No new order-time helper is imported.
// All app IO is limited to an owned temporary SQLite DB and mocked output ports.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:printing/src/interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/dues/due_list_screen.dart';
import 'package:cave_restaurants/features/sales/order_history_screen.dart';
import 'package:cave_restaurants/features/shared/receipt_print_helpers.dart';
import 'package:cave_restaurants/features/shared/whatsapp_receipt.dart';

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('Order-time fixtures forbid network calls.');
  }
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _CapturePrinter extends Fake
    with MockPlatformInterfaceMixin
    implements PrintingPlatform {
  final documents = <List<int>>[];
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
    documents.add(await onLayout(format));
    return false; // No actual print/device submission.
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected physical output: ${invocation.memberName}');
}

String _two(int n) => n.toString().padLeft(2, '0');
String _date(DateTime v) =>
    '${v.year.toString().padLeft(4, '0')}-${_two(v.month)}-${_two(v.day)}  ${_two(v.hour)}:${_two(v.minute)}';
String _sqliteUtc(DateTime instant) {
  final v = instant.toUtc();
  return '${v.year.toString().padLeft(4, '0')}-${_two(v.month)}-${_two(v.day)} ${_two(v.hour)}:${_two(v.minute)}:${_two(v.second)}';
}

String _waDate(DateTime v) =>
    '${_two(v.day)}/${_two(v.month)}/${v.year} ${_two(v.hour)}:${_two(v.minute)}';

// Same bounded standard-font generated-PDF oracle as existing receipt tests.
String _pdfText(List<int> bytes) {
  final encoded = latin1.decode(bytes);
  final chunks = <String>[];
  for (final marker in RegExp(r'\bstream\r?\n').allMatches(encoded)) {
    final objectStart = encoded.lastIndexOf(' obj', marker.start);
    if (objectStart < 0) {
      continue;
    }
    final header = encoded.substring(objectStart, marker.start);
    final length = RegExp(r'/Length\s+(\d+)\b').firstMatch(header);
    if (length == null) {
      continue;
    }
    final size = int.parse(length[1]!);
    final stream = bytes.sublist(marker.end, marker.end + size);
    final decoded =
        header.contains('/FlateDecode')
            ? ZLibDecoder().convert(stream)
            : stream;
    final content = latin1.decode(decoded);
    if (!content.contains('BT')) {
      continue;
    }
    for (final value in RegExp(r'\(((?:\\.|[^\\)])*)\)').allMatches(content)) {
      chunks.add(
        value[1]!.replaceAllMapped(RegExp(r'\\([0-7]{1,3}|.)'), (m) {
          final octal = int.tryParse(m[1]!, radix: 8);
          return octal == null ? m[1]! : String.fromCharCode(octal);
        }),
      );
    }
  }
  expect(chunks, isNotEmpty, reason: 'Read actual generated PDF text');
  return chunks.join(' ').replaceAll(RegExp(r'\s+'), ' ');
}

class _Share extends ConsumerWidget {
  const _Share(this.sale, this.items, this.completed);
  final OrderEntity sale;
  final List<OrderItemEntity> items;
  final void Function(Future<void>) completed;
  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton(
    onPressed:
        () => completed(
          sendReceiptOnWhatsApp(
            context,
            ref,
            sale: sale,
            items: items,
            phone: '+12025550123',
          ),
        ),
    child: const Text('prepare fictional message'),
  );
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: 'Bounded actual provider/widget completion');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late HttpOverrides? previousNetwork;
  late _NoNetwork network;
  late PathProviderPlatform paths;
  late PrintingPlatform previousPrinter;
  late _CapturePrinter printer;
  late ProviderContainer container;
  late UserSession owner;
  late ProductEntity product;
  late CustomerEntity customer;
  late List<Uri> launches;
  final orders = OrderService();
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  const package = MethodChannel('dev.fluttercommunity.plus/package_info');
  final context = Platform.environment['CAVE_TEST_ORDER_TIME_CONTEXT'];

  setUpAll(() async {
    for (final family in ['IBMPlexSans', 'IBMPlexSansArabic']) {
      final loader = FontLoader(family);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        loader.addFont(rootBundle.load('assets/fonts/$family-$weight.ttf'));
      }
      await loader.load();
    }
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fictional-order-time-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    previousPrinter = PrintingPlatform.instance;
    printer = _CapturePrinter();
    PrintingPlatform.instance = printer;
    launches = [];
    previousNetwork = HttpOverrides.current;
    network = _NoNetwork();
    HttpOverrides.global = network;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      package,
      (_) async => {
        'appName': 'Fictional order-time QA',
        'packageName': 'fictional.order.time',
        'version': '1.0.0',
        'buildNumber': '1',
      },
    );
    messenger.setMockMethodCallHandler(launcher, (call) async {
      if (call.method != 'launch') {
        throw StateError('Unexpected browser method');
      }
      launches.add(Uri.parse((call.arguments as Map)['url'] as String));
      return true;
    });
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    await db.update('shop_profile', {
      'name': 'Fictional time shop',
      'base_currency': 'USD',
      'track_stock': 0,
    }, where: 'id=1');
    final actor = (await db.query('users', limit: 1)).single;
    owner = UserSession(
      id: actor['id'] as int,
      username: actor['username'] as String,
      displayName: actor['display_name'] as String,
      role: 'owner',
    );
    final pid = await db.insert('products', {
      'name': 'Fictional time coffee',
      'sku': 'TIME-ONLY',
      'barcode': 'TIME-ONLY',
      'stock_qty': 10,
      'sell_price': 4.5,
      'cost_price': 1,
    });
    product = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [pid])).single,
    );
    final cid = await db.insert('customers', {
      'name': 'Fictional time customer',
    });
    customer = CustomerEntity.fromMap(
      (await db.query('customers', where: 'id=?', whereArgs: [cid])).single,
    );
    container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith((_) => owner),
        cloudSyncEnabledProvider.overrideWith((_) async => false),
        restaurantModeProvider.overrideWith((_) async => false),
        showPremiumFeaturesProvider.overrideWith((_) async => false),
        premiumFeatureAvailableProvider(
          'TABLE_ORDERING',
        ).overrideWith((_) => false),
        authBypassEnabledProvider.overrideWith((_) async => false),
        silentUpdateCheckProvider.overrideWith((_) async => null),
        localStorageHealthProvider.overrideWith((_) => Stream.value(null)),
        licenseStatusProvider.overrideWith(
          (_) => Stream.value(
            LicenseStatus(
              state: LicenseState.none,
              license: null,
              clock: ClockHealth.ok(DateTime.utc(2026)),
            ),
          ),
        ),
      ],
    );
  });
  tearDown(() async {
    expect(network.calls, 0);
    HttpOverrides.global = previousNetwork;
    container.dispose();
    PrintingPlatform.instance = previousPrinter;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', null);
    messenger.setMockMethodCallHandler(package, null);
    messenger.setMockMethodCallHandler(launcher, null);
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = paths;
    await root.delete(recursive: true);
  });

  Future<Map<String, Object?>> economicRows() async {
    final db = AppDatabase.instance.db;
    final names = (await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
        ))
        .map((r) => r['name'] as String)
        .where(
          (name) =>
              {
                'orders',
                'order_items',
                'order_tenders',
                'customers',
                'products',
                'stock_movements',
                'sale_returns',
                'sale_return_items',
                'inventory_context',
                'sale_recovery',
              }.contains(name) ||
              name.startsWith('ingredient_') ||
              name.startsWith('restaurant_sale_requests') ||
              name.startsWith('order_stock_'),
        );
    return {
      for (final name in names) name: await db.query(name, orderBy: 'rowid'),
    };
  }

  Future<OrderEntity> realSale() => orders.createOrder(
    items: [CartItem(product: product, qty: 1, unitPrice: 4.5)],
    userId: owner.id,
    customerId: customer.id,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: 1,
    paymentMethod: 'cash',
    currencyCode: 'USD',
    exchangeRate: 1,
  );
  Future<OrderEntity> fixture(String receipt, String raw) async {
    final id = await AppDatabase.instance.db.insert('orders', {
      'receipt_number': receipt,
      'user_id': owner.id,
      'customer_id': customer.id,
      'subtotal': 4.5,
      'total_amount': 4.5,
      'paid_amount': 1,
      'due_amount': 3.5,
      'currency_code': 'USD',
      'currency_decimal_places': 2,
      'exchange_rate': 1.0,
      'status': 'due',
      'payment_method': 'cash',
      'created_at': raw,
    });
    return (await orders.getById(id))!;
  }

  Future<void> mount(WidgetTester tester, Widget child, String language) async {
    await tester.runAsync(() async {
      await container.read(currencyListProvider.future);
      await container.read(shopProfileProvider.future);
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(2400, 1200);
    addTearDown(tester.view.reset);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(language),
          theme: PosTheme.light(seedColor: Colors.teal),
          supportedLocales: supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: child,
        ),
      ),
    );
  }

  test(
    'actual OrderService SQLite default survives read and PDF/text presentation',
    () async {
      final before = DateTime.now().toUtc().subtract(
        const Duration(seconds: 1),
      );
      final saved = await realSale();
      final after = DateTime.now().toUtc().add(const Duration(seconds: 1));
      expect(
        saved.createdAt,
        matches(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$'),
      );
      // Independent oracle: documented SQLite UTC default, not the new helper.
      final instant = DateTime.parse(
        '${saved.createdAt.replaceFirst(' ', 'T')}Z',
      );
      expect(instant.isBefore(before), isFalse);
      expect(instant.isAfter(after), isFalse);
      final expected = _date(instant.toLocal());
      final reread = (await orders.getById(saved.id))!;
      final rawRows = await economicRows();
      final shop = await container.read(shopProfileProvider.future);
      final items = await orders.getItems(saved.id);
      final text = buildWhatsAppReceiptText(reread, items, shop);
      final rendered = <String, bool>{'text': text.contains(expected)};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (_) async => null);
      for (final rtl in [false, true]) {
        final bytes = await PrintService().receiptPdfBytes(
          sale: reread,
          items: items,
          shop: shop,
          receiptSettings: const ReceiptSettings(logoPosition: 'none'),
          receiptTexts: ReceiptTexts(isRtl: rtl),
        );
        rendered['pdf-$rtl'] = _pdfText(
          bytes,
        ).contains(expected.replaceAll(RegExp(r'\s+'), ' '));
      }
      expect(rendered, {'text': true, 'pdf-false': true, 'pdf-true': true});
      expect(await economicRows(), rawRows);
      expect((await orders.getById(saved.id))!.createdAt, saved.createdAt);
      expect(printer.documents, isEmpty);
      expect(launches, isEmpty);
    },
  );

  for (final language in ['en', 'ar']) {
    testWidgets('actual History Today uses local midnight, $language', (
      tester,
    ) async {
      late DateTime today;
      late Map<String, Object?> rawRows;
      await tester.runAsync(() async {
        final now = DateTime.now();
        today = DateTime(now.year, now.month, now.day);
        await fixture(
          'TIME-TODAY',
          _sqliteUtc(today.add(const Duration(minutes: 30))),
        );
        await fixture(
          'TIME-YESTERDAY',
          _sqliteUtc(today.subtract(const Duration(minutes: 30))),
        );
        rawRows = await economicRows();
      });
      await mount(tester, const OrderHistoryScreen(), language);
      await _until(
        tester,
        () => find.text('TIME-YESTERDAY').evaluate().isNotEmpty,
      );
      expect(find.text('TIME-TODAY'), findsOneWidget);
      final label = AppLocalizations(Locale(language)).tr('today');
      await tester.tap(find.widgetWithText(ChoiceChip, label));
      await tester.pump();
      expect(find.text('TIME-TODAY'), findsOneWidget);
      expect(find.text('TIME-YESTERDAY'), findsNothing);
      expect(
        find.text(_date(today.add(const Duration(minutes: 30)))),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      expect(await tester.runAsync(economicRows), rawRows);
      expect(tester.takeException(), isNull);
      expect(printer.documents, isEmpty);
      expect(launches, isEmpty);
    });

    testWidgets('actual Dues show the local saved sale date, $language', (
      tester,
    ) async {
      late Map<String, Object?> rawRows;
      await tester.runAsync(() async {
        await fixture('TIME-DUE', '2026-11-19 16:41:38');
        rawRows = await economicRows();
      });
      // Expected value originates from a known UTC instant, never the new helper.
      final local = DateTime.utc(2026, 11, 19, 16, 41, 38).toLocal();
      await mount(tester, const DueListScreen(), language);
      await _until(tester, () => find.text('TIME-DUE').evaluate().isNotEmpty);
      expect(find.text(_date(local)), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(await tester.runAsync(economicRows), rawRows);
      expect(tester.takeException(), isNull);
      expect(printer.documents, isEmpty);
      expect(launches, isEmpty);
    });

    testWidgets(
      'actual captured WhatsApp uses the local sale date, $language',
      (tester) async {
        late OrderEntity sale;
        late Map<String, Object?> rawRows;
        await tester.runAsync(() async {
          sale = await fixture('TIME-WHATSAPP', '2026-11-19 16:41:38');
          rawRows = await economicRows();
        });
        final local = DateTime.utc(2026, 11, 19, 16, 41, 38).toLocal();
        var completed = false;
        final errors = <Object>[];
        await mount(
          tester,
          Scaffold(
            body: _Share(sale, const [], (future) {
              future.then<void>(
                (_) => completed = true,
                onError: (Object e, StackTrace s) {
                  errors.add(e);
                  completed = true;
                },
              );
            }),
          ),
          language,
        );
        await tester.tap(find.text('prepare fictional message'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(AppLocalizations(Locale(language)).tr('waReceiptSend')),
        );
        await _until(tester, () => completed);
        expect(errors, isEmpty);
        expect(launches, hasLength(1));
        expect(
          launches.single.queryParameters['text'],
          contains(_waDate(local)),
        );
        await tester.pumpWidget(const SizedBox());
        expect(await tester.runAsync(economicRows), rawRows);
        expect(tester.takeException(), isNull);
        expect(printer.documents, isEmpty);
      },
    );
  }

  test(
    'actual statement PDF uses the order local date without mutating debt',
    () async {
      final sale = await fixture('TIME-STATEMENT', '2026-11-19 16:41:38');
      final rawRows = await economicRows();
      final shop = await container.read(shopProfileProvider.future);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (_) async => null);
      await PrintService().printStatement(
        customer: customer,
        dueSales: [sale],
        totalDue: sale.dueAmount,
        shop: shop,
      );
      expect(printer.documents, hasLength(1));
      final expected = _date(DateTime.utc(2026, 11, 19, 16, 41, 38).toLocal());
      expect(
        _pdfText(printer.documents.single),
        contains(expected.replaceAll(RegExp(r'\s+'), ' ')),
      );
      expect(await economicRows(), rawRows);
      expect(launches, isEmpty);
    },
  );

  if (context != null) {
    test(
      'dedicated presenter qualification uses the requested nonzero timezone',
      () {
        expect({'utc_plus_2', 'utc_minus_5'}, contains(context));
        final local = DateTime.utc(2026, 11, 19, 16, 41, 38).toLocal();
        expect(
          local.timeZoneOffset,
          context == 'utc_plus_2'
              ? const Duration(hours: 2)
              : const Duration(hours: -5),
        );
        expect(
          _date(local),
          context == 'utc_plus_2' ? '2026-11-19  18:41' : '2026-11-19  11:41',
        );
      },
    );
  }
}
