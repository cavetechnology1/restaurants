// Exercise the real saved-order WhatsApp action and real sidebar logout.
// The only records are in disposable SQLite; customer/order delays and all
// outgoing URLs are intercepted. No browser, contacts or live data are used.
import 'dart:async';
import 'dart:io';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/customer_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/sales/order_history_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Customers extends CustomerService {
  _Customers(this.saved) : super(CloudSyncService());
  final CustomerEntity saved;
  Completer<CustomerEntity?>? pending;
  var reads = 0;

  @override
  Future<CustomerEntity?> getById(int id) {
    expect(id, saved.id);
    reads++;
    return pending?.future ?? Future.value(saved);
  }
}

class _Orders extends OrderService {
  _Orders(this.sale, this.items, this.tenders);
  final OrderEntity sale;
  final List<OrderItemEntity> items;
  final List<OrderTenderEntity> tenders;
  Completer<List<OrderItemEntity>>? pendingItems;
  var itemReads = 0;
  var tenderReads = 0;

  @override
  Future<List<OrderItemEntity>> getItems(int id) {
    expect(id, sale.id);
    itemReads++;
    return pendingItems?.future ?? Future.value(items);
  }

  @override
  Future<List<OrderTenderEntity>> getTenders(int id) async {
    expect(id, sale.id);
    tenderReads++;
    return tenders;
  }
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(
    ready(),
    isTrue,
    reason: 'The real UI did not reach its bounded completion state',
  );
}

Finder _sendButton(AppLocalizations t) => find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == t.tr('sendWhatsApp'),
);

