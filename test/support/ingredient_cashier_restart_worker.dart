import 'package:cave_restaurants/features/restaurant/ingredient_checkout_settings_screen.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/product_stock_config.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
// Fake-data UI driver only. No product main, real payment or printer.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_adapter.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_cashier_bridge.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/features/restaurant/table_session.dart';

void main() {
  testWidgets('isolated actual cashier process restart', (tester) async {
    final evidence = await runIngredientCashierRestartQa(tester);
    File(
      '${Platform.environment['CAVE_QA_CRASH_ROOT']}/verified.json',
    ).writeAsStringSync(jsonEncode(evidence), flush: true);
    stdout.writeln(
      'QA_RESTART_VERIFIED:${Platform.environment['CAVE_QA_CRASH_CASE']}',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _PauseBeforeCommit extends LocalIngredientCheckoutAdapter {
  _PauseBeforeCommit({required super.currentUser}) : super.forQualification();
  bool reached = false;
  @override
  Future<OrderEntity> resume({required String expectedRequestKey}) {
    reached = true;
    return Completer<OrderEntity>().future;
  }
}

Future<Map<String, Object?>> runIngredientCashierRestartQa(
  WidgetTester tester,
) async {
  final root = Platform.environment['CAVE_QA_CRASH_ROOT']!;
  final token = Platform.environment['CAVE_QA_CRASH_TOKEN']!;
  final boundary = Platform.environment['CAVE_QA_CRASH_CASE']!;
  final mode = Platform.environment['CAVE_QA_CRASH_MODE']!;
  final offValue = Platform.environment['CAVE_QA_RECOVERY_OFF'] ?? '0';
  if (!['0', '1'].contains(offValue)) throw StateError('Invalid recovery mode');
  final recoveryOff = offValue == '1';
  final normalMode = boundary.startsWith('mode_');
  if (normalMode &&
      (!const bool.fromEnvironment('CAVE_NATIVE_INGREDIENT_RESTART_QA') ||
          !const bool.fromEnvironment('CAVE_QA_INGREDIENT_ACTIVATION'))) {
    throw StateError('Explicit isolated activation QA required');
  }
  final foreign = boundary.startsWith('foreign_');
  final whish = boundary == 'foreign_ui_whish_unpaid';
  final table =
      boundary.startsWith('table_') ||
      boundary == 'foreign_table_card_recorded';
  final full = boundary == 'table_full_receipt';
  final unpaid = boundary.endsWith('_unpaid');
  final recorded = boundary.endsWith('_recorded');
  final receipt = boundary.endsWith('_receipt');
  final noCash = unpaid && !foreign;
  final ownsInput = !tester.testTextInput.isRegistered;
  if (ownsInput) {
    tester.testTextInput.register();
    addTearDown(tester.testTextInput.unregister);
  }
  const tableName = 'QA A';
  final temp = Directory.systemTemp.resolveSymbolicLinksSync();
  if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(token) ||
      Directory(root).resolveSymbolicLinksSync() != root ||
      !root.startsWith('$temp/restaurants-checkout-crash-') ||
      root.substring(temp.length + 1).contains('/') ||
      FileSystemEntity.isLinkSync('$root/qa-only') ||
      File('$root/qa-only').readAsStringSync() != token ||
      !['seed', 'verify'].contains(mode) ||
      ![
        'mode_unpaid',
        'mode_receipt',
        'foreign_table_card_recorded',
        'foreign_ui_whish_unpaid',
        'ui_unpaid',
        'ui_recorded',
        'ui_receipt',
        'table_unpaid',
        'table_recorded',
        'table_receipt',
        'table_full_receipt',
      ].contains(boundary)) {
    throw StateError('Explicit owned UI QA fixture required');
  }
  PathProviderPlatform.instance = _Paths(root);
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late UserSession actor;
  late ProductEntity product;
  late String ingredient;
  await tester.runAsync(() async {
    if (mode == 'verify' && !File('$root/cave_restaurants.db').existsSync()) {
      throw StateError('Original fake database missing');
    }
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    final db = AppDatabase.instance.db;
    final user = (await db.query('users', limit: 1)).single;
    actor = UserSession(
      id: user['id'] as int,
      username: 'qa',
      displayName: 'Fake QA operator',
      role: 'owner',
    );
    final ingredients = RestaurantIngredientService(db);
    if (mode == 'seed') {
      expect(await db.query('products'), isEmpty);
      final id = await db.insert('products', {
        'name': 'QA bread',
        'sku': 'qa-only',
        'barcode': '',
        'sell_price': 4,
        'stock_qty': 20,
      });
      await db.update('shop_profile', {'track_stock': 0}, where: 'id=1');
      ingredient = await ingredients.createIngredient(
        'QA flour',
        IngredientMeasure.mass,
      );
      await ingredients.recordMovement(
        ingredientId: ingredient,
        delta: IngredientQuantity.parse('1000', IngredientUnit.gram),
        reason: IngredientMovementReason.opening,
        sourceReference: 'QA fake opening',
        idempotencyKey: 'opening',
      );
      final recipe = await ingredients.createRecipeVersion(id, [
        IngredientRecipeLine(
          ingredientId: ingredient,
          quantity: IngredientQuantity.parse('50', IngredientUnit.gram),
        ),
      ]);
      await ProductStockConfig(db).save(
        actorId: actor.id,
        productId: id,
        selection: OrderStockSelection(
          OrderStockSource.recipe,
          recipeVersionId: recipe,
        ),
      );
    }
    product = ProductEntity.fromMap((await db.query('products')).single);
    ingredient =
        (await db.query('restaurant_ingredients_v1')).single['id'] as String;
  });
  if (table && mode == 'seed') {
    await tester.runAsync(() async {
      await TableTabService().save('QA control B', [
        CartItem(product: product, qty: 3, unitPrice: 4),
      ]);
      await TableTabService().save(tableName, [
        CartItem(product: product, qty: 2, unitPrice: 4),
      ]);
      await AppDatabase.instance.db.update(
        'table_tabs',
        {
          'sent': jsonEncode(foreign ? <String, int>{} : {'${product.id}': 2}),
        },
        where: 'table_name=?',
        whereArgs: [tableName],
      );
    });
  }
  final pause = _PauseBeforeCommit(currentUser: () => actor);
  var container = ProviderContainer(
    overrides: [
      if (foreign)
        currencyListProvider.overrideWith(
          (ref) async => [
            CurrencyEntity(
              code: 'USD',
              name: 'Dollar',
              symbol: r'$',
              rateToBase: 1,
              isBase: true,
            ),
            CurrencyEntity(
              code: 'EUR',
              name: 'Euro',
              symbol: 'E',
              rateToBase: mode == 'seed' ? 3 : 9,
            ),
          ],
        ),
      if (foreign)
        activeCurrencyListProvider.overrideWith(
          (ref) async => [
            CurrencyEntity(
              code: 'USD',
              name: 'Dollar',
              symbol: r'$',
              rateToBase: 1,
              isBase: true,
            ),
            CurrencyEntity(
              code: 'EUR',
              name: 'Euro',
              symbol: 'E',
              rateToBase: mode == 'seed' ? 3 : 9,
            ),
          ],
        ),
      if (foreign)
        posDisplayCurrencyProvider.overrideWith((ref) async => 'EUR'),
      if (whish)
        whishSettingsProvider.overrideWith(
          (ref) async => WhishSettings(
            enabled: true,
            phone:
                mode == 'seed'
                    ? 'QA-ORIGINAL-RECIPIENT'
                    : 'QA-CHANGED-RECIPIENT',
          ),
        ),
      if (!normalMode)
        ingredientCashierEnabledProvider.overrideWithValue(
          !(mode == 'verify' && recoveryOff),
        ),
      shiftFeatureEnabledProvider.overrideWith((ref) async => false),
      if (mode == 'seed' && recorded)
        ingredientCashierAdapterProvider.overrideWithValue(pause),
    ],
  );
  container.read(currentUserProvider.notifier).state = actor;
  if (mode == 'seed' && !table) {
    container.read(cartProvider.notifier).replaceAll([
      CartItem(product: product, qty: 1, unitPrice: 4),
    ]);
  }
  Future<void> drain() async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> until(Finder finder) async {
    for (var i = 0; i < 160 && finder.evaluate().isEmpty; i++) {
      await drain();
    }
    expect(finder, findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  await tester.binding.setSurfaceSize(const Size(1600, 1000));
  Future<void> mountMode() async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: const Scaffold(body: IngredientCheckoutSettingsScreen()),
        ),
      ),
    );
    await until(
      find.text(mode == 'seed' ? 'Saved request: OFF' : 'Saved request: ON'),
    );
  }

  if (normalMode) {
    expect(container.read(ingredientCashierCapabilityProvider), true);
    stdout.writeln('QA_MODE mounting settings');
    await mountMode();
    stdout.writeln('QA_MODE settings ready');
    final change = find.byKey(const Key('change-checkout-preference'));
    if (mode == 'seed') {
      expect(container.read(ingredientCashierEnabledProvider), false);
      await tester.tap(change);
      await until(find.byKey(const Key('confirm-checkout-preference')));
      expect(
        find.textContaining('Pending recovery requires the original operator.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('confirm-checkout-preference')));
      await until(find.text('Saved request: ON'));
      stdout.writeln('QA_MODE enabled saved');
    } else {
      expect(tester.widget<FilledButton>(change).onPressed, isNull);
    }
    for (
      var i = 0;
      i < 160 &&
          container.read(ingredientCashierRequestedProvider).valueOrNull !=
              true;
      i++
    ) {
      await drain();
    }
    expect(
      container.read(ingredientCashierRequestedProvider).valueOrNull,
      true,
    );
    await drain();
    expect(container.read(ingredientCashierEnabledProvider), true);
    await tester.pumpWidget(const SizedBox());
    await drain();
  }

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(
          body: WorkspaceScope(
            navigate: (_) {},
            child: PosScreen(table: table ? tableName : null),
          ),
        ),
      ),
    ),
  );
  final db = AppDatabase.instance.db;
  Future<void> assertTable(int qty) async {
    if (!table) return;
    final control =
        (await db.query(
          'table_tabs',
          where: 'table_name=?',
          whereArgs: ['QA control B'],
        )).single;
    expect((jsonDecode(control['items'] as String) as List).single['qty'], 3);
    final rows = await db.query(
      'table_tabs',
      where: 'table_name=?',
      whereArgs: [tableName],
    );
    if (qty == 0) {
      expect(rows, isEmpty);
    } else {
      expect(rows, hasLength(1));
      expect(
        (jsonDecode(rows.single['items'] as String) as List).single['qty'],
        qty,
      );
      expect(
        jsonDecode(rows.single['sent'] as String),
        foreign ? <String, int>{} : {'${product.id}': qty},
      );
    }
  }

  if (mode == 'seed') {
    if (table) {
      await until(find.text('Split bill'));
      if (foreign) {
        final send = find.byKey(const Key('local-kitchen-send'));
        await until(send);
        await tester.ensureVisible(send);
        await tester.tap(send);
        var queued = false;
        for (var i = 0; i < 160 && !queued; i++) {
          await drain();
          queued =
              (await tester.runAsync(
                () async =>
                    (await db.query('local_kitchen_tickets_v1')).length == 1,
              ))!;
        }
        expect(queued, true);
        await tester.tap(send);
        for (var i = 0; i < 12; i++) {
          await drain();
        }
        await tester.runAsync(() async {
          expect(await db.query('local_kitchen_tickets_v1'), hasLength(1));
          expect(
            (await db.query(
              'local_kitchen_lines_v1',
            )).single['quantity_micros'],
            2000000,
          );
        });
      }
      if (!full) {
        await tester.tap(find.text('Split bill'));
        await until(find.text('Pay this part'));
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithIcon(IconButton, Icons.add),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Pay this part'));
        await drain();
        expect(container.read(cartProvider).single.qty, 1);
        expect(container.read(tableSplitRestProvider)!.single.qty, 1);
      }
    }
    if (foreign) {
      final method = find.byType(DropdownButtonFormField<String>);
      await until(method);
      if (whish) {
        for (var i = 0; i < 160; i++) {
          final dropdown = tester.widget<DropdownButtonFormField<String>>(
            method,
          );
          final inner = find.descendant(
            of: method,
            matching: find.byType(DropdownButton<String>),
          );
          if (dropdown.onChanged != null &&
              inner.evaluate().isNotEmpty &&
              tester
                  .widget<DropdownButton<String>>(inner)
                  .items!
                  .any((x) => x.value == 'whish')) {
            break;
          }
          await drain();
        }
      }
      await tester.ensureVisible(method);
      await tester.tap(method);
      for (var i = 0; i < 12; i++) {
        await drain();
      }
      await tester.tap(find.text(whish ? 'Whish' : 'Card').last);
      for (var i = 0; i < 12; i++) {
        await drain();
      }
    }
    final pay = find.widgetWithIcon(FilledButton, Icons.payment);
    await until(pay);
    await tester.ensureVisible(pay);
    await until(pay.hitTestable());
    await tester.tap(pay.hitTestable());
    await until(find.textContaining('QA flour'));
    await tester.tap(find.textContaining('QA flour'));
    await tester.pump();
    await tester.tap(find.text('Use selected versions'));
    if (foreign) {
      await until(
        find.text(whish ? 'Pay with Whish' : 'Record confirmed card payment'),
      );
      if (whish) {
        await tester.tap(find.text('Cancel').hitTestable());
      } else {
        final amount = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(amount, '6');
        await drain();
        expect(tester.widget<TextField>(amount).controller!.text, '6');
        await tester.tap(
          find
              .descendant(
                of: find.byType(AlertDialog),
                matching: find.text('Confirm'),
              )
              .hitTestable(),
        );
      }
    } else {
      await until(find.text('Confirm'));
      await tester.tap(
        find.descendant(
          of: find.ancestor(
            of: find.text('Confirm'),
            matching: find.byType(AlertDialog),
          ),
          matching: find.text(unpaid ? 'Cancel' : 'Confirm'),
        ),
      );
    }
    if (recorded) {
      for (var i = 0; i < 160 && !pause.reached; i++) {
        await drain();
      }
      expect(pause.reached, true);
    } else {
      await until(
        find.text(
          unpaid
              ? (whish
                  ? 'Whish outcome is unknown. Check the original transfer; do not ask for payment again.'
                  : 'Cash outcome is unknown. Do not collect again.')
              : 'Review recorded receipt',
        ),
      );
    }
    expect(pay, findsNothing);
    await tester.runAsync(() async {
      final journal = (await db.query(IngredientPaymentJournal.table)).single;
      expect(journal['terminal_kind'], isNull);
      expect(journal['final_payload'] == null, unpaid);
      expect((await db.query('orders')).length, receipt ? 1 : 0);
      await assertTable(receipt ? (full ? 0 : 1) : 2);
      File('$root/ready.tmp').writeAsStringSync(
        jsonEncode({
          'pid': pid,
          'token': token,
          'boundary': boundary,
          'executable':
              File(Platform.resolvedExecutable).resolveSymbolicLinksSync(),
          'sourceSha': Platform.environment['CAVE_QA_SOURCE_SHA'],
          'requestKey': journal['request_key'],
          'basis': journal['basis'],
          'finalPayload': journal['final_payload'],
          'uiSeedVerified': true,
          'kitchenTickets':
              foreign && table
                  ? await db.query('local_kitchen_tickets_v1')
                  : null,
          'kitchenLines':
              foreign && table
                  ? await db.query('local_kitchen_lines_v1')
                  : null,
          'recoveryOffRequested': recoveryOff,
        }),
        flush: true,
      );
      await assertTable(receipt ? (full ? 0 : 1) : 2);
      File('$root/ready.tmp').renameSync('$root/ready.json');
      await Completer<void>().future;
    });
    throw StateError('Seed must be killed');
  }
  if (!table) expect(container.read(cartProvider), isEmpty);
  final label =
      unpaid
          ? (whish
              ? 'Whish outcome is unknown. Check the original transfer; do not ask for payment again.'
              : 'Cash outcome is unknown. Do not collect again.')
          : recorded
          ? 'Retry recorded checkout'
          : 'Review recorded receipt';
  await until(find.text(label));
  expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
  expect(find.text('Confirm'), findsNothing);
  final ready =
      jsonDecode(File('$root/ready.json').readAsStringSync())
          as Map<String, dynamic>;
  expect(ready['token'], token);
  expect(ready['boundary'], boundary);
  expect(ready['recoveryOffRequested'], recoveryOff);
  expect(container.read(ingredientCashierEnabledProvider), !recoveryOff);
  await tester.runAsync(() async {
    final journal = (await db.query(IngredientPaymentJournal.table)).single;
    expect(journal['request_key'], ready['requestKey']);
    expect(journal['basis'], ready['basis']);
    expect(journal['final_payload'], ready['finalPayload']);
    expect(journal['terminal_kind'], isNull);
    expect((await db.query('orders')).length, receipt ? 1 : 0);
    await assertTable(receipt ? (full ? 0 : 1) : 2);
  });
  if (foreign) {
    final payload = IngredientCheckoutPayload.decode(
      jsonEncode({
        ...jsonDecode(ready['basis'] as String) as Map<String, dynamic>,
        'paidAmount': 0.0,
        'tenderRows': [],
      }),
    );
    expect(payload.offeredPayment!.displayCurrency, 'EUR');
    expect(
      payload.offeredPayment!.currencies
          .singleWhere((c) => c.code == 'EUR')
          .rateToBase,
      3,
    );
    final live = await tester.runAsync(
      () => container.read(activeCurrencyListProvider.future),
    );
    expect(live!.singleWhere((c) => c.code == 'EUR').rateToBase, 9);
    if (whish) {
      expect(payload.offeredPayment!.whishPhone, 'QA-ORIGINAL-RECIPIENT');
      expect(
        (await tester.runAsync(
          () => container.read(whishSettingsProvider.future),
        ))!.phone,
        'QA-CHANGED-RECIPIENT',
      );
      await tester.tap(
        find
            .widgetWithText(
              TextButton,
              'Record Whish payment already confirmed',
            )
            .hitTestable(),
      );
      final amount = find.byKey(const Key('observed-amount-0'));
      await until(amount);
      expect(find.textContaining('QA-ORIGINAL-RECIPIENT'), findsWidgets);
      expect(find.textContaining('QA-CHANGED-RECIPIENT'), findsNothing);
      await tester.enterText(amount, '12');
      await drain();
      expect(tester.widget<TextField>(amount).controller!.text, '12');
      final submit = find.byKey(const Key('confirm-observed-payment'));
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await until(find.text('Retry recorded checkout'));
      await tester.tap(find.text('Retry recorded checkout'));
      await until(find.text('Review recorded receipt'));
    }
  }
  if (recorded) {
    await tester.tap(find.text('Retry recorded checkout'));
    await until(find.text('Review recorded receipt'));
  }
  // Reconciliation/refresh must not collect another tender or create another sale.
  await tester.tap(find.text('Check recovery state'));
  for (var i = 0; i < 12; i++) {
    await drain();
  }
  expect(find.text('Confirm'), findsNothing);
  if (noCash) {
    await tester.tap(find.text('Declare no cash collected'));
    await until(find.text('Confirm no cash collected'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Reason'),
      'Fake operator verified no cash handed over in canceled fixture',
    );
    await tester.tap(find.text('Confirm no cash collected'));
    await until(find.widgetWithIcon(FilledButton, Icons.payment));
  }
  if (!noCash) {
    await tester.tap(find.text('Review recorded receipt'));
    if (!table) {
      await until(find.text('Clear current cart'));
      await tester.tap(find.text('Clear current cart'));
    }
    await until(find.widgetWithIcon(FilledButton, Icons.payment));
  }
  if (table) {
    // Drain delayed autosave, detach, and reopen the same authoritative bill.
    for (var i = 0; i < 16; i++) {
      await drain();
    }
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 16; i++) {
      await drain();
    }
    container.dispose();
    for (var i = 0; i < 12; i++) {
      await drain();
    }
    container = ProviderContainer(
      overrides: [
        ingredientCashierEnabledProvider.overrideWithValue(!recoveryOff),
        shiftFeatureEnabledProvider.overrideWith((ref) async => false),
      ],
    );
    container.read(currentUserProvider.notifier).state = actor;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: Scaffold(
            body: WorkspaceScope(
              navigate: (_) {},
              child: const PosScreen(table: tableName),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 24; i++) {
      await drain();
    }
    final expectedQty =
        noCash
            ? 2
            : full
            ? 0
            : 1;
    expect(
      container
          .read(cartProvider)
          .fold<double>(0, (sum, item) => sum + item.qty),
      expectedQty,
    );
    await tester.runAsync(() => assertTable(expectedQty));
    expect(find.text('Retry recorded checkout'), findsNothing);
    expect(find.text('Review recorded receipt'), findsNothing);
  }
  late Map<String, Object?> evidence;
  await tester.runAsync(() async {
    final journal = (await db.query(IngredientPaymentJournal.table)).single;

    expect(journal['request_key'], ready['requestKey']);
    expect(journal['basis'], ready['basis']);
    if (!whish) expect(journal['final_payload'], ready['finalPayload']);
    if (whish) {
      final finalMap =
          jsonDecode(journal['final_payload'] as String)
              as Map<String, dynamic>;
      final originalMap =
          jsonDecode(ready['basis'] as String) as Map<String, dynamic>;
      expect(finalMap['offeredPayment'], originalMap['offeredPayment']);
    }
    expect(journal['terminal_kind'], noCash ? 'no_cash' : 'reviewed');
    expect((await db.query('orders')).length, noCash ? 0 : 1);
    expect((await db.query('order_tenders')).length, noCash ? 0 : 1);
    final ingredients = RestaurantIngredientService(db);
    expect(
      await ingredients.balanceMicroUnits(ingredient),
      noCash
          ? 1000000000
          : full
          ? 900000000
          : 950000000,
    );
    if (!noCash) {
      final consumption = await db.query('ingredient_sale_consumption_v1');
      expect(consumption, hasLength(1));
      expect(consumption.single['consumed_micro'], full ? 100000000 : 50000000);
    }
    await assertTable(
      noCash
          ? 2
          : full
          ? 0
          : 1,
    );
    expect((await db.query('products')).single['stock_qty'], 20);
    if (foreign && table) {
      expect(
        await db.query('local_kitchen_tickets_v1'),
        ready['kitchenTickets'],
      );
      expect(await db.query('local_kitchen_lines_v1'), ready['kitchenLines']);
      final ticket = (await db.query('local_kitchen_tickets_v1')).single;
      final fulfillment = await LocalKitchenFulfillmentStore(
        db,
      ).project(billId: ticket['bill_id'] as String, actorId: actor.id);
      expect(fulfillment.baseline.values, [1000000]);
      expect(fulfillment.ordered.values.single.quantityMicros, 2000000);
      expect(fulfillment.dispatched.values, [2000000]);
      expect(fulfillment.pendingOperation, isNull);
      expect(fulfillment.closed, false);
      expect(await db.query('local_print_routes_v1'), isEmpty);
      expect(await db.query('local_print_jobs_v1'), isEmpty);
      expect(await db.query('local_print_attempts_v1'), isEmpty);
    }
    if (foreign) {
      final order = (await db.query('orders')).single;
      expect(order['payment_method'], whish ? 'whish' : 'card');
      expect(order['paid_amount'], whish ? 4 : 2);
      final tender = (await db.query('order_tenders')).single;
      expect(tender['currency_code'], 'EUR');
      expect(tender['amount'], whish ? 12 : 6);
      expect(tender['amount_in_base'], whish ? 4 : 2);
    }
    evidence = {
      'foreignSnapshotVerified': foreign,
      'logicalKitchenUnchanged': foreign && table,
      'frozenRate': foreign ? 3 : null,
      'liveRate': foreign ? 9 : null,
      'paymentMethod': foreign ? (whish ? 'whish' : 'card') : null,
      'observedAmount': foreign ? (whish ? 4 : 2) : null,
      'status': 'passed',
      'pid': pid,
      'token': token,
      'boundary': boundary,
      'executable':
          File(Platform.resolvedExecutable).resolveSymbolicLinksSync(),
      'sourceSha': Platform.environment['CAVE_QA_SOURCE_SHA'],
      'requestKey': ready['requestKey'],
      'orders': noCash ? 0 : 1,
      'ingredientBalanceMicro':
          noCash
              ? 1000000000
              : full
              ? 900000000
              : 950000000,
      'journalTerminal': noCash ? 'no_cash' : 'reviewed',
      'actualCashierUiVerified': true,
      'recoveryModeOff': recoveryOff,
      'newSaleEnabled': container.read(ingredientCashierEnabledProvider),
      'tableRemainingQuantity':
          table
              ? (noCash
                  ? 2
                  : full
                  ? 0
                  : 1)
              : null,
      'ordersBeforeRecovery': receipt ? 1 : 0,
      'journalBeforeResolution': null,
      'operatorResolution':
          noCash
              ? 'no_cash_with_reason'
              : table
              ? 'receipt_review_and_authoritative_reload'
              : 'receipt_review_and_clear',
    };
  });
  if (normalMode) {
    await tester.pumpWidget(const SizedBox());
    await drain();
    await mountMode();
    final change = find.byKey(const Key('change-checkout-preference'));
    for (
      var i = 0;
      i < 160 && tester.widget<FilledButton>(change).onPressed == null;
      i++
    ) {
      await drain();
    }
    expect(tester.widget<FilledButton>(change).onPressed, isNotNull);
    await tester.tap(change);
    await until(find.byKey(const Key('confirm-checkout-preference')));
    await tester.tap(find.byKey(const Key('confirm-checkout-preference')));
    await until(find.text('Saved request: OFF'));
    for (
      var i = 0;
      i < 160 &&
          container.read(ingredientCashierRequestedProvider).valueOrNull !=
              false;
      i++
    ) {
      await drain();
    }
    expect(
      container.read(ingredientCashierRequestedProvider).valueOrNull,
      false,
    );
    await drain();
    expect(container.read(ingredientCashierEnabledProvider), false);
    evidence['normalModeWiringVerified'] = true;
    evidence['newSaleEnabled'] = false;
    evidence['modeDisabledAfterResolution'] = true;
  }
  expect(tester.takeException(), isNull);
  await tester.pumpWidget(const SizedBox());
  for (var i = 0; i < 12; i++) {
    await drain();
  }
  container.dispose();
  for (var i = 0; i < 12; i++) {
    await drain();
  }
  await tester.runAsync(() => AppDatabase.instance.close());
  return evidence;
}
