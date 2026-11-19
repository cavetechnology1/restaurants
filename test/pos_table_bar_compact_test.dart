import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/features/restaurant/table_session.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('This local layout fixture must not use the network.');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform oldPaths;
  late HttpOverrides? oldNetwork;
  late _NoNetwork network;
  late ProductEntity soup;
  late int actor;
  var prints = 0;
  var frameworkErrors = <Object>[];
  late String table;
  var tableSequence = 0;

  setUpAll(() async {
    // Use the same shipped fonts as the app; Ahem changes button geometry.
    for (final family in ['IBMPlexSans', 'IBMPlexSansArabic']) {
      final loader = FontLoader(family);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        loader.addFont(rootBundle.load('assets/fonts/$family-$weight.ttf'));
      }
      await loader.load();
    }
    root = await Directory.systemTemp.createTemp('restaurants-compact-table-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    await PreferencesService().ensureTable();
    actor = (await db.query('users', limit: 1)).single['id'] as int;
    await db.update('shop_profile', {'track_stock': 1}, where: 'id=1');
    final id = await db.insert('products', {
      'name': 'Fictional soup',
      'sku': 'compact-table-soup',
      'barcode': '',
      'sell_price': 6,
      'stock_qty': 20,
    });
    soup = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [id])).single,
    );
  });

  setUp(() async {
    frameworkErrors = <Object>[];
    // Process-wide table queues must not cross independent widget-test zones.
    table = '${++tableSequence}';
    await TableTabService().save(table, [
      CartItem(
        product: soup,
        qty: 2,
        unitPrice: 6,
        kitchenLineId: 'compact-soup-line',
      ),
    ]);
    PackageInfo.setMockInitialValues(
      appName: 'Cave Restaurants',
      packageName: 'technology.cave.restaurants',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    oldNetwork = HttpOverrides.current;
    network = _NoNetwork();
    HttpOverrides.global = network;
    prints = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('net.nfet.printing'), (
          call,
        ) async {
          prints++;
          throw StateError('No physical printer is part of this fixture.');
        });
  });

  tearDown(() async {
    expect(network.calls, 0);
    expect(prints, 0);
    HttpOverrides.global = oldNetwork;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('net.nfet.printing'),
          null,
        );
  });

  tearDownAll(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });

  Future<void> drain(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    final error = tester.takeException();
    if (error != null) {
      frameworkErrors.add(error);
    }
  }

  Future<void> until(
    WidgetTester tester,
    bool Function() ready,
    String reason,
  ) async {
    for (var i = 0; i < 120 && !ready(); i++) {
      await drain(tester);
    }
    expect(ready(), isTrue, reason: reason);
  }

  Future<void> show(WidgetTester tester, Finder control) async {
    expect(control, findsOneWidget);
    // A selected split may still be durably saving. Its temporary saving
    // overlay legitimately covers Checkout until the real table queue drains.
    // Keep the existing bounded readiness budget and the actual hit-test check.
    for (var i = 0; i < 120; i++) {
      await tester.ensureVisible(control);
      await tester.pump();
      if (control.hitTestable().evaluate().isNotEmpty) {
        break;
      }
      await drain(tester);
    }
    expect(control.hitTestable(), findsOneWidget);
  }

  for (final scenario in [
    for (final locale in ['en', 'ar']) ...[
      (locale: locale, width: 1000.0, split: false),
      (locale: locale, width: 1000.0, split: true),
      (locale: locale, width: 1200.0, split: true),
    ],
    // Actual wide-cart positive controls, after the six original red cases.
    for (final locale in ['en', 'ar'])
      (locale: locale, width: 2000.0, split: true),
  ]) {
    final locale = scenario.locale;
    testWidgets(
      '$locale table tools and checkout stay usable at ${scenario.width.toInt()}x680${scenario.split ? ' after selecting a split' : ''}',
      (tester) async {
        tester.view.physicalSize = Size(scenario.width, 680);
        tester.view.devicePixelRatio = 1;
        final scope = ProviderContainer(
          overrides: [
            currentUserProvider.overrideWith(
              (_) => UserSession(
                id: actor,
                username: 'fictional-owner',
                displayName: 'Fictional owner',
                role: 'owner',
              ),
            ),
            localeProvider.overrideWith((_) => Locale(locale)),
            shiftFeatureEnabledProvider.overrideWith((_) async => false),
            isOnlineProvider.overrideWith((_) => Stream.value(false)),
            shopNotificationsProvider.overrideWith(
              (_) => Stream.value(const []),
            ),
            localStorageHealthProvider.overrideWith((_) => Stream.value(null)),
            licenseStatusProvider.overrideWith((_) => const Stream.empty()),
            silentUpdateCheckProvider.overrideWith((_) async => null),
          ],
        );
        final navigation = <RouteSettings>[];
        Completer<void>? pendingTableSave;
        Timer? releaseTableSave;
        var saveGateEntered = false;
        final previousErrorHandler = FlutterError.onError;
        FlutterError.onError = (details) {
          debugPrint(details.toString());
          previousErrorHandler?.call(details);
        };
        addTearDown(() async {
          releaseTableSave?.cancel();
          if (pendingTableSave != null && !pendingTableSave.isCompleted) {
            pendingTableSave.complete();
          }
          await tester.pumpWidget(const SizedBox.shrink());
          for (var i = 0; i < 8; i++) {
            await drain(tester);
          }
          scope.dispose();
          await drain(tester);
          FlutterError.onError = previousErrorHandler;
          tester.view.reset();
        });
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: MaterialApp(
              onGenerateRoute: (settings) {
                if (settings.name != Routes.tables) return null;
                navigation.add(settings);
                return MaterialPageRoute<void>(
                  settings: settings,
                  builder:
                      (_) => const Scaffold(body: Text('Table destination')),
                );
              },
              theme: PosTheme.light(seedColor: Colors.teal),
              locale: Locale(locale),
              supportedLocales: supportedLocales,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                ...GlobalMaterialLocalizations.delegates,
              ],
              home: WorkspaceScope(
                navigate: navigation.add,
                child: AppShell(
                  primary: true,
                  currentRoute: Routes.pos,
                  body: PosScreen(table: table),
                ),
              ),
            ),
          ),
        );
        await until(
          tester,
          () =>
              scope.read(cartProvider).length == 1 &&
              find
                  .widgetWithIcon(FilledButton, Icons.call_split)
                  .hitTestable()
                  .evaluate()
                  .isNotEmpty,
          'The real table load must finish before using its tools.',
        );
        final t = AppLocalizations.of(tester.element(find.byType(PosScreen)));
        final split = find.widgetWithIcon(FilledButton, Icons.call_split);
        if (scenario.split) {
          await show(tester, split);
          await tester.tap(split);
          final add = find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithIcon(IconButton, Icons.add),
          );
          await until(
            tester,
            () => add.hitTestable().evaluate().isNotEmpty,
            'The actual serialized table flush must open the split dialog.',
          );
          await tester.tap(add);
          await tester.pump();
          final payPart = find.widgetWithText(
            FilledButton,
            t.tr('splitPayThisPart'),
          );
          await show(tester, payPart);
          if (scenario.width == 1200) {
            // Hold the real per-table write queue after the split dialog's
            // durable flush. The subsequent autosave must still reach SQLite.
            final gate = Completer<void>();
            pendingTableSave = gate;
            unawaited(
              TableTabService().exclusive(table, () async {
                saveGateEntered = true;
                await gate.future;
              }),
            );
            await until(
              tester,
              () => saveGateEntered,
              'The actual table-write queue must reach its held predecessor.',
            );
          }
          await tester.tap(payPart);
          await until(
            tester,
            () =>
                find.byType(AlertDialog).evaluate().isEmpty &&
                scope.read(cartProvider).single.qty == 1 &&
                scope.read(tableSplitRestProvider)?.single.qty == 1,
            'Choosing one soup must retain the other soup for the table.',
          );
        }

        final label = '${t.tr('tableLabel')} $table';
        final title = find.byWidgetPredicate(
          (widget) =>
              widget is Text && (widget.data?.startsWith(label) ?? false),
        );
        expect(title, findsOneWidget);
        expect(
          tester.getSize(title).height,
          lessThanOrEqualTo(36),
          reason:
              'A short table title must remain a readable single line, not a column of characters.',
        );
        if (scenario.split) {
          final notice = find.textContaining(t.tr('tableSplitFrozen'));
          expect(notice, findsOneWidget);
          expect(
            tester.getSize(notice).width,
            greaterThan(200),
            reason: 'The full split instruction needs readable line width.',
          );
          expect(tester.getSize(notice).height, lessThan(120));
        }
        final kitchen = find.byKey(const Key('local-kitchen-send'));
        final contentWidth =
            tester
                .getSize(
                  find
                      .ancestor(
                        of: kitchen,
                        matching: find.byType(LayoutBuilder),
                      )
                      .first,
                )
                .width;
        if (scenario.width >= 2000) {
          expect(
            contentWidth,
            greaterThanOrEqualTo(600),
            reason:
                'This positive control must exercise the actual wide table-bar branch.',
          );
        }
        final notice =
            scenario.split
                ? find.textContaining(t.tr('tableSplitFrozen'))
                : null;
        debugPrint(
          'TABLE_BAR_GEOMETRY locale=$locale window=${scenario.width.toInt()}x680 split=${scenario.split} contentWidth=$contentWidth titleHeight=${tester.getSize(title).height} noticeWidth=${notice == null ? 0 : tester.getSize(notice).width} noticeHeight=${notice == null ? 0 : tester.getSize(notice).height}',
        );
        final tables = find.descendant(
          of: find.byType(PosScreen),
          matching: find.widgetWithText(TextButton, t.tr('navTables')),
        );
        final checkout = find.widgetWithText(FilledButton, t.tr('checkout'));
        for (final control in [kitchen, tables, checkout]) {
          if (identical(control, checkout) && pendingTableSave != null) {
            await tester.ensureVisible(control);
            await tester.pump();
            final saving = find.text(t.tr('tableSaving'));
            final savingVisible = saving.evaluate().isNotEmpty;
            final checkoutReachable =
                control.hitTestable().evaluate().isNotEmpty;
            final checkoutRect = tester.getRect(control);
            debugPrint(
              'CHECKOUT_SAVE_GATE locale=$locale saving=$savingVisible '
              'hit=$checkoutReachable target=$checkoutRect',
            );
            expect(saveGateEntered, isTrue);
            expect(pendingTableSave.isCompleted, isFalse);
            expect(saving, findsOneWidget);
            expect(checkoutReachable, isFalse);
            // A bounded fake-frame delay controls when the real queued write
            // may proceed; no table data or production flag is bypassed.
            final saveGate = pendingTableSave;
            releaseTableSave = Timer(const Duration(milliseconds: 100), () {
              if (!saveGate.isCompleted) {
                saveGate.complete();
              }
            });
          }
          await show(tester, control);
          if (identical(control, checkout) && pendingTableSave != null) {
            expect(pendingTableSave.isCompleted, isTrue);
            expect(find.text(t.tr('tableSaving')), findsNothing);
            expect(find.text(t.tr('tableSaveFailed')), findsNothing);
            final checkoutReachable =
                control.hitTestable().evaluate().isNotEmpty;
            final checkoutRect = tester.getRect(control);
            debugPrint(
              'CHECKOUT_SAVE_READY locale=$locale saving=false '
              'hit=$checkoutReachable target=$checkoutRect',
            );
          }
        }
        expect(tester.widget<FilledButton>(checkout).onPressed, isNotNull);
        expect(
          tester.widget<FilledButton>(kitchen).onPressed,
          scenario.split ? isNull : isNotNull,
          reason: 'A selected split keeps the existing kitchen-send guard.',
        );
        if (scenario.split) {
          final cancel = find.widgetWithIcon(FilledButton, Icons.call_merge);
          await show(tester, cancel);
          await tester.tap(cancel);
          await tester.pump();
          expect(scope.read(tableSplitRestProvider), isNull);
          expect(scope.read(cartProvider).single.qty, 2);
          expect(find.textContaining(t.tr('tableSplitFrozen')), findsNothing);
        }
        await show(tester, split);
        expect(tester.widget<FilledButton>(split).onPressed, isNotNull);
        await show(tester, tables);
        await tester.tap(tables);
        await until(
          tester,
          () => navigation.any((route) => route.name == Routes.tables),
          'The existing Tables action must preserve the bill and navigate.',
        );
        // Read the stored bill directly after the real Tables flush/navigation.
        // A service queue chained inside FakeAsync must not be awaited from runAsync.
        final persisted =
            (await tester.runAsync(() async {
              final db = AppDatabase.instance.db;
              return (
                orders: await db.query('orders'),
                tenders: await db.query('order_tenders'),
                tickets: await LocalKitchenTicketStore(db).list(actorId: actor),
                products: await db.query(
                  'products',
                  where: 'id=?',
                  whereArgs: [soup.id],
                ),
                tabs: await db.query(
                  'table_tabs',
                  where: 'table_name=?',
                  whereArgs: [table],
                ),
              );
            }))!;
        expect(persisted.orders, isEmpty);
        expect(persisted.tenders, isEmpty);
        expect(persisted.tickets, isEmpty);
        expect(persisted.products.single['stock_qty'], 20);
        final saved =
            (jsonDecode(persisted.tabs.single['items'] as String) as List)
                .cast<Map<String, dynamic>>();
        expect(saved, hasLength(1));
        expect(saved.single['productId'], soup.id);
        expect(saved.single['qty'], 2);
        expect(saved.single['unitPrice'], 6);
        expect(network.calls, 0);
        expect(prints, 0);
        expect(tester.takeException(), isNull);
        expect(
          frameworkErrors,
          isEmpty,
          reason: 'No layout/frame error is allowed.',
        );
      },
    );
  }
}
