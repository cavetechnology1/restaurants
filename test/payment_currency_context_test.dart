import 'package:cave_restaurants/features/restaurant/ingredient_cashier_bridge.dart'
    show ingredientCashierPendingProbeProvider;
import 'package:cave_restaurants/core/services/ingredient_checkout_mode.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

class _NoPrint extends PrintService {
  int calls = 0;
  @override
  Future<ReceiptOutputResult> printReceiptResult({
    required OrderEntity sale,
    required List<OrderItemEntity> items,
    required ShopProfile shop,
    List<OrderTenderEntity> tenders = const [],
    String? customerName,
    ReceiptSettings? receiptSettings,
    ReceiptTexts? receiptTexts,
    String? preferredPrinterName,
    String? preferredPrinterId,
    bool allowOsPrintFallback = true,
    bool Function()? authorizeOutput,
  }) async {
    calls++;
    return const ReceiptOutputResult(
      ReceiptPhysicalOutcome.notAttempted,
      reason: 'Fictional test: no printer invocation',
    );
  }
}

class _NoRemote extends CloudSyncService {
  int pushes = 0;
  @override
  Future<CloudSyncResult> pushOrderToCloud(
    OrderEntity order,
    List<OrderItemEntity> items, [
    List<OrderTenderEntity> tenders = const [],
  ]) async {
    pushes++;
    return const CloudSyncResult(success: false);
  }
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  final timer = Stopwatch()..start();
  while (!ready() && timer.elapsed < const Duration(seconds: 8)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(
    ready(),
    true,
    reason: 'Actual widget/temporary SQLite operation completes',
  );
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previous;
  late ProductEntity product;
  late int customer, otherCustomer;
  late ProviderContainer container;
  late _NoPrint printer;
  late _NoRemote remote;
  var completedRecoveryProbes = 0;
  setUp(() async {
    completedRecoveryProbes = 0;
    previous = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('fictional-payment-context-');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    final db = AppDatabase.instance.db;
    await db.update('shop_profile', {
      'track_stock': 1,
      'base_currency': 'USD',
    }, where: 'id=1');
    final id = await db.insert('products', {
      'name': 'Fictional coffee',
      'sku': 'CONTEXT-ONLY',
      'barcode': 'CONTEXT-ONLY',
      'sell_price': 1,
      'cost_price': 0,
      'stock_qty': 10,
    });
    product = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [id])).single,
    );
    customer = await db.insert('customers', {'name': 'Fictional customer'});
    otherCustomer = await db.insert('customers', {
      'name': 'Other fictional customer',
    });
    await const WhishSettings(
      enabled: true,
      phone: 'FICTIONAL-RECIPIENT',
    ).save(PreferencesService());
    ProductService.invalidateGlobalCache();
    PackageInfo.setMockInitialValues(
      appName: 'Fictional product',
      packageName: 'fictional.product',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    printer = _NoPrint();
    remote = _NoRemote();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    ProductService.invalidateGlobalCache();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  Future<void> configure(String context) async {
    final prefs = PreferencesService();
    await prefs.setString(
      'cloud_active_currency_codes',
      context == 'inactive base'
          ? '["EUR"]'
          : context == 'inactive display'
          ? '["USD"]'
          : '["USD","EUR"]',
    );
    if (context != 'missing') {
      await AppDatabase.instance.db.insert('currencies', {
        'code': 'EUR',
        'name': 'Fictional euro',
        'symbol': 'E',
        'rate_to_base': context == 'zero' ? 0 : 3,
        'decimal_places': 2,
      });
    }
  }

  Future<List<Map<String, Object?>>> orders() =>
      AppDatabase.instance.db.query('orders', orderBy: 'id');
  Future<void> noPaymentEffects(
    WidgetTester tester, {
    bool allowReview = false,
  }) async {
    final facts =
        (await tester.runAsync(() async {
          final db = AppDatabase.instance.db;
          final journals = <String, List<Map<String, Object?>>>{};
          final tables = await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table'",
          );
          for (final table in tables) {
            final name = table['name'] as String;
            if (name == 'sale_recovery' ||
                name == 'ingredient_payment_journal_v1') {
              journals[name] = await db.query(name);
            }
          }
          return (
            orders: await orders(),
            tenders: await db.query('order_tenders'),
            journals: journals,
            stock:
                (await db.query(
                  'products',
                  where: 'id=?',
                  whereArgs: [product.id],
                )).single['stock_qty'],
          );
        }))!;
    expect(facts.orders, isEmpty);
    expect(facts.tenders, isEmpty);
    for (final entry in facts.journals.entries) {
      if (entry.key == 'sale_recovery') {
        // Autosaving an editable cart is not an observed payment. Invalid
        // contexts may keep that draft but must never mark it uncertain.
        expect(
          entry.value.every(
            (row) =>
                row['status'] == 'draft' ||
                (allowReview && row['status'] == 'payment_review'),
          ),
          true,
        );
        expect(
          entry.value.every(
            (row) =>
                row['order_id'] == null && row['checkout_fingerprint'] == null,
          ),
          true,
        );
      } else {
        expect(entry.value, isEmpty);
      }
    }
    expect(facts.stock, 10);
    expect(printer.calls, 0);
    expect(remote.pushes, 0);
  }

