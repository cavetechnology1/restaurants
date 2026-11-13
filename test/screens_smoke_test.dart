// Every main screen and every Settings page opens without an error or a
// layout overflow - in English and Arabic (right to left), at the app's
// minimum window size and on a full-HD screen - against a real temp database seeded with
// mixed Arabic/English data (products, a customer, a sale with a due).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/customer_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/local_storage_health.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/analytics/analytics_screen.dart';
import 'package:cave_restaurants/features/brands/brands_screen.dart';
import 'package:cave_restaurants/features/categories/categories_screen.dart';
import 'package:cave_restaurants/features/customers/customer_form_screen.dart';
import 'package:cave_restaurants/features/customers/customers_screen.dart';
import 'package:cave_restaurants/features/dashboard/dashboard_screen.dart';
import 'package:cave_restaurants/features/dues/due_list_screen.dart';
import 'package:cave_restaurants/features/help/help_center_screen.dart';
import 'package:cave_restaurants/features/products/product_form_screen.dart';
import 'package:cave_restaurants/features/products/products_screen.dart';
import 'package:cave_restaurants/features/sales/order_history_screen.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';
import 'package:cave_restaurants/features/settings/settings_screen.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  @override
  Future<String?> getApplicationSupportPath() async => basePath;
  @override
  Future<String?> getApplicationDocumentsPath() async => basePath;
  @override
  Future<String?> getTemporaryPath() async => basePath;
}

final _screens = <String, Widget Function()>{
  'dashboard': () => const DashboardScreen(),
  'pos': () => const PosScreen(),
  'products': () => const ProductsScreen(),
  'product form': () => const ProductFormScreen(),
  'customers': () => const CustomersScreen(),
  'customer form': () => const CustomerFormScreen(),
  'orders': () => const OrderHistoryScreen(),
  'dues': () => const DueListScreen(),
  'analytics': () => const AnalyticsScreen(),
  'categories': () => const CategoriesScreen(),
  'brands': () => const BrandsScreen(),
  'help center': () => const HelpCenterScreen(),
  for (final page in [
    'account',
    'cloudSync',
    'shop',
    'subscription',
    'currencies',
    'users',
    'receipt',
    'hardware',
    'language',
    'appearance',
    'fonts',
    'backup',
    'security',
    'maintenance',
    'others',
  ])
    'settings/$page': () => SettingsScreen(initialPage: page),
};

Widget _host(
  Widget screen,
  Locale locale, {
  LocalStorageHealth? storageHealth,
}) => ProviderScope(
  overrides: [
    localStorageHealthProvider.overrideWith((_) => Stream.value(storageHealth)),
    currentUserProvider.overrideWith(
      (ref) => const UserSession(
        id: 1,
        username: 'owner',
        displayName: 'صاحب المتجر Owner',
        role: 'owner',
      ),
    ),
    localeProvider.overrideWith((ref) => locale),
    silentUpdateCheckProvider.overrideWith((ref) async => null),
    // Offline: every online-only page shows its offline state instead of
    // reaching the network.
    isOnlineProvider.overrideWith((ref) => Stream.value(false)),
    licenseStatusProvider.overrideWith(
      (ref) => Stream.value(
        LicenseStatus(
          state: LicenseState.none,
          license: null,
          clock: ClockHealth.ok(DateTime.now()),
        ),
      ),
    ),
    shopPaymentsProvider.overrideWith((ref) async => const []),
  ],
  child: MaterialApp(
    theme: PosTheme.light(seedColor: Colors.indigo),
    locale: locale,
    supportedLocales: supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: screen,
  ),
);

