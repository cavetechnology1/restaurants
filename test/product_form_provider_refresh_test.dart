import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/dashboard/dashboard_screen.dart';
import 'package:cave_restaurants/features/dashboard/setup_checklist.dart';
import 'package:cave_restaurants/features/products/product_form_screen.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.directory);
  final String directory;
  @override
  Future<String?> getApplicationSupportPath() async => directory;
  @override
  Future<String?> getApplicationDocumentsPath() async => directory;
  @override
  Future<String?> getTemporaryPath() async => directory;
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  final clock = Stopwatch()..start();
  while (!ready() && clock.elapsed < const Duration(seconds: 8)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), true, reason: 'actual widget and SQLite operation completed');
  expect(tester.takeException(), isNull);
}

void main() {
  late Directory directory;
  late PathProviderPlatform original;
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/package_info'),
          (call) async => {
            'appName': 'Fictional POS',
            'packageName': 'fictional.pos',
            'version': '1.0.0',
            'buildNumber': '1',
          },
        );
    directory = await Directory.systemTemp.createTemp(
      'fictional-product-form-',
    );
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    await PreferencesService().setString('setup_checklist_dismissed', 'true');
    ProductService.invalidateGlobalCache();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    ProductService.invalidateGlobalCache();
    PathProviderPlatform.instance = original;
    await directory.delete(recursive: true);
  });
  testWidgets(
    'dashboard Add Product saves once and immediately refreshes dashboard and actual POS catalog',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1600, 1200);
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          currentUserProvider.overrideWith(
            (ref) => const UserSession(
              id: 1,
              username: 'owner',
              displayName: 'Fictional Owner',
              role: 'owner',
            ),
          ),
          localeProvider.overrideWith((ref) => const Locale('en')),
          localStorageHealthProvider.overrideWith((ref) => Stream.value(null)),
          silentUpdateCheckProvider.overrideWith((ref) async => null),
          isOnlineProvider.overrideWith((ref) => Stream.value(false)),
          shopPaymentsProvider.overrideWith((ref) async => const []),
          licenseStatusProvider.overrideWith(
            (ref) => Stream.value(
              LicenseStatus(
                state: LicenseState.none,
                license: null,
                clock: ClockHealth.ok(DateTime.now()),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: PosTheme.light(seedColor: Colors.indigo),
            locale: const Locale('en'),
            supportedLocales: supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: const DashboardScreen(),
            routes: {
              Routes.productForm: (_) => const ProductFormScreen(),
              Routes.pos: (_) => const PosScreen(),
            },
          ),
        ),
      );
      await _until(
        tester,
        () =>
            container.read(productListProvider).hasValue &&
            find.text('Add Product').evaluate().isNotEmpty,
      );
      expect(container.read(productListProvider).value, isEmpty);
      await tester.ensureVisible(
        find.widgetWithText(ActionChip, 'Add Product'),
      );
      await tester.tap(find.widgetWithText(ActionChip, 'Add Product'));
      await tester.pump();
      await _until(
        tester,
        () =>
            find.byType(ProductFormScreen).evaluate().isNotEmpty &&
            find
                .widgetWithText(TextFormField, 'Product Name')
                .evaluate()
                .isNotEmpty,
      );
      Future<void> field(String label, String value) async {
        final f = find.widgetWithText(TextFormField, label);
        await tester.ensureVisible(f);
        await tester.enterText(f, value);
      }

      await field('Product Name', 'QA Coffee Beans');
      await field('SKU', 'QA-C01');
      await field('Cost Price', '02.00');
      await field('Sell Price', '4.50');
      await field('Stock', '010');
      await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump();
      await _until(
        tester,
        () =>
            find.byType(ProductFormScreen).evaluate().isEmpty &&
            find.byType(DashboardScreen).evaluate().isNotEmpty &&
            !container.read(productListProvider).isLoading,
      );
      final saved = await tester.runAsync(
        () => AppDatabase.instance.db.query('products'),
      );
      expect(saved, hasLength(1));
      expect(saved!.single['sku'], 'QA-C01');
      expect(saved.single['cost_price'], 2.0);
      expect(saved.single['sell_price'], 4.5);
      expect(saved.single['stock_qty'], 10.0);
      final dashboardProducts = container.read(productListProvider).value!;
      final stats =
          find
              .ancestor(
                of: find.text('Total Products'),
                matching: find.byType(Card),
              )
              .first;
      final refreshedStat =
          find
              .descendant(of: stats, matching: find.text('1'))
              .evaluate()
              .isNotEmpty;
      await tester.ensureVisible(
        find.widgetWithText(ActionChip, 'New Order (F2)'),
      );
      await tester.tap(find.widgetWithText(ActionChip, 'New Order (F2)'));
      await tester.pump();
      await _until(
        tester,
        () =>
            find.byType(PosScreen).evaluate().isNotEmpty &&
            !container.read(productListProvider).isLoading,
      );
      expect(
        dashboardProducts.map((p) => p.sku),
        ['QA-C01'],
        reason:
            'saved form invalidates the shared catalog provider for all entry routes',
      );
      expect(
        refreshedStat,
        true,
        reason:
            'Dashboard shows the saved product without restart or a Products-screen visit',
      );
      expect(find.text('QA Coffee Beans'), findsOneWidget);
      expect(find.text('No products found.'), findsNothing);
      expect(
        (await tester.runAsync(
          () => AppDatabase.instance.db.query('products'),
        ))!.length,
        1,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
  for (final language in ['en', 'ar']) {
    testWidgets(
      'capability-gated $language setup preserves local readiness and optional legacy link',
      (tester) async {
        await tester.runAsync(
          () => PreferencesService().setString(
            'setup_checklist_dismissed',
            'false',
          ),
        );
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1200, 1200);
        addTearDown(tester.view.reset);
        var legacyReads = 0;
        const legacy = PosProductBoundary.legacyShopsEnabled;
        const expectedSteps = legacy ? 6 : 5;
        final container = ProviderContainer(
          overrides: [
            productListProvider.overrideWith((ref) async => const []),
            categoryListProvider.overrideWith((ref) async => const []),
            orderListProvider.overrideWith((ref) async => const []),
            preferredPrinterNameProvider.overrideWith((ref) async => null),
            cloudSyncLinkedShopIdProvider.overrideWith((ref) async {
              legacyReads++;
              return 'retained-old-shop';
            }),
          ],
        );
        addTearDown(container.dispose);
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
              home: const Scaffold(
                body: SingleChildScrollView(child: SetupChecklist()),
              ),
            ),
          ),
        );
        await _until(
          tester,
          () =>
              find.byType(ListTile).evaluate().length == expectedSteps &&
              !container.read(shopProfileProvider).isLoading &&
              (!legacy ||
                  container.read(cloudSyncLinkedShopIdProvider).hasValue),
        );
        expect(
          find.text(
            language == 'ar' ? 'جهّز مطعمك' : 'Prepare your restaurant',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            language == 'ar'
                ? 'اربط متجرك الإلكتروني'
                : 'Connect your online shop',
          ),
          legacy ? findsOneWidget : findsNothing,
        );
        expect(find.byType(ListTile), findsNWidgets(expectedSteps));
        expect(legacyReads, legacy ? 1 : 0);
        if (legacy) {
          final onlineTile = tester.widget<ListTile>(
            find
                .ancestor(
                  of: find.text(
                    language == 'ar'
                        ? 'اربط متجرك الإلكتروني'
                        : 'Connect your online shop',
                  ),
                  matching: find.byType(ListTile),
                )
                .first,
          );
          expect((onlineTile.leading as Icon).icon, Icons.check_circle);
          expect(
            onlineTile.trailing,
            isNull,
            reason:
                'The retained link completes the optional step without a new connect action',
          );
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  }
}