Future<Map<String, List<Map<String, Object?>>>> _savedRows() async => {
  for (final table in ['orders', 'order_items', 'order_tenders', 'customers'])
    table: await AppDatabase.instance.db.query(table, orderBy: 'id'),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  const package = MethodChannel('dev.fluttercommunity.plus/package_info');
  late Directory root;
  late PathProviderPlatform previousPaths;
  late _Customers customers;
  late _Orders orders;
  late UserSession cashier;
  late ProviderContainer container;
  late List<Uri> launches;
  late int orderServiceReads;
  late Map<String, List<Map<String, Object?>>> before;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('restaurants-history-wa-qa-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    final userId = await db.insert('users', {
      'username': 'synthetic-history-cashier',
      'display_name': 'Synthetic cashier',
      'role': 'cashier',
      'password_hash': 'synthetic-not-a-login',
      'is_active': 1,
    });
    cashier = UserSession(
      id: userId,
      username: 'synthetic-history-cashier',
      displayName: 'Synthetic cashier',
      role: 'cashier',
    );
    final customerId = await db.insert('customers', {
      'name': 'Synthetic history customer',
      'phone': '+12025550123',
    });
    final orderId = await db.insert('orders', {
      'receipt_number': 'SYNTHETIC-HISTORY-1',
      'customer_id': customerId,
      'customer_name': 'Synthetic history customer',
      'user_id': userId,
      'subtotal': 10.0,
      'discount_amount': 0.0,
      'tax_amount': 0.0,
      'total_amount': 10.0,
      'paid_amount': 10.0,
      'due_amount': 0.0,
      'currency_code': 'USD',
      'currency_decimal_places': 2,
      'exchange_rate': 1.0,
      'status': 'completed',
      'payment_method': 'cash',
      'created_at': '2026-01-02T12:30:00Z',
    });
    final productId = await db.insert('products', {
      'name': 'Synthetic saved tea',
      'sell_price': 5.0,
      'cost_price': 1.0,
      'sku': 'SYNTHETIC-HISTORY-TEA',
      'barcode': 'SYNTHETIC-HISTORY-TEA',
    });
    await db.insert('order_items', {
      'order_id': orderId,
      'product_id': productId,
      'product_name': 'Synthetic saved tea',
      'qty': 2.0,
      'unit_price': 5.0,
      'discount': 0.0,
      'line_total': 10.0,
    });
    await db.update('shop_profile', {
      'name': 'Synthetic history shop',
      'base_currency': 'USD',
    });
    final realOrders = OrderService();
    final sale = (await realOrders.getById(orderId))!;
    orders = _Orders(
      sale,
      await realOrders.getItems(orderId),
      await realOrders.getTenders(orderId),
    );
    customers = _Customers(
      (await CustomerService(CloudSyncService()).getById(customerId))!,
    );
    before = await _savedRows();
    launches = [];
    orderServiceReads = 0;
    container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith((_) => cashier),
        orderListProvider.overrideWith((_) async => [sale]),
        customerServiceProvider.overrideWithValue(customers),
        orderServiceProvider.overrideWith((_) {
          orderServiceReads++;
          return orders;
        }),
        moneyFormatterProvider.overrideWithValue(
          (amount, {code}) => '${code ?? 'USD'} ${amount.toStringAsFixed(2)}',
        ),
        shopProfileProvider.overrideWith(
          (_) async => const ShopProfile(
            name: 'Synthetic history shop',
            baseCurrency: 'USD',
          ),
        ),
        cloudSyncEnabledProvider.overrideWith((_) async => false),
        restaurantModeProvider.overrideWith((_) async => true),
        showPremiumFeaturesProvider.overrideWith((_) async => false),
        premiumFeatureAvailableProvider(
          'TABLE_ORDERING',
        ).overrideWith((_) => true),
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
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      package,
      (_) async => {
        'appName': 'Cave Restaurants',
        'packageName': 'technology.cave.restaurants',
        'version': '1.0.0',
        'buildNumber': '1',
      },
    );
    messenger.setMockMethodCallHandler(launcher, (call) async {
      expect(call.method, 'launch');
      launches.add(Uri.parse((call.arguments as Map)['url'] as String));
      return true;
    });
  });

  tearDown(() async {
    container.dispose();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(launcher, null);
    messenger.setMockMethodCallHandler(package, null);
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  Future<void> open(WidgetTester tester, String language) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(2400, 1200);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(language),
          supportedLocales: supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          routes: {
            Routes.login:
                (_) => const Scaffold(body: Text('synthetic logged-out route')),
          },
          home: const OrderHistoryScreen(),
        ),
      ),
    );
    await _until(
      tester,
      () => find.text('SYNTHETIC-HISTORY-1').evaluate().isNotEmpty,
    );
    expect(find.byType(OrderHistoryScreen), findsOneWidget);
    expect(
      orderServiceReads,
      0,
      reason:
          'The saved fixture list must not eagerly create the action service',
    );
    expect(tester.takeException(), isNull);
  }

  Future<void> send(WidgetTester tester, AppLocalizations t) async {
    final action = _sendButton(t);
    expect(action, findsOneWidget);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pump();
    expect(
      tester.widget<IconButton>(action).onPressed,
      isNull,
      reason: 'Original busy-state guard remains active',
    );
  }

  Future<void> logout(WidgetTester tester, AppLocalizations t) async {
    // AppSidebar's actual logout changes the current session and replaces the
    // actual history route. The delayed callback still belongs to that screen.
    final historyElement = tester.element(find.byType(OrderHistoryScreen));
    await tester.tap(find.byTooltip(t.tr('logout')));
    await _until(tester, () => !historyElement.mounted);
    expect(find.byType(OrderHistoryScreen), findsNothing);
    expect(find.text('synthetic logged-out route'), findsOneWidget);
    expect(container.read(currentUserProvider), isNull);
  }

  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language logout during customer lookup stops the real history receipt action',
      (tester) async {
        customers.pending = Completer<CustomerEntity?>();
        await open(tester, language);
        final t = AppLocalizations(Locale(language));
        await send(tester, t);
        expect(customers.reads, 1);
        expect(orderServiceReads, 0);
        await logout(tester, t);
        customers.pending!.complete(customers.saved);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(orderServiceReads, 0);
        expect(orders.itemReads, 0);
        expect(orders.tenderReads, 0);
        expect(find.byType(AlertDialog), findsNothing);
        expect(launches, isEmpty);
        expect(tester.takeException(), isNull);
        expect(await tester.runAsync(_savedRows), before);
      },
    );
  }

  testWidgets('logout during saved-item lookup prevents unused tender work', (
    tester,
  ) async {
    orders.pendingItems = Completer<List<OrderItemEntity>>();
    await open(tester, 'en');
    final t = AppLocalizations(const Locale('en'));
    await send(tester, t);
    await _until(tester, () => orders.itemReads == 1);
    expect(orderServiceReads, 1);
    await logout(tester, t);
    orders.pendingItems!.complete(orders.items);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(orders.tenderReads, 0);
    expect(find.byType(AlertDialog), findsNothing);
    expect(launches, isEmpty);
    expect(tester.takeException(), isNull);
    expect(await tester.runAsync(_savedRows), before);
  });

  testWidgets(
    'active history action cancels, clears busy state and can reopen through intercepted launch',
    (tester) async {
      await open(tester, 'en');
      final t = AppLocalizations(const Locale('en'));
      await send(tester, t);
      await _until(
        tester,
        () => find.text(t.tr('waReceiptTitle')).evaluate().isNotEmpty,
      );
      expect(customers.reads, 1);
      expect(orders.itemReads, 1);
      expect(orders.tenderReads, 1);
      await tester.tap(find.text(t.tr('cancel')));
      await _until(
        tester,
        () => tester.widget<IconButton>(_sendButton(t)).onPressed != null,
      );
      await _until(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
      expect(launches, isEmpty);
      await send(tester, t);
      await _until(
        tester,
        () => find.text(t.tr('waReceiptTitle')).evaluate().isNotEmpty,
      );
      await tester.tap(find.text(t.tr('waReceiptSend')));
      await _until(tester, () => launches.length == 1);
      await _until(
        tester,
        () => tester.widget<IconButton>(_sendButton(t)).onPressed != null,
      );
      await _until(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
      expect(customers.reads, 2);
      expect(orders.itemReads, 2);
      expect(orders.tenderReads, 2);
      expect(orderServiceReads, 1);
      expect(launches.single.host, 'wa.me');
      expect(
        launches.single.queryParameters['text'],
        contains('SYNTHETIC-HISTORY-1'),
      );
      expect(
        launches.single.queryParameters['text'],
        contains('Synthetic saved tea'),
      );
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
      expect(await tester.runAsync(_savedRows), before);
    },
  );
}