  bool screenIdle(WidgetTester tester) {
    if (find.byType(PosScreen).evaluate().isEmpty) return false;
    final t = AppLocalizations.of(tester.element(find.byType(PosScreen)));
    // Restaurants uses its actual table/checkout and receipt overlays rather
    // than the retail PopScope, including initial recovery discovery.
    return find.text(t.tr('tableSaving')).evaluate().isEmpty &&
        find.text(t.tr('printingReceipt')).evaluate().isEmpty;
  }

  Future<AppLocalizations> mount(
    WidgetTester tester, {
    String locale = 'en',
    String? selectedCurrency = 'EUR',
    Completer<List<CurrencyEntity>>? currencies,
    bool waitForCurrencies = true,
  }) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(
          (ref) => const UserSession(
            id: 1,
            username: 'fictional',
            displayName: 'Fictional owner',
            role: 'owner',
          ),
        ),
        localeProvider.overrideWith((ref) => Locale(locale)),
        posDisplayCurrencyProvider.overrideWith(
          (ref) async => selectedCurrency,
        ),
        if (currencies != null)
          currencyListProvider.overrideWith((ref) => currencies.future),
        // Observe the same production recovery query to stage delayed metadata
        // events after recovery, without bypassing its result or any authority.
        ingredientCashierPendingProbeProvider.overrideWith(
          (ref) => () async {
            final pending =
                await IngredientCheckoutMode(
                  AppDatabase.instance.db,
                ).hasUnresolved();
            completedRecoveryProbes++;
            return pending;
          },
        ),
        printServiceProvider.overrideWithValue(printer),
        cloudSyncServiceProvider.overrideWithValue(remote),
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
    container.read(cartProvider.notifier).replaceAll([
      CartItem(product: product, qty: 1, unitPrice: 1),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      if (currencies != null && !currencies.isCompleted) {
        currencies.complete(const []);
      }
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await AppDatabase.instance.db.rawQuery('SELECT 1');
      });
      container.dispose();
      tester.view.reset();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: PosTheme.light(seedColor: Colors.indigo),
          locale: Locale(locale),
          supportedLocales: supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: WorkspaceScope(navigate: (_) {}, child: const PosScreen()),
          ),
        ),
      ),
    );
    await _until(
      tester,
      () =>
          container.read(productListProvider).hasValue &&
          container.read(customerListProvider).hasValue &&
          container.read(whishSettingsProvider).hasValue &&
          (!waitForCurrencies ||
              container.read(currencyListProvider).hasValue) &&
          find.byType(PosScreen).evaluate().isNotEmpty &&
          screenIdle(tester),
    );
    return AppLocalizations.of(tester.element(find.byType(PosScreen)));
  }

  Future<void> chooseMethod(
    WidgetTester tester,
    AppLocalizations t,
    String method,
  ) async {
    final picker = find.widgetWithText(
      DropdownButtonFormField<String>,
      t.tr('paymentMethod'),
    );
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.tr(method)).last);
    await tester.pumpAndSettle();
  }

  Future<void> checkout(WidgetTester tester, AppLocalizations t) async {
    final button = find.text(t.tr('checkout'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
  }

  // Database predicates run outside FakeAsync so real SQLite completion remains
  // observable; neither a timeout nor a display-only success can pass a case.
  Future<List<Map<String, Object?>>> savedRows(WidgetTester tester) async {
    final timer = Stopwatch()..start();
    List<Map<String, Object?>> rows = const [];
    while (rows.isEmpty && timer.elapsed < const Duration(seconds: 8)) {
      rows = (await tester.runAsync(orders))!;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(rows, hasLength(1));
    await _until(tester, () => printer.calls == 1 && screenIdle(tester));
    await tester.pump();
    return rows;
  }

  for (final locale in ['en', 'ar']) {
    for (final invalid in ['zero', 'missing']) {
      testWidgets(
        '$locale manual Whish refuses selected $invalid FX before any payment or order',
        (tester) async {
          await tester.runAsync(() => configure(invalid));
          final t = await mount(tester, locale: locale);
          await chooseMethod(tester, t, 'whish');
          await checkout(tester, t);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await _until(tester, () => screenIdle(tester));
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.text(t.tr('whishTillTitle')), findsNothing);
          expect(tester.takeException(), isNull);
          await noPaymentEffects(tester);
        },
      );
    }
    testWidgets(
      '$locale valid manual Whish saves canonical base only after received confirmation',
      (tester) async {
        await tester.runAsync(() => configure('valid'));
        final t = await mount(tester, locale: locale);
        await chooseMethod(tester, t, 'whish');
        await checkout(tester, t);
        await _until(
          tester,
          () => find.text(t.tr('whishTillTitle')).evaluate().isNotEmpty,
        );
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('3.00'),
          ),
          findsWidgets,
        );
        await noPaymentEffects(tester, allowReview: true);
        await tester.tap(find.text(t.tr('whishTillReceived')));
        final sale = (await savedRows(tester)).single;
        expect(sale['paid_amount'], 1);
        expect(sale['due_amount'], 0);
        expect(sale['payment_method'], 'whish');
        expect(
          (await tester.runAsync(
            () => AppDatabase.instance.db.query('order_tenders'),
          ))!,
          isEmpty,
        );
      },
    );
    for (final context in [
      'inactive base',
      'inactive display',
      'missing',
      'zero',
    ]) {
      testWidgets(
        '$locale ordinary due ignores $context display FX and never opens card',
        (tester) async {
          await tester.runAsync(() => configure(context));
          final t = await mount(tester, locale: locale);
          final customerPicker = find.byType(DropdownMenu<int?>);
          await tester.ensureVisible(customerPicker);
          await tester.tap(customerPicker);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Fictional customer').last);
          await tester.pumpAndSettle();
          await chooseMethod(tester, t, 'due');
          await checkout(tester, t);
          final sale = (await savedRows(tester)).single;
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.text(t.tr('completeOrder')), findsNothing);
          expect(sale['payment_method'], 'due');
          expect(sale['status'], 'due');
          expect(sale['customer_id'], customer);
          expect(sale['paid_amount'], 0);
          expect(sale['due_amount'], 1);
          expect(
            (await tester.runAsync(
              () => AppDatabase.instance.db.query('order_tenders'),
            ))!,
            isEmpty,
          );
        },
      );
    }
  }
  for (final selected in <String?>['EUR', null]) {
    testWidgets(
      'inactive base with selected $selected still offers only active foreign cash',
      (tester) async {
        await tester.runAsync(() => configure('inactive base'));
        final t = await mount(tester, selectedCurrency: selected);
        await checkout(tester, t);
        await _until(
          tester,
          () => find.byType(AlertDialog).evaluate().isNotEmpty,
        );
        final fields =
            tester
                .widgetList<DropdownButton<String>>(
                  find.descendant(
                    of: find.byType(AlertDialog),
                    matching: find.byType(DropdownButton<String>),
                  ),
                )
                .toList();
        expect(fields, isNotEmpty);
        for (final field in fields) {
          expect(field.items!.map((item) => item.value), ['EUR']);
        }
        await tester.tap(find.text(t.tr('confirm')).last);
        final sale = (await savedRows(tester)).single;
        expect(sale['paid_amount'], 1);
        expect(sale['due_amount'], 0);
        final tender =
            (await tester.runAsync(
              () => AppDatabase.instance.db.query('order_tenders'),
            ))!.single;
        expect(tender['currency_code'], 'EUR');
        expect(tender['amount'], 3);
        expect(tender['amount_in_base'], 1);
      },
    );
  }
  testWidgets(
    'checkout awaits one full currency snapshot before quoting foreign Whish',
    (tester) async {
      await tester.runAsync(() => configure('valid'));
      final rows =
          (await tester.runAsync(
            () async =>
                (await AppDatabase.instance.db.query(
                  'currencies',
                )).map(CurrencyEntity.fromMap).toList(),
          ))!;
      final pending = Completer<List<CurrencyEntity>>();
      final t = await mount(
        tester,
        currencies: pending,
        waitForCurrencies: false,
      );
      await chooseMethod(tester, t, 'whish');
      final button = tester.widget<ButtonStyleButton>(
        find
            .ancestor(
              of: find.text(t.tr('checkout')),
              matching: find.byWidgetPredicate(
                (widget) => widget is ButtonStyleButton,
              ),
            )
            .first,
      );
      final enabled = button.onPressed != null;
      if (enabled) await checkout(tester, t);
      expect(find.byType(AlertDialog), findsNothing);
      await noPaymentEffects(tester);
      pending.complete(rows);
      await _until(tester, () => container.read(currencyListProvider).hasValue);
      if (!enabled) await checkout(tester, t);
      await _until(
        tester,
        () => find.text(t.tr('whishTillTitle')).evaluate().isNotEmpty,
      );
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('3.00'),
        ),
        findsWidgets,
      );
      await noPaymentEffects(tester, allowReview: true);
      await tester.tap(find.text(t.tr('cancel')).last);
      await _until(tester, () => screenIdle(tester));
    },
  );
  for (final change in [
    'customer clear',
    'customer change',
    'payment method change',
    'replacement actor',
  ]) {
    testWidgets('delayed unpaid checkout aborts after $change', (tester) async {
      await tester.runAsync(() => configure('valid'));
      final rows =
          (await tester.runAsync(
            () async =>
                (await AppDatabase.instance.db.query(
                  'currencies',
                )).map(CurrencyEntity.fromMap).toList(),
          ))!;
      final pending = Completer<List<CurrencyEntity>>();
      final t = await mount(
        tester,
        currencies: pending,
        waitForCurrencies: false,
      );
      final customerPicker = find.byType(DropdownMenu<int?>);
      await tester.ensureVisible(customerPicker);
      await tester.tap(customerPicker);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fictional customer').last);
      await tester.pumpAndSettle();
      await chooseMethod(tester, t, 'due');
      // Public handlers captured before the asynchronous lock model a queued
      // local UI event; no production hook or private state access is used.
      final customerChanged =
          tester
              .widget<DropdownMenu<int?>>(find.byType(DropdownMenu<int?>))
              .onSelected!;
      final methodChanged =
          tester
              .widget<DropdownButtonFormField<String>>(
                find.widgetWithText(
                  DropdownButtonFormField<String>,
                  t.tr('paymentMethod'),
                ),
              )
              .onChanged!;
      final previousProbes = completedRecoveryProbes;
      await checkout(tester, t);
      await _until(tester, () => completedRecoveryProbes > previousProbes);
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      await noPaymentEffects(tester);
      if (change == 'customer clear') {
        customerChanged(null);
      } else if (change == 'customer change') {
        customerChanged(otherCustomer);
      } else if (change == 'payment method change') {
        methodChanged('card');
      } else {
        container.read(currentUserProvider.notifier).state = const UserSession(
          id: 1,
          username: 'fictional',
          displayName: 'Replacement owner session',
          role: 'owner',
        );
      }
      await tester.pump();
      pending.complete(rows);
      await _until(
        tester,
        () =>
            container.read(currencyListProvider).hasValue && screenIdle(tester),
      );
      expect(find.byType(AlertDialog), findsNothing);
      await noPaymentEffects(tester);
    });
  }
}
