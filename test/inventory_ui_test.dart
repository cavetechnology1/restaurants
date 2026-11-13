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
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/features/products/inventory_screen.dart';
import 'package:cave_restaurants/features/sales/sale_return_dialog.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/models/entities.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Cloud extends CloudSyncService {
  _Cloud({this.linked = false});
  final bool linked;
  @override
  Future<String?> getLinkedShopId() async => linked ? 'shop' : null;
  @override
  Future<bool> isSyncEnabled() async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final family in ['Poppins', 'Almarai']) {
      await (FontLoader(family)
        ..addFont(rootBundle.load('assets/fonts/$family-Regular.ttf'))).load();
    }
  });
  late Directory root;
  late PathProviderPlatform previous;
  setUp(() async {
    previous = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('inventory_ui_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    ProductService.invalidateGlobalCache();
    await AppDatabase.instance.db.insert('products', {
      'name': 'Part',
      'sku': 'sku',
      'barcode': '',
      'stock_qty': 10,
      'sell_price': 5,
      'cost_price': 2,
    });
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Widget app(
    Widget child,
    String language, {
    bool linked = false,
    double scale = 1,
  }) => ProviderScope(
    overrides: [
      currentUserProvider.overrideWith(
        (ref) => const UserSession(
          id: 1,
          username: 'admin',
          displayName: 'Owner',
          role: 'owner',
        ),
      ),
      cloudSyncServiceProvider.overrideWithValue(_Cloud(linked: linked)),
    ],
    child: MaterialApp(
      locale: Locale(language),
      supportedLocales: supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      theme: PosTheme.light(
        fontFamily: language == 'ar' ? 'Almarai' : 'Poppins',
      ),
      builder:
          (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
      home: child,
    ),
  );
  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language guided count and movement history at minimum desktop size',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 680);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          app(
            const InventoryScreen(),
            language,
            scale: language == 'ar' ? 1.4 : 1,
          ),
        );
        await settle(tester);
        final t = AppLocalizations(Locale(language));
        expect(find.text(t.tr('invTrackingOff')), findsOneWidget);
        await tester.tap(find.byType(DropdownButtonFormField<int>));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Part').last);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).at(0), '7');
        await tester.enterText(find.byType(TextField).at(1), 'Shelf count');
        await tester.ensureVisible(find.text(t.tr('invSaveCount')));
        await tester.tap(find.text(t.tr('invSaveCount')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.tr('confirm')));
        await settle(tester);
        for (
          var tick = 0;
          tick < 10 &&
              find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
          tick++
        ) {
          await settle(tester);
        }
        expect(
          (await tester.runAsync(
            () => AppDatabase.instance.db.query('products'),
          ))!.single['stock_qty'],
          7,
        );
        expect(
          (await tester.runAsync(
            () => AppDatabase.instance.db.query('shop_profile'),
          ))!.single['track_stock'],
          0,
        );
        await tester.tap(find.text(t.tr('invHistory')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Shelf count'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
    testWidgets('$language linked authority and return dialog remain usable', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        app(const InventoryScreen(), language, linked: true),
      );
      await settle(tester);
      expect(find.byType(SwitchListTile), findsNothing);
      final p = ProductEntity.fromMap(
        (await tester.runAsync(
          () => AppDatabase.instance.db.query('products'),
        ))!.single,
      );
      final sale =
          (await tester.runAsync(
            () => OrderService().createOrder(
              userId: 1,
              items: [CartItem(product: p, qty: 2, unitPrice: 5)],
              discountAmount: 0,
              taxAmount: 0,
              paidAmount: 10,
              paymentMethod: 'cash',
              currencyCode: 'USD',
              exchangeRate: 1,
            ),
          ))!;
      await tester.pumpWidget(
        app(
          Builder(
            builder:
                (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showSaleReturnDialog(context, sale),
                    child: const Text('Open return'),
                  ),
                ),
          ),
          language,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open return'));
      await settle(tester);
      final t = AppLocalizations(Locale(language));
      expect(find.textContaining(t.tr('returnRemaining')), findsOneWidget);
      expect(find.text(t.tr('returnScope')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(TextField).at(0), '1');
      await tester.enterText(find.byType(TextField).at(1), 'Unused part');
      await tester.tap(find.text(t.tr('returnPreview')));
      await settle(tester);
      for (
        var tick = 0;
        tick < 10 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
        tick++
      ) {
        await settle(tester);
      }
      expect(
        find.textContaining('${t.tr('returnCredit')}: 5.0'),
        findsOneWidget,
      );
      await tester.tap(find.text(t.tr('returnRecord')));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text(t.tr('confirm')));
      await settle(tester);
      for (
        var tick = 0;
        tick < 10 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
        tick++
      ) {
        await settle(tester);
      }
      expect(
        (await tester.runAsync(
          () => AppDatabase.instance.db.query('sale_returns'),
        ))!.length,
        1,
      );
      expect(
        (await tester.runAsync(
          () => AppDatabase.instance.db.query('products'),
        ))!.single['stock_qty'],
        10,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
