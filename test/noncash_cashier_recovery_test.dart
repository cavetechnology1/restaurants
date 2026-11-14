import 'package:cave_restaurants/core/services/whish_settings.dart';
import "package:cave_restaurants/features/restaurant/table_session.dart";

import "dart:async";
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_cashier_bridge.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';
import 'dart:convert';
import 'package:cave_restaurants/core/services/product_stock_config.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main({bool whishOnly = false, bool currencyOnly = false}) {
  late Directory root;
  late PathProviderPlatform originalPaths;
  late ProductEntity finished, recipeProduct;
  late int actor;
  late String flour, recipe;
  Database getDb() => AppDatabase.instance.db;
  Future<num> stock(int id) async =>
      (await getDb().query(
            'products',
            where: 'id=?',
            whereArgs: [id],
          )).single['stock_qty']
          as num;
  setUp(() async {
    root = await Directory.systemTemp.createTemp(
      'restaurants-stock-atomicity-',
    );
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    actor = (await getDb().query('users', limit: 1)).single['id'] as int;
    Future<ProductEntity> add(String name) async {
      final id = await getDb().insert('products', {
        'name': name,
        'sku': name,
        'barcode': name,
        'sell_price': 1,
        'stock_qty': 1,
      });
      return ProductEntity.fromMap(
        (await getDb().query(
          'products',
          where: 'id=?',
          whereArgs: [id],
        )).single,
      );
    }

    finished = await add('QA finished');
    recipeProduct = await add('QA recipe');
    final ingredients = RestaurantIngredientService(getDb());
    flour = await ingredients.createIngredient(
      'QA flour',
      IngredientMeasure.mass,
    );
    await ingredients.recordMovement(
      ingredientId: flour,
      delta: IngredientQuantity.parse('100', IngredientUnit.gram),
      reason: IngredientMovementReason.opening,
      sourceReference: 'fake opening',
      idempotencyKey: 'qa-opening',
    );
    recipe = await ingredients.createRecipeVersion(recipeProduct.id, [
      IngredientRecipeLine(
        ingredientId: flour,
        quantity: IngredientQuantity.parse('10', IngredientUnit.gram),
      ),
    ]);
  });
  tearDown(() async {
    await AppDatabase.instance.close().timeout(
      const Duration(seconds: 15),
      onTimeout: () => throw TimeoutException('QA database close'),
    );
    PathProviderPlatform.instance = originalPaths;
    expect(await root.exists(), true);
    await root.delete(recursive: true);
  });

  Future<IngredientCheckoutPayload> basis() async {
    await getDb().update('shop_profile', {'track_stock': 1}, where: 'id=1');
    final config = ProductStockConfig(getDb());
    await config.save(
      actorId: actor,
      productId: recipeProduct.id,
      selection: OrderStockSelection(
        OrderStockSource.recipe,
        recipeVersionId: recipe,
      ),
    );
    final sources = await config.resolve(
      actorId: actor,
      productIds: {recipeProduct.id, finished.id},
    );
    return IngredientCheckoutPayload(
      items: [
        CartItem(product: recipeProduct, qty: 1, unitPrice: 1),
        CartItem(product: finished, qty: 1, unitPrice: 1),
      ],
      userId: actor,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: 0,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1,
      decimalPlaces: 2,
      ingredientRecipeVersions: {},
      stockSources: sources,
    );
  }

  IngredientCheckoutCoordinator coordinator() =>
      IngredientCheckoutCoordinator.forQualification(
        currentUser:
            () => UserSession(
              id: actor,
              username: 'qa',
              displayName: 'QA',
              role: 'owner',
            ),
      );
  Future<IngredientCheckoutPayload> methodBasis(
    String method, {
    bool customer = true,
  }) async {
    final original = await basis();
    final id =
        customer
            ? await getDb().insert('customers', {
              'name': 'Fake credit customer',
            })
            : null;
    return IngredientCheckoutPayload.decode(
      jsonEncode({
        ...jsonDecode(original.encode()) as Map<String, dynamic>,
        'paymentMethod': method,
        'customerId': id,
      }),
    );
  }

  for (final variant in [
    'happy-foreign-cash',
    'happy-table-foreign-cash',
    'happy-foreign-card',
    'happy-foreign-whish',
    'happy-table-foreign-card',
    'happy-table-foreign-whish',
    'cancel-foreign-whish',
    'whish',
    'off-whish',
    'happy-whish',
    'loading-whish',
    'unavailable-whish',
    'cancel-whish',
    'table-whish',
    'happy-table-whish',
    'card',
    'due',
    'fresh-card',
    'happy-card',
    'happy-due',
    'happy-table-card',
    'happy-table-due',
    'table-card',
    'table-due',
    'off-card',
    'off-due',
    'off-table-card',
    'off-table-due',
    'off-switch-card',
    'off-error-card',
  ]) {
    if (currencyOnly && !variant.contains('foreign')) continue;
    if (whishOnly && !variant.endsWith('whish')) continue;
    final foreign = variant.contains('foreign');
    final method =
        variant.endsWith('cash')
            ? 'cash'
            : variant.endsWith('whish')
            ? 'whish'
            : variant.endsWith('card')
            ? 'card'
            : 'due';
    // Unique fake table identities prevent retained queue Futures crossing test zones.
    final table = variant.contains('table-');
    final modeOff = variant.startsWith('off-');
    final settingError = variant == 'off-error-card';
    final transientWhish =
        variant == 'loading-whish' || variant == 'unavailable-whish';
    final happy = variant.startsWith('happy-') || transientWhish;
    final cancelWhish =
        variant == 'cancel-whish' || variant == 'cancel-foreign-whish';
    final fresh = variant == 'fresh-card' || happy || cancelWhish;
    testWidgets(
      '$variant persisted unknown intent recovers through actual cashier without new collection',
      (tester) async {
        // Integration binding normally leaves the engine/IME connected. This
        // suite deliberately qualifies synthetic editing, not hardware input.
        final ownsSyntheticInput = !tester.testTextInput.isRegistered;
        if (ownsSyntheticInput) {
          tester.testTextInput.register();
          addTearDown(() {
            tester.testTextInput.unregister();
          });
        }
        if (transientWhish) {
          addTearDown(
            () => tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            ),
          );
        }
        Completer<WhishSettings>? whishReload;
        var ioPhase = 0;
        Future<T?> runIO<T>(Future<T> Function() action) => tester.runAsync(
          () => action().timeout(
            const Duration(seconds: 15),
            onTimeout:
                () =>
                    throw TimeoutException(
                      'QA database phase ${++ioPhase} ($variant)',
                    ),
          ),
        );
        late IngredientCheckoutPayload original;
        late String key;
        await runIO(() async {
          original = await methodBasis(method);
          if (table) {
            final full = original.items.map((i) => i.copyWith(qty: 2)).toList();
            await TableTabService().save('QA partial $variant', full);
            await getDb().update(
              'table_tabs',
              {
                'sent': jsonEncode({
                  for (final i in full) '${i.product.id}': 2,
                }),
              },
              where: 'table_name=?',
              whereArgs: ['QA partial $variant'],
            );
            final map = jsonDecode(original.encode()) as Map<String, dynamic>;
            final remaining = map['items'];
            final whole =
                (remaining as List)
                    .map((i) => {...i as Map<String, dynamic>, 'qty': 2.0})
                    .toList();
            original = IngredientCheckoutPayload.decode(
              jsonEncode({
                ...map,
                'tableNumber': 'QA partial $variant',
                'expectedTableItems': whole,
                'tableRemainingItems': remaining,
              }),
            );
          }
          if (!fresh) {
            key = (await coordinator().beginTender(original)).requestKey;
          }
          if (settingError) {
            await getDb().insert('app_settings', {
              'key': 'ingredient_checkout_requested_v1',
              'value': 'malformed',
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        });
        var liveForeignRate = 3.0;
        final container = ProviderContainer(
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
                    rateToBase: liveForeignRate,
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
                    rateToBase: liveForeignRate,
                  ),
                ],
              ),
            if (foreign)
              posDisplayCurrencyProvider.overrideWith((ref) async => 'EUR'),
            if (!settingError)
              ingredientCashierEnabledProvider.overrideWithValue(!modeOff),
            if (settingError)
              ingredientCashierCapabilityProvider.overrideWithValue(true),
            if (method == 'whish')
              whishSettingsProvider.overrideWith(
                (ref) =>
                    whishReload?.future ??
                    Future.value(
                      const WhishSettings(
                        enabled: true,
                        phone: 'FAKE-QA-NOT-A-PAYMENT-NUMBER',
                      ),
                    ),
              ),
            shiftFeatureEnabledProvider.overrideWith((ref) async => false),
          ],
        );
        expect(container.read(ingredientCashierEnabledProvider), !modeOff);
        container.read(currentUserProvider.notifier).state = UserSession(
          id: actor,
          username: 'qa',
          displayName: 'QA',
          role: 'owner',
        );
        if (fresh && !table) {
          container.read(cartProvider.notifier).replaceAll(original.items);
        }
        await tester.binding.setSurfaceSize(const Size(1600, 1000));
        var disposed = false;
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          if (!disposed) container.dispose();
          await tester.binding.setSurfaceSize(null);
        });
        Future<void> drain() async {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }

        Future<void> diagnostics(String phase) async {
          final texts =
              tester
                  .widgetList<Text>(find.byType(Text))
                  .map((w) => w.data ?? w.textSpan?.toPlainText() ?? '')
                  .toList();
          final dropdown = find.byType(DropdownButtonFormField<String>);
          final selected =
              dropdown.evaluate().isEmpty
                  ? null
                  : tester.state<FormFieldState<String>>(dropdown).value;
          final unexpected = tester.takeException();
          final state = await runIO(() async {
            final tables =
                (await getDb().rawQuery(
                  "SELECT name FROM sqlite_master WHERE type='table'",
                )).map((r) => r['name']).toSet();
            return {
              'journal':
                  tables.contains(IngredientPaymentJournal.table)
                      ? await getDb().query(IngredientPaymentJournal.table)
                      : [],
              'orders': await getDb().query('orders'),
            };
          });
          debugPrint(
            'QA_NONCASH_DIAGNOSTIC ${jsonEncode({'variant': variant, 'phase': phase, 'texts': texts, 'selected': selected, 'actor': container.read(currentUserProvider)?.id, 'enabled': container.read(ingredientCashierEnabledProvider), 'uncertain': container.read(ingredientCashierUncertainProvider), 'lease': container.read(tableCheckoutBusyProvider), 'state': state, 'unexpected': unexpected?.toString()})}',
          );
          expect(unexpected, isNull, reason: 'Unexpected exception at $phase');
        }

        Future<void> until(Finder finder) async {
          for (var i = 0; i < 160 && finder.evaluate().isEmpty; i++) {
            await drain();
          }
          if (finder.evaluate().length != 1) {
            await diagnostics(finder.toString());
          }
          expect(finder, findsOneWidget);
          expect(tester.takeException(), isNull);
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
                  child: PosScreen(table: table ? 'QA partial $variant' : null),
                ),
              ),
            ),
          ),
        );
        if (fresh) {
          await until(find.widgetWithIcon(FilledButton, Icons.payment));
          if (happy || cancelWhish) {
            await until(find.byType(DropdownMenu<int?>));
            await tester.tap(find.byType(DropdownMenu<int?>));
            await until(find.text('Fake credit customer').hitTestable());
            await tester.tap(find.text('Fake credit customer').hitTestable());
            for (var i = 0; i < 12; i++) {
              await drain();
            }
            if (table) {
              await tester.tap(find.text('Split bill'));
              await until(find.byType(AlertDialog));
              final add = find.descendant(
                of: find.byType(AlertDialog),
                matching: find.widgetWithIcon(IconButton, Icons.add),
              );
              expect(add, findsNWidgets(2));
              await tester.tap(add.at(0));
              await tester.pump();
              await tester.tap(add.at(1));
              await tester.pump();
              await tester.tap(find.text('Pay this part'));
              for (var i = 0; i < 12; i++) {
                await drain();
              }
              expect(container.read(cartProvider).map((i) => i.qty), [1, 1]);
              expect(
                container.read(tableSplitRestProvider)!.map((i) => i.qty),
                [1, 1],
              );
            }
          }
          await tester.ensureVisible(
            find.byType(DropdownButtonFormField<String>),
          );
          await drain();
          await tester.tap(find.byType(DropdownButtonFormField<String>));
          for (var i = 0; i < 20; i++) {
            await drain();
          }
          await tester.tap(
            find
                .text(
                  method == 'cash'
                      ? 'Cash'
                      : method == 'whish'
                      ? 'Whish'
                      : method == 'card'
                      ? 'Card'
                      : 'Due',
                )
                .last,
          );
          for (var i = 0; i < 20; i++) {
            await drain();
          }
          if (transientWhish) {
            // Exercise the locked recovery view dropping its autoDispose
            // settings subscription, not refresh-with-old-data semantics.
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            for (var i = 0; i < 4; i++) {
              await drain();
            }
            expect(find.byType(DropdownButtonFormField<String>), findsNothing);
            whishReload = Completer<WhishSettings>();
            container.invalidate(whishSettingsProvider);
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
            for (
              var i = 0;
              i < 160 &&
                  find
                      .byType(DropdownButtonFormField<String>)
                      .evaluate()
                      .isEmpty;
              i++
            ) {
              await drain();
            }
            expect(container.read(whishSettingsProvider).isLoading, true);
            expect(container.read(whishSettingsProvider).valueOrNull, isNull);
            expect(
              tester
                  .state<FormFieldState<String>>(
                    find.byType(DropdownButtonFormField<String>),
                  )
                  .value,
              'whish',
            );
            whishReload.complete(
              variant == 'unavailable-whish'
                  ? const WhishSettings()
                  : const WhishSettings(
                    enabled: true,
                    phone: 'FAKE-QA-NOT-A-PAYMENT-NUMBER',
                  ),
            );
            for (var i = 0; i < 12; i++) {
              await drain();
            }
          }
          expect(
            tester
                .state<FormFieldState<String>>(
                  find.byType(DropdownButtonFormField<String>),
                )
                .value,
            method,
          );
          await tester.ensureVisible(
            find.widgetWithIcon(FilledButton, Icons.payment),
          );
          await drain();
          await tester.tap(find.widgetWithIcon(FilledButton, Icons.payment));
          if (variant == 'unavailable-whish') {
            for (var i = 0; i < 20; i++) {
              await drain();
            }
            await runIO(() async {
              final tables =
                  (await getDb().rawQuery(
                    "SELECT name FROM sqlite_master WHERE type='table'",
                  )).map((r) => r['name']).toSet();
              if (tables.contains(IngredientPaymentJournal.table)) {
                expect(
                  await getDb().query(IngredientPaymentJournal.table),
                  isEmpty,
                );
              }
              expect(await getDb().query('orders'), isEmpty);
              expect(await stock(finished.id), 1);
            });
            expect(find.byType(AlertDialog), findsNothing);
            expect(container.read(cartProvider).map((i) => i.qty), [1, 1]);
            expect(
              tester
                  .state<FormFieldState<String>>(
                    find.byType(DropdownButtonFormField<String>),
                  )
                  .value,
              'whish',
            );
            await tester.pumpWidget(const SizedBox());
            for (var i = 0; i < 12; i++) {
              await drain();
            }
            container.dispose();
            disposed = true;
            for (var i = 0; i < 12; i++) {
              await drain();
            }
            return;
          }
          await until(find.textContaining('QA flour'));
          await tester.tap(find.textContaining('QA flour'));
          await tester.pump();
          await tester.tap(find.text('Use selected versions'));
          if (happy || cancelWhish) {
            await until(
              find.text(
                method == 'cash'
                    ? 'Complete Order'
                    : method == 'whish'
                    ? 'Pay with Whish'
                    : method == 'card'
                    ? 'Record confirmed card payment'
                    : 'Confirm unpaid credit sale',
              ),
            );
            await runIO(() async {
              final row =
                  (await getDb().query(IngredientPaymentJournal.table)).single;
              key = row['request_key'] as String;
              original = IngredientCheckoutPayload.decode(
                jsonEncode({
                  ...jsonDecode(row['basis'] as String) as Map<String, dynamic>,
                  'paidAmount': 0.0,
                  'tenderRows': [],
                }),
              );
              expect(row['final_payload'], isNull);
              expect(await getDb().query('orders'), isEmpty);
              expect(original.paymentMethod, method);
              expect(original.customerId, isNotNull);
              if (foreign) {
                expect(original.offeredPayment!.displayCurrency, 'EUR');
                expect(original.offeredPayment!.offeredTotal, 6);
              }
            });
            if (method == 'cash') {
              expect(
                tester
                    .widget<TextField>(
                      find
                          .descendant(
                            of: find.byType(AlertDialog),
                            matching: find.byType(TextField),
                          )
                          .first,
                    )
                    .controller!
                    .text,
                '6.00',
              );
              await tester.tap(
                find
                    .descendant(
                      of: find.byType(AlertDialog),
                      matching: find.text('Confirm'),
                    )
                    .hitTestable(),
              );
            } else if (method == 'whish') {
              await tester.tap(
                find
                    .text(cancelWhish ? 'Cancel' : 'Received - complete sale')
                    .hitTestable(),
              );
            } else if (method == 'card') {
              await tester.enterText(
                find.descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byType(TextField),
                ),
                foreign ? '3' : '1',
              );
              await tester.tap(
                find
                    .descendant(
                      of: find.byType(AlertDialog),
                      matching: find.text('Confirm'),
                    )
                    .hitTestable(),
              );
            } else {
              await tester.tap(find.text('Confirm due sale').hitTestable());
            }
          } else {
            await until(find.text('Record confirmed card payment'));
            final input = find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(TextField),
            );
            await tester.enterText(input, '1e100');
            await tester.tap(find.text('Confirm'));
            await drain();
            expect(find.text('Record confirmed card payment'), findsOneWidget);
            expect(tester.takeException(), isNull);
            await runIO(() async {
              final row =
                  (await getDb().query(IngredientPaymentJournal.table)).single;
              expect(row['final_payload'], isNull);
              expect(await getDb().query('orders'), isEmpty);
              key = row['request_key'] as String;
            });
            await tester.tap(find.text('Cancel'));
            for (var i = 0; i < 20; i++) {
              await drain();
            }
            // Original basis excludes tender fields; preserve the actual UI intent.
            await runIO(() async {
              final row =
                  (await getDb().query(IngredientPaymentJournal.table)).single;
              final map =
                  jsonDecode(row['basis'] as String) as Map<String, dynamic>;
              original = IngredientCheckoutPayload.decode(
                jsonEncode({...map, 'paidAmount': 0.0, 'tenderRows': []}),
              );
            });
          }
        }
        if (foreign && cancelWhish) {
          // A canceled collection cannot be revalued using later preferences.
          liveForeignRate = 9;
          container.invalidate(currencyListProvider);
          container.invalidate(activeCurrencyListProvider);
          final current = await runIO(
            () => container.read(activeCurrencyListProvider.future),
          );
          expect(current!.singleWhere((c) => c.code == 'EUR').rateToBase, 9);
          expect(
            original.offeredPayment!.currencies
                .singleWhere((c) => c.code == 'EUR')
                .rateToBase,
            3,
          );
        }
        if (!happy) {
          final action =
              method == 'whish'
                  ? 'Record Whish payment already confirmed'
                  : method == 'card'
                  ? 'Record card payment already confirmed'
                  : 'Confirm original unpaid credit sale';
          final recoveryButton =
              find.widgetWithText(TextButton, action).hitTestable();
          await until(recoveryButton);
          if (variant == 'off-switch-card') {
            final originalActor = container.read(currentUserProvider);
            container.read(currentUserProvider.notifier).state = UserSession(
              id: actor + 99,
              username: 'other',
              displayName: 'Other',
              role: 'owner',
            );
            for (
              var i = 0;
              i < 160 && recoveryButton.evaluate().isNotEmpty;
              i++
            ) {
              await drain();
            }
            expect(recoveryButton, findsNothing);
            expect(
              find.textContaining(
                'Checkout is blocked until the original request',
              ),
              findsOneWidget,
            );
            expect(
              find.widgetWithIcon(FilledButton, Icons.payment),
              findsNothing,
            );
            await runIO(() async {
              final pending =
                  (await getDb().query(IngredientPaymentJournal.table)).single;
              expect(pending['request_key'], key);
              expect(pending['final_payload'], isNull);
              expect(await getDb().query('orders'), isEmpty);
            });
            container.read(currentUserProvider.notifier).state = originalActor;
            await until(recoveryButton);
          }
          expect(
            find.widgetWithIcon(FilledButton, Icons.payment),
            findsNothing,
          );
          // Opening and canceling review cannot imply external settlement.
          await tester.tap(recoveryButton);
          await drain();
          await tester.tap(
            find.text(method != 'due' ? 'Keep blocked' : 'Cancel'),
          );
          // A native dialog's reverse animation can outlive one pump. Wait for
          // the route to disappear before selecting the underlying action again.
          for (
            var i = 0;
            i < 160 && find.byType(AlertDialog).evaluate().isNotEmpty;
            i++
          ) {
            await drain();
          }
          expect(find.byType(AlertDialog), findsNothing);
          await until(recoveryButton);
          expect(
            tester.widget<TextButton>(recoveryButton).onPressed,
            isNotNull,
          );
          await runIO(() async {
            expect(
              (await getDb().query(
                IngredientPaymentJournal.table,
              )).single['final_payload'],
              isNull,
            );
            expect(await getDb().query('orders'), isEmpty);
          });
          await tester.tap(recoveryButton);
          await drain();
          if (method != 'due' && original.offeredPayment != null) {
            final amount = find.byKey(const Key('observed-amount-0'));
            final submit = find.byKey(const Key('confirm-observed-payment'));
            await until(amount);
            if (method == 'whish') {
              await tester.enterText(amount, '1');
              await tester.ensureVisible(submit);
              await tester.tap(submit);
              await drain();
              expect(
                find.byKey(const Key('observed-payment-error')),
                findsOneWidget,
              );
              await runIO(() async {
                expect(
                  (await getDb().query(
                    IngredientPaymentJournal.table,
                  )).single['final_payload'],
                  isNull,
                );
                expect(await getDb().query('orders'), isEmpty);
              });
            }
            await tester.enterText(amount, foreign ? '6' : '2');
            await drain();
            expect(
              tester.widget<TextField>(amount).controller!.text,
              foreign ? '6' : '2',
            );
            await tester.ensureVisible(submit);
            await tester.tap(submit);
          } else if (method != 'due') {
            await tester.enterText(
              find.widgetWithText(
                TextField,
                method == 'whish'
                    ? 'Full Whish amount already confirmed'
                    : 'Card amount already confirmed',
              ),
              '2',
            );
            // Use the action's explicit identity, never a positional button.
            final confirm =
                find
                    .widgetWithText(
                      TextButton,
                      method == 'whish'
                          ? 'Record verified Whish amount'
                          : 'Record verified card amount',
                    )
                    .hitTestable();
            if (method == 'whish') {
              await tester.enterText(
                find.widgetWithText(
                  TextField,
                  'Full Whish amount already confirmed',
                ),
                '1',
              );
              await tester.tap(confirm);
              await drain();
              expect(find.byType(AlertDialog), findsOneWidget);
              await runIO(() async {
                expect(
                  (await getDb().query(
                    IngredientPaymentJournal.table,
                  )).single['final_payload'],
                  isNull,
                );
                expect(await getDb().query('orders'), isEmpty);
              });
              await tester.enterText(
                find.widgetWithText(
                  TextField,
                  'Full Whish amount already confirmed',
                ),
                '2',
              );
            }
            await drain();
            final amountField = find.widgetWithText(
              TextField,
              method == 'whish'
                  ? 'Full Whish amount already confirmed'
                  : 'Card amount already confirmed',
            );
            expect(tester.widget<TextField>(amountField).controller!.text, '2');
            await tester.ensureVisible(confirm);
            await drain();
            await tester.tap(confirm);
            for (
              var i = 0;
              i < 160 && find.byType(AlertDialog).evaluate().isNotEmpty;
              i++
            ) {
              await drain();
            }
            if (find.byType(AlertDialog).evaluate().isNotEmpty) {
              await diagnostics('declaration did not dismiss');
            }
            expect(find.byType(AlertDialog), findsNothing);
            var recorded = false;
            for (var i = 0; i < 160; i++) {
              recorded =
                  (await runIO(
                    () async =>
                        (await getDb().query(
                          IngredientPaymentJournal.table,
                        )).single['final_payload'] !=
                        null,
                  )) ==
                  true;
              if (recorded) break;
              await drain();
            }
            if (!recorded) await diagnostics('declaration not persisted');
            expect(
              recorded,
              true,
              reason: 'Observed payment must durably attach before retry',
            );
          } else {
            await tester.tap(find.text('Confirm'));
          }
          await until(find.text('Retry recorded checkout'));
          await tester.tap(find.text('Retry recorded checkout'));
        }
        await until(find.text('Review recorded receipt'));
        await tester.tap(find.text('Check recovery state'));
        for (var i = 0; i < 12; i++) {
          await drain();
        }
        await runIO(() async {
          final journal =
              (await getDb().query(IngredientPaymentJournal.table)).single;
          expect(journal['request_key'], key);
          expect(
            journal['basis'],
            IngredientPaymentJournal.basisOf(original.encode()),
          );
          final sale = (await getDb().query('orders')).single;
          if (table) {
            final saved =
                (await getDb().query(
                  'table_tabs',
                  where: 'table_name=?',
                  whereArgs: ['QA partial $variant'],
                )).single;
            expect(
              (jsonDecode(saved['items'] as String) as List).map(
                (i) => i['qty'],
              ),
              [1, 1],
            );
            expect(jsonDecode(saved['sent'] as String), {
              for (final i in original.items) '${i.product.id}': 1,
            });
          }
          expect(sale['payment_method'], method);
          expect(
            sale['paid_amount'],
            ['whish', 'cash'].contains(method)
                ? 2
                : method == 'card'
                ? (happy ? 1 : 2)
                : 0,
          );
          if (happy) {
            expect(
              sale['due_amount'],
              ['whish', 'cash'].contains(method)
                  ? 0
                  : method == 'card'
                  ? 1
                  : 2,
            );
            expect(
              sale['status'],
              ['whish', 'cash'].contains(method) ? 'completed' : 'due',
            );
          }
          expect(
            await getDb().query('order_tenders'),
            method != 'due' ? hasLength(1) : isEmpty,
          );
          if (foreign) {
            final tender = (await getDb().query('order_tenders')).single;
            expect(tender['currency_code'], 'EUR');
            expect(tender['amount'], method == 'card' ? 3 : 6);
            expect(tender['amount_in_base'], method == 'card' ? 1 : 2);
          }
          expect(await stock(finished.id), 0);
          expect(
            await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
            90000000,
          );
        });
        if (table) {
          await tester.tap(find.text('Review recorded receipt'));
          var reviewed = false;
          for (var i = 0; i < 160; i++) {
            await drain();
            reviewed =
                (await runIO(
                  () async =>
                      (await getDb().query(
                        IngredientPaymentJournal.table,
                      )).single['terminal_kind'] ==
                      'reviewed',
                )) ==
                true;
            final quantities =
                container.read(cartProvider).map((item) => item.qty).toList();
            if (reviewed &&
                quantities.length == 2 &&
                quantities.every((qty) => qty == 1)) {
              break;
            }
          }
          expect(
            reviewed,
            true,
            reason: 'Bounded table receipt review must complete',
          );
          expect(container.read(cartProvider).map((i) => i.qty), [1, 1]);
          await runIO(() async {
            expect(await getDb().query('orders'), hasLength(1));
            final saved =
                (await getDb().query(
                  'table_tabs',
                  where: 'table_name=?',
                  whereArgs: ['QA partial $variant'],
                )).single;
            expect(
              (jsonDecode(saved['items'] as String) as List).map(
                (i) => i['qty'],
              ),
              [1, 1],
            );
            expect(
              (await getDb().query(
                IngredientPaymentJournal.table,
              )).single['terminal_kind'],
              'reviewed',
            );
          });
        }
        await tester.pumpWidget(const SizedBox());
        for (var i = 0; i < 12; i++) {
          await drain();
        }
        container.dispose();
        disposed = true;
        for (var i = 0; i < 12; i++) {
          await drain();
        }
      },
      timeout: const Timeout(Duration(seconds: 120)),
    );
  }
}
