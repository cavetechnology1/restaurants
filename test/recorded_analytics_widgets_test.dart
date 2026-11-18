// Real SQLite + actual Dashboard/Analytics. Only unrelated native/network
// surfaces are replaced. Historical money and analytics remain production code.
import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/analytics_service.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/currency_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/analytics/analytics_screen.dart';
import 'package:cave_restaurants/features/dashboard/dashboard_screen.dart';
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

String _visibleText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
    .join('\n');

class _Sale {
  const _Sale(
    this.code,
    this.places,
    this.total,
    this.paid,
    this.due, {
    this.daysAgo = 0,
    this.method = 'cash',
    this.date,
  });
  final String code, method;
  final String? date;
  final int? places;
  final double total, paid, due;
  final int daysAgo;
}

// Delays only delivery, never fabricates aggregate values. Real SQLite-backed
// implementations compute the exact snapshot before each completion gate.
class _DelayedAnalytics extends AnalyticsService {
  _DelayedAnalytics({this.holdLeaders = false});
  final bool holdLeaders;
  final leaderGates = <Completer<void>>[];
  final leadersReady = <int>{};
  final leaderFailures = <int>{};
  @override
  Future<RecordedLeaders> recordedLeaders({int limit = 10}) async {
    final index = leaderGates.length;
    final gate = Completer<void>();
    leaderGates.add(gate);
    final result = await super.recordedLeaders(limit: limit);
    leadersReady.add(index);
    if (holdLeaders) await gate.future;
    if (leaderFailures.contains(index)) {
      throw StateError('Synthetic leader failure');
    }
    return result;
  }