/// The window the app sees (MediaQuery) and lays out in. (setSurfaceSize
/// alone would leave MediaQuery at the 800x600 test default.)
Future<void> _window(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  // Real database calls don't resolve on the fake clock.
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _seed() async {
  final db = AppDatabase.instance.db;
  await db.update('shop_profile', {
    'name': 'Corner Shop with a long name for the sidebar',
    'name_ar': 'متجر الزاوية للمواد الغذائية والخضار',
    'phone': '+961 70 123 456',
  });
  await db.insert('currencies', {
    'code': 'LBP',
    'name': 'Lebanese Pound',
    'name_ar': 'ليرة لبنانية',
    'symbol': 'ل.ل',
    'rate_to_base': 89500.0,
    'decimal_places': 0,
    'symbol_position': 'after',
  });
  await db.insert('categories', {'name': 'مشروبات Drinks'});
  final cloud = CloudSyncService();
  final products = ProductService(cloud);
  final created = await products.create(
    const ProductEntity(
      id: 0,
      name: 'عصير برتقال طبيعي Fresh Orange Juice 1L',
      sku: 'OJ-1',
      barcode: '6221000000017',
      costPrice: 1.2,
      sellPrice: 2.5,
      stockQty: 3,
      lowStockThreshold: 5,
      currencyCode: 'USD',
    ),
  );
  final customer = await CustomerService(cloud).create(
    const CustomerEntity(
      id: 0,
      name: 'وائل الخوري Wael Khoury',
      phone: '+961 3 000 111',
    ),
  );
  final product = (await products.listProducts()).firstWhere(
    (p) => p.id == created.id,
  );
  await OrderService().createOrder(
    items: [CartItem(product: product, qty: 2, unitPrice: 2.5)],
    userId: 1,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: 2,
    paymentMethod: 'cash',
    currencyCode: 'USD',
    exchangeRate: 1,
    customerId: customer.id,
  );
}

void main() {
  late Directory temp;

  setUp(() async {
    // Each SQLite fixture also needs its own clock and operation queue.
    // A previous widget test's FakeAsync zone stops running at teardown.
    TrustedClock.instanceOverride = TrustedClock();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/package_info'),
          (call) async =>
              call.method == 'getAll'
                  ? {
                    'appName': 'Cave Restaurants',
                    'packageName': 'technology.cave.restaurants',
                    'version': '1.0.0',
                    'buildNumber': '1',
                  }
                  : null,
        );
    temp = await Directory.systemTemp.createTemp('cave_smoke_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    await _seed();
  });

  tearDown(() async {
    TrustedClock.instanceOverride?.stop();
    TrustedClock.instanceOverride = null;
    await AppDatabase.instance.close();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  testWidgets('low disk space warns without obstructing checkout', (
    tester,
  ) async {
    await _window(tester, const Size(1000, 680));
    await tester.pumpWidget(
      _host(
        const PosScreen(),
        const Locale('en'),
        storageHealth: const LocalStorageHealth(
          databaseBytes: 1,
          imageBytes: 0,
          products: 3,
          customers: 1,
          orders: 1,
          freeBytes: 100,
        ),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('Disk space is low'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await _settle(tester);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final size in const [Size(1000, 680), Size(1920, 1080)]) {
      for (final entry in _screens.entries) {
        testWidgets(
          '${entry.key} · ${locale.languageCode} · ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            await _window(tester, size);
            await tester.pumpWidget(_host(entry.value(), locale));
            // Any error or overflow fails the test on its own, with the
            // widget that caused it.
            await _settle(tester);
            // Leave nothing running into the next test.
            await tester.pumpWidget(const SizedBox());
            await _settle(tester);
          },
        );
      }
    }
  }

  for (final (locale, name) in const [
    (Locale('ar'), 'متجر الزاوية للمواد الغذائية والخضار'),
    (Locale('en'), 'Corner Shop with a long name for the sidebar'),
  ]) {
    testWidgets('the sidebar shows the shop name in ${locale.languageCode}', (
      tester,
    ) async {
      await _window(tester, const Size(1920, 1080));
      await tester.pumpWidget(_host(const DashboardScreen(), locale));
      await _settle(tester);
      expect(find.text(name), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
    });
  }
}