  final gates = <Completer<void>>[];
  final captured = <({DateTime from, DateTime to})>[];
  final ready = <int>{};
  final failures = <int>{};
  @override
  Future<RecordedPeriod> recordedPeriod({
    required DateTime from,
    required DateTime to,
  }) => throw StateError('Live saved-date UI must not use the old instant API');
  @override
  Future<RecordedSavedDatePeriod> recordedSavedDatePeriod(
    SavedDateRange range,
  ) async {
    final from = range.start.toLocalDateTime();
    final to = range.end.toLocalDateTime();
    final index = gates.length;
    final gate = Completer<void>();
    gates.add(gate);
    captured.add((from: from, to: to));
    final result = await super.recordedSavedDatePeriod(range);
    ready.add(index);
    await gate.future;
    if (failures.contains(index)) throw StateError('Synthetic load failure');
    return result;
  }
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 120 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: 'bounded actual SQLite/widget completion');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const package = MethodChannel('dev.fluttercommunity.plus/package_info');
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  const printing = MethodChannel('net.nfet.printing');
  late Directory root;
  late PathProviderPlatform previousPaths;
  ProviderContainer? container;
  Future<void> Function()? releaseQueuedSql;
  var dashboardOpened = false;
  var snapshotReady = false;
  late int launches, prints, requests, currentFormats;
  late Map<String, List<Map<String, Object?>>> savedTables;
  final orderIds = <int>[];
  final customerIds = <int>[];
  int? productId;
  Future<Map<String, List<Map<String, Object?>>>> snapshot() async {
    final db = AppDatabase.instance.db;
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
    );
    return {
      for (final row in tables)
        row['name']! as String: await db.query(row['name']! as String),
    };
  }

  void widgetCase(String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      final client = MockClient((request) async {
        requests++;
        if (request.url.host == 'positive-canary.example.test') {
          return http.Response('canary', 200);
        }
        throw StateError('Unexpected network request: ${request.url}');
      });
      await http.runWithClient(() async {
        expect(
          (await http.get(Uri.https('positive-canary.example.test'))).body,
          'canary',
        );
        expect(requests, 1);
        requests = 0;
        try {
          await body(tester);
        } finally {
          // Release the controlled SQL gate before awaiting dependent readers.
          await releaseQueuedSql?.call();
          releaseQueuedSql = null;
          if (dashboardOpened && container != null) {
            await _until(
              tester,
              () =>
                  !container!.read(productListProvider).isLoading &&
                  !container!.read(dueOrdersProvider).isLoading &&
                  !container!.read(orderListProvider).isLoading &&
                  !container!.read(allOrderCountProvider).isLoading,
            );
            expect(container!.read(productListProvider).hasError, isFalse);
            expect(container!.read(dueOrdersProvider).hasError, isFalse);
            expect(container!.read(orderListProvider).hasError, isFalse);
            expect(container!.read(allOrderCountProvider).hasError, isFalse);
          }
          await tester.pumpWidget(const SizedBox());
          container?.dispose();
          container = null;
          await tester.pump();
          if (snapshotReady) {
            expect(await tester.runAsync(snapshot), savedTables);
          }
          expect(launches, 0);
          expect(prints, 0);
          expect(requests, 0);
          expect(currentFormats, 0);
        }
      }, () => client);
      client.close();
    });
  }

  setUp(() async {
    dashboardOpened = false;
    snapshotReady = false;
    releaseQueuedSql = null;
    root = await Directory.systemTemp.createTemp('recorded-analytics-widget-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    await PreferencesService().setString('setup_checklist_dismissed', 'true');
    await CurrencyService().upsert(
      const CurrencyEntity(
        code: 'JOD',
        name: 'Edited current dinar',
        symbol: 'TODAY-JOD',
        rateToBase: 987,
        decimalPlaces: 2,
        symbolPosition: 'before',
      ),
    );
    launches = 0;
    prints = 0;
    requests = 0;
    currentFormats = 0;
    FlutterSecureStorage.setMockInitialValues({});
    orderIds.clear();
    customerIds.clear();
    productId = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      package,
      (_) async => {
        'appName': 'Synthetic analytics',
        'packageName': 'synthetic.analytics',
        'version': '1.0.0',
        'buildNumber': '1',
      },
    );
    messenger.setMockMethodCallHandler(launcher, (_) async {
      launches++;
      throw StateError('Synthetic launcher canary');
    });
    messenger.setMockMethodCallHandler(printing, (_) async {
      prints++;
      throw StateError('Synthetic printing canary');
    });
    // The forbidden-native counters must be effective, not unreachable mocks.
    await expectLater(
      launcher.invokeMethod<void>('positive-canary'),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      printing.invokeMethod<void>('positive-canary'),
      throwsA(isA<PlatformException>()),
    );
    expect(launches, 1);
    expect(prints, 1);
    launches = prints = 0;
  });

  tearDown(() async {
    await releaseQueuedSql?.call();
    releaseQueuedSql = null;
    expect(launches, 0);
    expect(prints, 0);
    expect(requests, 0);
    expect(currentFormats, 0);
    FlutterSecureStorage.setMockInitialValues({});
    container?.dispose();
    container = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(package, null);
    messenger.setMockMethodCallHandler(launcher, null);
    messenger.setMockMethodCallHandler(printing, null);
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  Future<void> open(
    WidgetTester tester,
    Widget screen, {
    List<_Sale> sales = const [
      _Sale('JOD', 3, 1.001, 1, .001),
      _Sale('USD', 2, 10.25, 10.25, 0, method: 'card'),
    ],
    String locale = 'en',
    Size size = const Size(1920, 1200),
    AnalyticsService? service,
    bool settle = true,
    bool lines = false,
    Future<void> Function()? afterSeed,
  }) async {
    await tester.runAsync(() async {
      final db = AppDatabase.instance.db;
      if (lines) {
        productId = await db.insert('products', {
          'name': 'Synthetic product',
          'sku': 'ANALYTICS-SKU',
          'barcode': '',
          'sell_price': 1,
        });
      }
      for (var i = 0; i < sales.length; i++) {
        final row = sales[i];
        final customer = await db.insert('customers', {
          'name': 'Synthetic customer $i',
        });
        customerIds.add(customer);
        final id = await db.insert('orders', {
          'receipt_number': 'SYNTHETIC-$i',
          'user_id': 1,
          'customer_id': customer,
          'subtotal': row.total,
          'total_amount': row.total,
          'paid_amount': row.paid,
          'due_amount': row.due,
          'currency_code': row.code,
          'currency_decimal_places': row.places,
          'status': row.due > 0 ? 'due' : 'completed',
          'payment_method': row.method,
          'created_at':
              row.date ??
              DateTime.now()
                  .subtract(Duration(days: row.daysAgo, hours: 1))
                  .toUtc()
                  .toIso8601String(),
        });
        orderIds.add(id);
        if (lines) {
          await db.insert('order_items', {
            'order_id': id,
            'product_id': productId,
            'product_name': 'Synthetic product',
            'qty': 1,
            'unit_price': row.total,
            'line_total': row.total,
          });
        }
      }
      await afterSeed?.call();
      container = ProviderContainer(
        overrides: [
          if (service != null)
            analyticsServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(
            (_) => const UserSession(
              id: 1,
              username: 'synthetic',
              displayName: 'Synthetic cashier',
              role: 'cashier',
            ),
          ),
          cloudSyncEnabledProvider.overrideWith((_) async => false),
          isOnlineProvider.overrideWith((_) => Stream.value(false)),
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
      await container!.read(currencyListProvider.future);
      await container!.read(shopProfileProvider.future);
      expect(
        container!.read(shopProfileProvider).requireValue.baseCurrency,
        'USD',
      );
      expect(
        container!.read(moneyFormatterProvider)(1.001, code: 'JOD'),
        'TODAY-JOD 1.00',
      );
      savedTables = await snapshot();
      snapshotReady = true;
    });
    dashboardOpened = screen is DashboardScreen;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: ProviderScope(
          overrides: [
            moneyFormatterProvider.overrideWith(
              (_) => (amount, {code}) {
                currentFormats++;
                throw StateError(
                  'Historical summary must not use current formatting',
                );
              },
            ),
          ],
          child: MaterialApp(
            locale: Locale(locale),
            supportedLocales: supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: screen,
          ),
        ),
      ),
    );
    if (settle) {
      await _until(
        tester,
        () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );
    }
    expect(tester.takeException(), isNull);
  }

  widgetCase('real Dashboard keeps mixed recorded units separate', (
    tester,
  ) async {
    await open(tester, const DashboardScreen());
    final text = _visibleText(tester);
    expect(text, contains('JOD 1.001'));
    expect(text, contains('USD 10.25'));
    expect(text, isNot(contains('11.25')));
    expect(text, isNot(contains('TODAY-JOD')));
  });

  widgetCase('real Analytics keeps mixed recorded units separate', (
    tester,
  ) async {
    await open(tester, const AnalyticsScreen());
    final text = _visibleText(tester);
    expect(text, contains('JOD 1.001'));
    expect(text, contains('USD 10.25'));
    expect(text, isNot(contains('11.25')));
    expect(text, isNot(contains('TODAY-JOD')));
  });

  widgetCase('real Analytics sales count includes both saved sales', (
    tester,
  ) async {
    await open(tester, const AnalyticsScreen());
    final count =
        tester
            .widget<Text>(find.byKey(const ValueKey('analytics-sale-count')))
            .data!;
    expect(count, contains('2'));
    expect(count, isNot(contains('0')));
  });

  for (final locale in ['en', 'ar']) {
    for (final size in [const Size(900, 760), const Size(1920, 1200)]) {
      widgetCase(
        'recorded Analytics $locale ${size.width} preserves units and layout',
        (tester) async {
          await open(
            tester,
            const AnalyticsScreen(),
            locale: locale,
            size: size,
            lines: true,
          );
          final text = _visibleText(tester);
          expect(text, contains('JOD 1.001'));
          expect(text, contains('USD 10.25'));
          expect(text, isNot(contains('TODAY-JOD')));
          expect(find.byType(PieChart), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  widgetCase(
    'unknown recorded units remain explicit while unsafe and missing units never chart as zero',
    (tester) async {
      await open(
        tester,
        const AnalyticsScreen(),
        sales: const [
          _Sale('ZZZ', 3, .001, 0, .001),
          _Sale('JOD', null, 1.001, 1, .001),
          _Sale('', 2, 8, 8, 0),
          _Sale('USD', 2, 2.001, 2, .001),
        ],
      );
      final text = _visibleText(tester);
      expect(text, contains('ZZZ 0.001'));
      for (final code in ['JOD', 'missing', 'USD']) {
        expect(
          find.byKey(ValueKey('analytics-unavailable-$code')),
          findsOneWidget,
        );
        expect(find.byKey(ValueKey('analytics-chart-$code')), findsNothing);
      }
      expect(find.byKey(const ValueKey('analytics-chart-ZZZ')), findsOneWidget);
      expect(find.byKey(const ValueKey('analytics-revenue-JOD')), findsNothing);
      expect(text, isNot(contains('USD 2.00')));
    },
  );

  widgetCase(
    'conflicting recorded precision makes the whole currency unavailable',
    (tester) async {
      await open(
        tester,
        const DashboardScreen(),
        sales: const [
          _Sale('JOD', 3, 1.001, 1, .001),
          _Sale('JOD', 2, 2, 2, 0),
        ],
      );
      expect(
        find.byKey(const ValueKey('dashboard-unavailable-JOD')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('dashboard-revenue-JOD')), findsNothing);
      expect(find.byKey(const ValueKey('dashboard-chart-JOD')), findsNothing);
    },
  );

  widgetCase(
    'recorded chart tooltip uses exact saved strings rather than current format',
    (tester) async {
      await open(tester, const DashboardScreen());
      final chart = tester.widget<LineChart>(
        find.byKey(const ValueKey('dashboard-chart-JOD')),
      );
      final bar = chart.data.lineBarsData.single;
      expect(bar.spots, hasLength(1));
      expect(bar.spots.single.y, closeTo(1.001, 1e-12));
      final tooltip = chart.data.lineTouchData.touchTooltipData.getTooltipItems(
        [LineBarSpot(bar, 0, bar.spots.single)],
      );
      expect(tooltip.single!.text, contains('JOD 1.001'));
      expect(tooltip.single!.text, isNot(contains('TODAY-JOD')));
      final usd = tester.widget<LineChart>(
        find.byKey(const ValueKey('dashboard-chart-USD')),
      );
      expect(
        usd.data.lineBarsData.single.spots.single.y,
        closeTo(10.25, 1e-12),
      );
    },
  );

  widgetCase(
    'net negative return keeps its unit signed method row and does not add a sale',
    (tester) async {
      await open(
        tester,
        const AnalyticsScreen(),
        sales: const [_Sale('JOD', 3, 1.001, 1.001, 0, daysAgo: 60)],
        afterSeed: () async {
          await AppDatabase.instance.db.insert('sale_returns', {
            'id': 'synthetic-return',
            'fingerprint': 'synthetic-fingerprint',
            'order_id': orderIds.single,
            'actor_id': 1,
            'actor_name': 'Synthetic cashier',
            'reason': 'Synthetic test return',
            'method': 'cash',
            'currency_code': 'JOD',
            'decimal_places': 3,
            'amount': 1.001,
            'tax_amount': 0,
            'discount_amount': 0,
            'subtotal': 1.001,
            'service_charge': 0,
            'created_at':
                DateTime.now()
                    .subtract(const Duration(hours: 1))
                    .toUtc()
                    .toIso8601String(),
          });
        },
      );
      final text = _visibleText(tester);
      expect(text, contains('JOD -1.001'));
      final count =
          tester
              .widget<Text>(find.byKey(const ValueKey('analytics-sale-count')))
              .data!;
      expect(count, contains('0'));
      expect(find.byType(PieChart), findsNothing);
      expect(text, contains('cash'));
      final chart = tester.widget<LineChart>(
        find.byKey(const ValueKey('analytics-chart-JOD')),
      );
      expect(
        chart.data.lineBarsData.single.spots.single.y,
        closeTo(-1.001, 1e-12),
      );
    },
  );

  widgetCase(
    'product quantity survives while revenue and customer rankings remain separated by unit',
    (tester) async {
      await open(tester, const AnalyticsScreen(), lines: true);
      final text = _visibleText(tester);
      expect(text, contains('Synthetic product'));
      expect(text, contains('1. Synthetic customer 0'));
      expect(text, contains('1. Synthetic customer 1'));
      expect(text, contains('JOD 1.001'));
      expect(text, contains('USD 10.25'));
      expect(text, isNot(contains('11.25')));
      expect(
        find.byKey(ValueKey('analytics-product-local:$productId-quantity')),
        findsOneWidget,
      );
      final qty =
          tester
              .widget<Text>(
                find.byKey(
                  ValueKey('analytics-product-local:$productId-quantity'),
                ),
              )
              .data!;
      expect(qty, contains('2'));
    },
  );

  widgetCase(
    'latest refresh success ignores old failure and newest failure clears values then retry recovers',
    (tester) async {
      final service = _DelayedAnalytics();
      await open(
        tester,
        const AnalyticsScreen(),
        service: service,
        settle: false,
      );
      await _until(tester, () => service.ready.contains(0));
      await tester.tap(find.byKey(const ValueKey('analytics-refresh')));
      await tester.pump();
      await _until(tester, () => service.ready.contains(1));
      service.gates[1].complete();
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('analytics-revenue-JOD'))
                .evaluate()
                .isNotEmpty,
      );
      service.failures.add(0);
      service.gates[0].complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('analytics-retry')), findsNothing);
      expect(_visibleText(tester), contains('JOD 1.001'));
      await tester.tap(find.byKey(const ValueKey('analytics-refresh')));
      await tester.pump();
      await _until(tester, () => service.ready.contains(2));
      service.failures.add(2);
      service.gates[2].complete();
      await _until(
        tester,
        () =>
            find.byKey(const ValueKey('analytics-retry')).evaluate().isNotEmpty,
      );
      expect(find.byKey(const ValueKey('analytics-revenue-JOD')), findsNothing);
      expect(_visibleText(tester), isNot(contains('JOD 1.001')));
      await tester.tap(find.byKey(const ValueKey('analytics-retry')));
      await tester.pump();
      await _until(tester, () => service.ready.contains(3));
      service.gates[3].complete();
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('analytics-revenue-JOD'))
                .evaluate()
                .isNotEmpty,
      );
      expect(_visibleText(tester), contains('JOD 1.001'));
      expect(tester.takeException(), isNull);
    },
  );

  widgetCase(
    'late success cannot overwrite newest failure and unmount rejects late delivery',
    (tester) async {
      final service = _DelayedAnalytics();
      await open(
        tester,
        const AnalyticsScreen(),
        service: service,
        settle: false,
      );
      await _until(tester, () => service.ready.contains(0));
      await tester.tap(find.byKey(const ValueKey('analytics-refresh')));
      await tester.pump();
      await _until(tester, () => service.ready.contains(1));
      service.failures.add(1);
      service.gates[1].complete();
      await _until(
        tester,
        () =>
            find.byKey(const ValueKey('analytics-retry')).evaluate().isNotEmpty,
      );
      service.gates[0].complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('analytics-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('analytics-revenue-JOD')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('analytics-retry')));
      await tester.pump();
      await _until(tester, () => service.ready.contains(2));
      await tester.pumpWidget(const SizedBox());
      service.gates[2].complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  widgetCase(
    'real range picker captures new bounds and older success cannot relabel them',
    (tester) async {
      final service = _DelayedAnalytics();
      await open(
        tester,
        const AnalyticsScreen(),
        service: service,
        settle: false,
        sales: const [
          _Sale('JOD', 3, 1.001, 1, .001, daysAgo: 2),
          _Sale('USD', 2, 10.25, 10.25, 0, daysAgo: 20),
        ],
      );
      await _until(tester, () => service.ready.contains(0));
      await tester.tap(find.byKey(const ValueKey('analytics-range')));
      await tester.pump(const Duration(milliseconds: 300));
      final edit = find.byIcon(Icons.edit_outlined);
      await tester.tap(
        edit.evaluate().isNotEmpty ? edit : find.byIcon(Icons.edit),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final now = DateTime.now();
      final from = DateTime(now.year, now.month, now.day - 3);
      final to = DateTime(now.year, now.month, now.day - 1);
      String inputDate(DateTime d) => '${d.month}/${d.day}/${d.year}';
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.at(0), inputDate(from));
      await tester.enterText(fields.at(1), inputDate(to));
      await tester.tap(find.text('OK'));
      await tester.pump(const Duration(milliseconds: 300));
      await _until(tester, () => service.ready.contains(1));
      expect(service.captured[1].from, from);
      expect(service.captured[1].to, to);
      expect(service.captured[0].from.isBefore(from), isTrue);
      service.gates[1].complete();
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('analytics-revenue-JOD'))
                .evaluate()
                .isNotEmpty,
      );
      expect(find.byKey(const ValueKey('analytics-revenue-USD')), findsNothing);
      service.gates[0].complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('analytics-revenue-USD')), findsNothing);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('analytics-sale-count')))
            .data,
        '1',
      );
      expect(tester.takeException(), isNull);
    },
  );

  widgetCase(
    'late leader failure is fenced and latest leader failure clears the period too',
    (tester) async {
      final service = _DelayedAnalytics(holdLeaders: true);
      await open(
        tester,
        const AnalyticsScreen(),
        service: service,
        settle: false,
        lines: true,
      );
      await _until(tester, () => service.ready.contains(0));
      service.gates[0].complete();
      await _until(tester, () => service.leadersReady.contains(0));
      await tester.tap(find.byKey(const ValueKey('analytics-refresh')));
      await tester.pump();
      await _until(tester, () => service.ready.contains(1));
      service.gates[1].complete();
      await _until(tester, () => service.leadersReady.contains(1));
      service.leaderGates[1].complete();
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('analytics-revenue-JOD'))
                .evaluate()
                .isNotEmpty,
      );
      service.leaderFailures.add(0);
      service.leaderGates[0].complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('analytics-retry')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('analytics-refresh')));
      await tester.pump();
      await _until(tester, () => service.ready.contains(2));
      service.gates[2].complete();
      await _until(tester, () => service.leadersReady.contains(2));
      service.leaderFailures.add(2);
      service.leaderGates[2].complete();
      await _until(
        tester,
        () =>
            find.byKey(const ValueKey('analytics-retry')).evaluate().isNotEmpty,
      );
      expect(find.byKey(const ValueKey('analytics-revenue-JOD')), findsNothing);
      expect(_visibleText(tester), isNot(contains('Synthetic product')));
      expect(tester.takeException(), isNull);
    },
  );
  widgetCase(
    'Dashboard retry recovers a failed real snapshot and ignores delivery after unmount',
    (tester) async {
      final service = _DelayedAnalytics();
      await open(
        tester,
        const DashboardScreen(),
        service: service,
        settle: false,
      );
      await _until(tester, () => service.ready.contains(0));
      service.failures.add(0);
      service.gates[0].complete();
      await _until(
        tester,
        () =>
            find.byKey(const ValueKey('dashboard-retry')).evaluate().isNotEmpty,
      );
      expect(find.byKey(const ValueKey('dashboard-revenue-JOD')), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('dashboard-retry')));
      await tester.tap(find.byKey(const ValueKey('dashboard-retry')));
      await tester.pump();
      await _until(tester, () => service.ready.contains(1));
      service.gates[1].complete();
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('dashboard-revenue-JOD'))
                .evaluate()
                .isNotEmpty,
      );
      expect(_visibleText(tester), contains('JOD 1.001'));
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );

  widgetCase('Dashboard unmount rejects a pending real snapshot', (
    tester,
  ) async {
    final service = _DelayedAnalytics();
    await open(
      tester,
      const DashboardScreen(),
      service: service,
      settle: false,
    );
    await _until(tester, () => service.ready.contains(0));
    await tester.pumpWidget(const SizedBox());
    service.gates[0].complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  widgetCase(
    'customer ranks restart per denomination and sort only saved same-unit amounts',
    (tester) async {
      await open(
        tester,
        const AnalyticsScreen(),
        sales: const [
          _Sale('JOD', 3, 1.001, 1.001, 0),
          _Sale('USD', 2, 100, 100, 0),
          _Sale('JOD', 3, 2.002, 2.002, 0),
          _Sale('USD', 2, 50, 50, 0),
        ],
      );
      final text = _visibleText(tester);
      expect(text, contains('1. Synthetic customer 2'));
      expect(text, contains('2. Synthetic customer 0'));
      expect(text, contains('1. Synthetic customer 1'));
      expect(text, contains('2. Synthetic customer 3'));
      final jod = find.byKey(const ValueKey('analytics-customer-currency-JOD'));
      final usd = find.byKey(const ValueKey('analytics-customer-currency-USD'));
      expect(
        find.descendant(
          of: jod,
          matching: find.text('1. Synthetic customer 2'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: jod,
          matching: find.text('2. Synthetic customer 0'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: usd,
          matching: find.text('1. Synthetic customer 1'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: usd,
          matching: find.text('2. Synthetic customer 3'),
        ),
        findsOneWidget,
      );
      expect(
        text.indexOf('1. Synthetic customer 2'),
        lessThan(text.indexOf('2. Synthetic customer 0')),
      );
      expect(
        text.indexOf('1. Synthetic customer 1'),
        lessThan(text.indexOf('2. Synthetic customer 3')),
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                ValueKey('analytics-customer-${customerIds[2]}-revenue-JOD'),
              ),
            )
            .data,
        contains('JOD 2.002'),
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                ValueKey('analytics-customer-${customerIds[1]}-revenue-USD'),
              ),
            )
            .data,
        contains('USD 100.00'),
      );
    },
  );

  widgetCase('Analytics unmount rejects pending real leader delivery', (
    tester,
  ) async {
    final service = _DelayedAnalytics(holdLeaders: true);
    await open(
      tester,
      const AnalyticsScreen(),
      service: service,
      settle: false,
    );
    await _until(tester, () => service.ready.contains(0));
    service.gates[0].complete();
    await _until(tester, () => service.leadersReady.contains(0));
    await tester.pumpWidget(const SizedBox());
    service.leaderGates[0].complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
  widgetCase(
    'import missing source identity preserves exact line money and shows incomplete product notice',
    (tester) async {
      await open(
        tester,
        const AnalyticsScreen(),
        sales: const [_Sale('USD', 2, 10, 10, 0)],
        afterSeed: () async {
          final id = orderIds.single;
          await AppDatabase.instance.db.update(
            'orders',
            {'source': 'web'},
            where: 'id=?',
            whereArgs: [id],
          );
          await AppDatabase.instance.db.insert('cloud_order_state', {
            'cloud_id': 'synthetic-cloud-$id',
            'snapshot_json': '{}',
            'order_id': id,
            'receipt_json': jsonEncode(
              encodeFirestoreFields({
                'currency': 'USD',
                'currencyDecimalPlaces': 2,
                'totalAmount': 10.0,
                'paidAmount': 10.0,
                'dueAmount': 0.0,
                'discountAmount': 0.0,
                'tax': 0.0,
                'items': [
                  {
                    'productId': 'remote-sku',
                    'productName': 'Unqualified source product',
                    'quantity': 2,
                    'total': 10.0,
                  },
                ],
              }),
            ),
          });
        },
      );
      expect(
        find.byKey(const ValueKey('analytics-imported-unavailable')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('analytics-products-unavailable')),
        findsOneWidget,
      );
      final prefix = 'analytics-product-import-line:${orderIds.single}:0';
      expect(find.byKey(ValueKey('$prefix-incomplete')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(ValueKey('$prefix-quantity'))).data,
        contains('2'),
      );
      expect(
        tester.widget<Text>(find.byKey(ValueKey('$prefix-revenue-USD'))).data,
        contains('USD 10.00'),
      );
    },
  );
  widgetCase(
    'Dashboard ready money does not imply queued count SQL has completed',
    (tester) async {
      await open(tester, const DashboardScreen());
      await _until(
        tester,
        () =>
            container!.read(productListProvider).hasValue &&
            !container!.read(productListProvider).isLoading &&
            container!.read(dueOrdersProvider).hasValue &&
            !container!.read(dueOrdersProvider).isLoading &&
            container!.read(orderListProvider).hasValue &&
            !container!.read(orderListProvider).isLoading &&
            container!.read(allOrderCountProvider).hasValue &&
            !container!.read(allOrderCountProvider).isLoading,
      );

      final entered = Completer<void>();
      final release = Completer<void>();
      var transactionDone = false;
      Future<void>? queuedOrders;
      Future<void>? queuedCount;
      var ordersDone = false;
      var countDone = false;
      releaseQueuedSql = () async {
        if (!release.isCompleted) release.complete();
        await _until(
          tester,
          () =>
              transactionDone &&
              (queuedOrders == null || ordersDone) &&
              (queuedCount == null || countDone),
        );
      };
      await tester.runAsync(() async {
        AppDatabase.instance.db
            .transaction((tx) async {
              await tx.rawQuery('SELECT 1 AS controlled_read_only_gate');
              entered.complete();
              await release.future;
            })
            .then((_) {
              transactionDone = true;
            });
      });
      await _until(tester, () => entered.isCompleted);
      container!.invalidate(orderListProvider);
      container!.invalidate(allOrderCountProvider);
      queuedOrders = container!.read(orderListProvider.future).then((_) {
        ordersDone = true;
      });
      queuedCount = container!.read(allOrderCountProvider.future).then((_) {
        countDone = true;
      });
      await tester.pump();
      expect(ordersDone, isFalse);
      expect(countDone, isFalse);
      expect(container!.read(allOrderCountProvider).isLoading, isTrue);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('dashboard-revenue-JOD')))
            .data,
        contains('JOD 1.001'),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('dashboard-revenue-USD')))
            .data,
        contains('USD 10.25'),
      );
      // The in-body finalizer releases and awaits these exact readers before
      // Flutter checks pending timers; deferred teardown is only a fallback.
    },
  );
  widgetCase('Dashboard default is seven saved dates through displayed today', (
    tester,
  ) async {
    final today = DateTime(2026, 3, 10, 23, 59);
    await open(
      tester,
      DashboardScreen(calendarToday: today),
      sales: const [
        _Sale('JOD', 3, 1.001, 1.001, 0, date: '2026-03-04T00:00:00Z'),
        _Sale('USD', 2, 10.25, 10.25, 0, date: '2026-03-10T23:59:59.999999999'),
        _Sale('USD', 2, 128, 128, 0, date: '2026-03-03T23:59:59Z'),
        _Sale('USD', 2, 256, 256, 0, date: '2026-03-11T00:00:00Z'),
      ],
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('dashboard-saved-date-range')),
          )
          .data,
      '2026-03-04 - 2026-03-10',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('dashboard-saved-date-count')),
          )
          .data,
      '7 saved calendar dates (inclusive)',
    );
    expect(_visibleText(tester), contains('JOD 1.001'));
    expect(_visibleText(tester), contains('USD 10.25'));
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('dashboard-sale-count')))
          .data,
      '2',
    );
  });

  widgetCase(
    'Analytics default is thirty inclusive saved dates not a rolling duration',
    (tester) async {
      await open(
        tester,
        AnalyticsScreen(calendarToday: DateTime(2026, 3, 10, 1)),
        sales: const [
          _Sale('JOD', 3, 1.001, 1.001, 0, date: '2026-02-09'),
          _Sale(
            'USD',
            2,
            10.25,
            10.25,
            0,
            date: '2026-03-10T23:59:59.999999999Z',
          ),
          _Sale('USD', 2, 128, 128, 0, date: '2026-02-08T23:59:59Z'),
          _Sale('USD', 2, 256, 256, 0, date: '2026-03-11T00:00:00Z'),
        ],
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('analytics-saved-date-range')),
            )
            .data,
        '2026-02-09 - 2026-03-10',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('analytics-saved-date-count')),
            )
            .data,
        '30 saved calendar dates (inclusive)',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('analytics-sale-count')))
            .data,
        '2',
      );
      expect(_visibleText(tester), contains('JOD 1.001'));
      expect(_visibleText(tester), contains('USD 10.25'));
    },
  );

  widgetCase(
    'actual picker includes selected last-day noon and fraction but excludes next midnight',
    (tester) async {
      await open(
        tester,
        AnalyticsScreen(calendarToday: DateTime(2026, 11, 18)),
        sales: const [
          _Sale('USD', 2, 10.25, 10.25, 0, date: '2026-11-17T00:00:00Z'),
          _Sale('JOD', 3, 1.001, 1.001, 0, date: '2026-11-18T12:00:00'),
          _Sale(
            'JOD',
            3,
            .001,
            .001,
            0,
            date: '2026-11-18T23:59:59.999999999+05:45',
          ),
          _Sale('USD', 2, 128, 128, 0, date: '2026-11-19T00:00:00Z'),
          _Sale('USD', 2, 256, 256, 0, date: '2026-11-16T23:59:59Z'),
        ],
      );
      await tester.tap(find.byKey(const ValueKey('analytics-range')));
      await tester.pump(const Duration(milliseconds: 300));
      final edit = find.byIcon(Icons.edit_outlined);
      await tester.tap(
        edit.evaluate().isNotEmpty ? edit : find.byIcon(Icons.edit),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.at(0), '11/17/2026');
      await tester.enterText(fields.at(1), '11/18/2026');
      await tester.tap(find.text('OK'));
      await tester.pump(const Duration(milliseconds: 300));
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('analytics-revenue-JOD'))
                .evaluate()
                .isNotEmpty,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('analytics-sale-count')))
            .data,
        '3',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('analytics-revenue-JOD')))
            .data,
        'JOD 1.002',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('analytics-revenue-USD')))
            .data,
        'USD 10.25',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('analytics-saved-date-range')),
            )
            .data,
        '2026-11-17 - 2026-11-18',
      );
    },
  );

  for (final locale in ['en', 'ar']) {
    widgetCase(
      'saved date provenance and global malformed diagnostics are honest in $locale',
      (tester) async {
        await open(
          tester,
          AnalyticsScreen(calendarToday: DateTime(2026, 11, 18)),
          locale: locale,
          size: const Size(900, 760),
          sales: const [
            _Sale('JOD', 3, 1.001, 1.001, 0, date: '2026-11-18'),
            _Sale('USD', 2, 10.25, 10.25, 0, date: '2026-11-18 12:00:00'),
            _Sale('USD', 2, 128, 128, 0, date: '2026-02-30T12:00:00Z'),
            _Sale('USD', 2, 256, 256, 0, date: 'bad-date'),
          ],
        );
        final t = AppLocalizations(Locale(locale));
        expect(
          _visibleText(tester),
          contains(t.tr('recordedSavedDatesNotice')),
        );
        expect(
          _visibleText(tester),
          contains(t.tr('recordedNoZoneSuffix').replaceAll('{count}', '2')),
        );
        expect(
          _visibleText(tester),
          contains(
            t.tr('recordedUnassignedSavedDates').replaceAll('{count}', '2'),
          ),
        );
        expect(
          _visibleText(tester),
          contains(t.tr('recordedRevenueBySavedDate')),
        );
        expect(_visibleText(tester), contains('JOD 1.001'));
        expect(_visibleText(tester), contains('USD 10.25'));
        expect(
          find.byKey(const ValueKey('analytics-unavailable-JOD')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  widgetCase(
    'picker captures rollover and rollback without relabeling selected saved dates',
    (tester) async {
      final today = ValueNotifier<DateTime>(DateTime(2026, 11, 18));
      addTearDown(today.dispose);
      await open(
        tester,
        ValueListenableBuilder<DateTime>(
          valueListenable: today,
          builder: (_, value, __) => AnalyticsScreen(calendarToday: value),
        ),
        sales: const [
          _Sale('JOD', 3, 1.001, 1.001, 0, date: '2026-11-18T12:00:00'),
        ],
      );
      String rangeText() =>
          tester
              .widget<Text>(
                find.byKey(const ValueKey('analytics-saved-date-range')),
              )
              .data!;
      const selected = '2026-10-20 - 2026-11-18';
      expect(rangeText(), selected);
      today.value = DateTime(2026, 11, 19);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('analytics-range')));
      await tester.pump(const Duration(milliseconds: 300));
      var picker = tester.widget<DateRangePickerDialog>(
        find.byType(DateRangePickerDialog),
      );
      expect(picker.lastDate, DateTime(2026, 11, 19));
      expect(picker.initialDateRange!.end, DateTime(2026, 11, 18));
      Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop();
      await tester.pump(const Duration(milliseconds: 300));
      expect(rangeText(), selected);
      today.value = DateTime(2026, 11, 1);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('analytics-range')));
      await tester.pump(const Duration(milliseconds: 300));
      picker = tester.widget<DateRangePickerDialog>(
        find.byType(DateRangePickerDialog),
      );
      expect(picker.lastDate, DateTime(2026, 11, 1));
      expect(picker.initialDateRange!.start, DateTime(2026, 10, 20));
      expect(picker.initialDateRange!.end, DateTime(2026, 11, 1));
      Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop();
      await tester.pump(const Duration(milliseconds: 300));
      expect(rangeText(), selected);
      today.value = DateTime(2019, 12, 31);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('analytics-range')));
      await tester.pump(const Duration(milliseconds: 300));
      picker = tester.widget<DateRangePickerDialog>(
        find.byType(DateRangePickerDialog),
      );
      expect(picker.firstDate, DateTime(2019, 12, 31));
      expect(picker.lastDate, DateTime(2019, 12, 31));
      expect(picker.initialDateRange!.start, DateTime(2019, 12, 31));
      expect(picker.initialDateRange!.end, DateTime(2019, 12, 31));
      Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop();
      await tester.pump(const Duration(milliseconds: 300));
      expect(rangeText(), selected);
      expect(_visibleText(tester), contains('JOD 1.001'));
      expect(tester.takeException(), isNull);
    },
  );

  widgetCase(
    'picker completion after Analytics unmount does not reload or set state',
    (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);
      await open(
        tester,
        ValueListenableBuilder<bool>(
          valueListenable: alive,
          builder:
              (_, show, __) =>
                  show
                      ? AnalyticsScreen(calendarToday: DateTime(2026, 11, 18))
                      : const SizedBox(),
        ),
        sales: const [
          _Sale('JOD', 3, 1.001, 1.001, 0, date: '2026-11-18T12:00:00'),
        ],
      );
      await tester.tap(find.byKey(const ValueKey('analytics-range')));
      await tester.pump(const Duration(milliseconds: 300));
      alive.value = false;
      await tester.pump();
      final dialog = find.byType(DateRangePickerDialog);
      expect(dialog, findsOneWidget);
      Navigator.of(tester.element(dialog)).pop(
        DateTimeRange(
          start: DateTime(2026, 11, 17),
          end: DateTime(2026, 11, 18),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(AnalyticsScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
