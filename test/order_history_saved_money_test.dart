// Actual History screen + real money/currency/order providers on disposable DB.
// Only impossible SQLite NaN fixtures override the paged receipt data.
import 'dart:io';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/currency_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/order_history_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/sales/order_history_screen.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';
import 'package:cave_restaurants/features/shared/table_scroll_view.dart';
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

class _Sale {
  const _Sale({
    this.code = 'JOD',
    this.places = 3,
    this.total = 1.001,
    this.paid = 1,
    this.due = .001,
    this.receipt,
    this.method = 'cash',
    this.old = false,
    this.archived = false,
    this.otherUser = false,
    this.customerId,
    this.snapshotName,
  });
  final int? customerId;
  final String? snapshotName;
  final String code;
  final int? places;
  final double total, paid, due;
  final String? receipt;
  final String method;
  final bool old, archived, otherUser;
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: 'bounded real widget/provider completion');
}

Future<void> _settleHistory(WidgetTester tester) async {
  await tester.pump();
  await _until(
    tester,
    () =>
        find.byKey(const ValueKey('history-saved-count')).evaluate().isNotEmpty,
  );
}

String _value(WidgetTester tester, String key) =>
    tester.widget<LtrText>(find.byKey(ValueKey(key))).text;
String _text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data!;
Future<List<Map<String, Object?>>> _rows() =>
    AppDatabase.instance.db.query('orders', orderBy: 'id');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const package = MethodChannel('dev.fluttercommunity.plus/package_info');
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  const printing = MethodChannel('net.nfet.printing');
  late Directory root;
  late PathProviderPlatform paths;
  late ProviderContainer container;
  late List<Map<String, Object?>> saved;
  late List<int> ids;
  late UserSession actor, otherActor;
  late int launches, prints;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('saved-history-money-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    Future<UserSession> user(String name) async {
      final id = await db.insert('users', {
        'username': name,
        'display_name': name,
        'role': 'cashier',
        'password_hash': 'synthetic-not-a-login',
        'is_active': 1,
      });
      return UserSession(
        id: id,
        username: name,
        displayName: name,
        role: 'cashier',
      );
    }

    actor = await user('synthetic-cashier-a');
    otherActor = await user('synthetic-cashier-b');
    await CurrencyService().upsert(
      const CurrencyEntity(
        code: 'JOD',
        name: 'Synthetic edited dinar',
        symbol: 'TODAY-JOD',
        rateToBase: 987,
        decimalPlaces: 2,
        symbolPosition: 'before',
      ),
    );
    launches = 0;
    prints = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      package,
      (_) async => {
        'appName': 'Synthetic History',
        'packageName': 'synthetic.history',
        'version': '1.0.0',
        'buildNumber': '1',
      },
    );
    messenger.setMockMethodCallHandler(launcher, (_) async {
      launches++;
      throw StateError('No URL launches allowed');
    });
    messenger.setMockMethodCallHandler(printing, (_) async {
      prints++;
      throw StateError('No printing allowed');
    });
  });
  tearDown(() async {
    expect(launches, 0);
    expect(prints, 0);
    container.dispose();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(package, null);
    messenger.setMockMethodCallHandler(launcher, null);
    messenger.setMockMethodCallHandler(printing, null);
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = paths;
    await root.delete(recursive: true);
  });

  Future<void> open(
    WidgetTester tester,
    List<_Sale> specs, {
    String locale = 'en',
    Size size = const Size(2400, 1200),
    double scale = 1,
  }) async {
    await tester.runAsync(() async {
      ids = [];
      final injected = <OrderEntity>[];
      final corrupt = specs.any(
        (s) => ![s.total, s.paid, s.due].every((v) => v.isFinite),
      );
      // Keep today's rows inside one captured local calendar day at midnight.
      final today = DateTime.now();
      for (var i = 0; i < specs.length; i++) {
        final s = specs[i];
        final receipt = s.receipt ?? 'SAVED-$i';
        final user = s.otherUser ? otherActor : actor;
        final date =
            DateTime(
              today.year,
              today.month,
              today.day - (s.old ? 5 : 0),
              12,
            ).subtract(Duration(minutes: i)).toUtc().toIso8601String();
        // Nonfinite values are injected only into the read-model seam. SQLite
        // NaN becomes NULL, so no invalid/real customer record is fabricated.
        final id = await AppDatabase.instance.db.insert('orders', {
          'receipt_number': receipt,
          'user_id': user.id,
          'customer_id': s.customerId,
          'customer_name':
              s.customerId == null ? 'Synthetic customer $i' : s.snapshotName,
          'subtotal': s.total.isFinite ? s.total : 0.0,
          'total_amount': s.total.isFinite ? s.total : 0.0,
          'paid_amount': s.paid.isFinite ? s.paid : 0.0,
          'due_amount': s.due.isFinite ? s.due : 0.0,
          'currency_code': s.code,
          'currency_decimal_places': s.places,
          'exchange_rate': 1.0,
          'status': s.due > 0 ? 'due' : 'completed',
          'payment_method': s.method,
          'created_at': date,
          'is_archived': s.archived ? 1 : 0,
        });
        ids.add(id);
        injected.add(
          OrderEntity(
            id: id,
            receiptNumber: receipt,
            userId: user.id,
            subtotal: s.total,
            discountAmount: 0,
            taxAmount: 0,
            totalAmount: s.total,
            paidAmount: s.paid,
            dueAmount: s.due,
            currencyCode: s.code,
            currencyDecimalPlaces: s.places,
            exchangeRate: 1,
            paymentMethod: s.method,
            status: 'completed',
            createdAt: date,
          ),
        );
      }
      container = ProviderContainer(
        overrides: [
          currentUserProvider.overrideWith((_) => actor),
          if (corrupt)
            orderHistoryProvider.overrideWith(
              (_, _) async => (
                overview: const OrderHistoryOverview(
                  count: 2,
                  methods: ['cash'],
                  currencies: [
                    (code: 'JOD', count: 1, total: null, due: null),
                    (code: 'USD', count: 1, total: '1.00', due: '0.00'),
                  ],
                ),
                page: 0,
                rows: [
                  for (final sale in injected)
                    (
                      order: sale,
                      customerLabel: 'Synthetic customer',
                      usedCurrentCustomerName: false,
                    ),
                ],
              ),
            ),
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
      await container.read(currencyListProvider.future);
      await container.read(shopProfileProvider.future);
      expect(
        container.read(shopProfileProvider).requireValue.baseCurrency,
        'USD',
      );
      // Positive canary: the unmodified real current formatter loses .001.
      expect(
        container.read(moneyFormatterProvider)(1.001, code: 'JOD'),
        'TODAY-JOD 1.00',
      );
      saved = await _rows();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(locale),
          supportedLocales: supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
          home: const OrderHistoryScreen(),
        ),
      ),
    );
    await _until(
      tester,
      () =>
          find
              .byKey(const ValueKey('history-saved-count'))
              .evaluate()
              .isNotEmpty,
    );
    expect(find.byType(OrderHistoryScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      expect(await tester.runAsync(_rows), saved);
    });
  }

  void unavailable(WidgetTester tester, String code) {
    expect(find.byKey(ValueKey('history-unavailable-$code')), findsOneWidget);
    expect(find.byKey(ValueKey('history-total-$code')), findsNothing);
    expect(find.byKey(ValueKey('history-due-$code')), findsNothing);
    expect(
      find.byKey(const ValueKey('history-incomplete-totals')),
      findsOneWidget,
    );
  }

  testWidgets(
    'saved JOD precision wins over real edited current currency, including tiny debt',
    (tester) async {
      await open(tester, const [_Sale()]);
      expect(_value(tester, 'history-row-total-${ids.single}'), 'JOD 1.001');
      expect(_value(tester, 'history-row-paid-${ids.single}'), 'JOD 1.000');
      expect(_value(tester, 'history-row-due-${ids.single}'), 'JOD 0.001');
      expect(_value(tester, 'history-total-JOD'), 'JOD 1.001');
      expect(_value(tester, 'history-due-JOD'), 'JOD 0.001');
      expect(_text(tester, 'history-saved-count'), 'Orders: 1');
      expect(find.textContaining('TODAY-JOD'), findsNothing);
    },
  );
  testWidgets(
    'mixed saved currencies get separate explicit totals/counts, never current-base sum',
    (tester) async {
      await open(tester, const [
        _Sale(),
        _Sale(code: 'USD', places: 2, total: 10.25, paid: 10.25, due: 0),
      ]);
      expect(_value(tester, 'history-total-JOD'), 'JOD 1.001');
      expect(_value(tester, 'history-total-USD'), 'USD 10.25');
      expect(_value(tester, 'history-due-USD'), 'USD 0.00');
      expect(_text(tester, 'history-saved-count'), 'Orders: 2');
      expect(_text(tester, 'history-group-JOD'), 'JOD · Orders: 1');
      expect(find.textContaining('11.25'), findsNothing);
    },
  );
  testWidgets('unknown nonblank saved code keeps its identity and precision', (
    tester,
  ) async {
    await open(tester, const [_Sale(code: 'ZZZ')]);
    expect(_value(tester, 'history-total-ZZZ'), 'ZZZ 1.001');
    expect(_value(tester, 'history-row-total-${ids.single}'), 'ZZZ 1.001');
  });
  testWidgets(
    'blank currency rows have counts but no shared unknown monetary unit',
    (tester) async {
      await open(tester, const [
        _Sale(code: '', total: 1, paid: 1, due: 0),
        _Sale(code: '  '),
      ]);
      expect(
        _text(tester, 'history-missing-currency-count'),
        contains('Orders: 2'),
      );
      expect(
        _value(tester, 'history-row-total-${ids.first}'),
        'Currency not recorded 1.000',
      );
      expect(
        find.byKey(const ValueKey('history-incomplete-totals')),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key as ValueKey<String>).value.startsWith('history-total-'),
        ),
        findsNothing,
      );
    },
  );
  for (final places in <int?>[null, -1, 5]) {
    testWidgets(
      'missing/invalid saved precision $places remains raw and unavailable',
      (tester) async {
        await open(tester, [
          _Sale(places: places, total: 1.00001, due: .00001),
        ]);
        unavailable(tester, 'JOD');
        expect(
          _value(tester, 'history-row-total-${ids.single}'),
          'JOD 1.00001',
        );
        expect(_value(tester, 'history-row-due-${ids.single}'), 'JOD 0.00001');
      },
    );
  }
  testWidgets('meaningful precision conflict never erases a tiny debt', (
    tester,
  ) async {
    await open(tester, const [_Sale(places: 2, total: 1, paid: 1, due: .001)]);
    unavailable(tester, 'JOD');
    expect(_value(tester, 'history-row-due-${ids.single}'), 'JOD 0.001');
  });
  testWidgets('different valid saved precisions prevent a false common total', (
    tester,
  ) async {
    await open(tester, const [
      _Sale(places: 2, total: 1.23, paid: 1.23, due: 0),
      _Sale(places: 3, total: 1.234, paid: 1.234, due: 0),
    ]);
    unavailable(tester, 'JOD');
    expect(_value(tester, 'history-row-total-${ids.first}'), 'JOD 1.23');
    expect(_value(tester, 'history-row-total-${ids.last}'), 'JOD 1.234');
  });
  for (final field in ['total', 'paid', 'due']) {
    for (final invalid in [
      double.nan,
      double.infinity,
      double.negativeInfinity,
    ]) {
      testWidgets(
        'nonfinite $field $invalid is explicit and cannot become complete zero owed',
        (tester) async {
          await open(tester, [
            _Sale(
              total: field == 'total' ? invalid : 1.001,
              paid: field == 'paid' ? invalid : 1,
              due: field == 'due' ? invalid : .001,
            ),
            const _Sale(code: 'USD', places: 2, total: 1, paid: 1, due: 0),
          ]);
          unavailable(tester, 'JOD');
          expect(
            _value(tester, 'history-row-$field-${ids.first}'),
            'JOD $invalid',
          );
          expect(_value(tester, 'history-due-USD'), 'USD 0.00');
          expect(_text(tester, 'history-saved-count'), 'Orders: 2');
        },
      );
    }
  }
  testWidgets(
    'unsafe magnitude and overflowing raw doubles are omitted, not repaired',
    (tester) async {
      await open(tester, const [
        _Sale(places: 2, total: 1e308, paid: 1e308, due: 0),
        _Sale(places: 2, total: 1e308, paid: 1e308, due: 0),
      ]);
      unavailable(tester, 'JOD');
      expect(_value(tester, 'history-row-total-${ids.first}'), 'JOD 1e+308');
    },
  );
  testWidgets(
    'ordinary binary addition yields exact recorded minor-unit totals',
    (tester) async {
      await open(tester, [
        _Sale(code: 'USD', places: 2, total: .1, paid: .1, due: 0),
        _Sale(code: 'USD', places: 2, total: .2, paid: .2, due: 0),
        _Sale(code: 'USD', places: 2, total: .1 + .2, paid: .3, due: 0),
      ]);
      expect(_value(tester, 'history-total-USD'), 'USD 0.60');
      expect(_value(tester, 'history-row-total-${ids.last}'), 'USD 0.30');
      expect(
        find.byKey(const ValueKey('history-incomplete-totals')),
        findsNothing,
      );
    },
  );
  testWidgets(
    'signed totals remain signed while negative due does not cancel another debt',
    (tester) async {
      await open(tester, const [
        _Sale(code: 'USD', places: 2, total: 1.23, paid: 1.13, due: .1),
        _Sale(code: 'USD', places: 2, total: -1.23, paid: -1.13, due: -.1),
      ]);
      expect(_value(tester, 'history-total-USD'), 'USD 0.00');
      expect(_value(tester, 'history-due-USD'), 'USD 0.10');
      expect(_value(tester, 'history-row-total-${ids.last}'), 'USD -1.23');
    },
  );
  testWidgets('exact saved codes are not silently trimmed or case-merged', (
    tester,
  ) async {
    await open(tester, const [
      _Sale(code: 'USD', places: 2, total: 1, paid: 1, due: 0),
      _Sale(code: 'usd', places: 2, total: 2, paid: 2, due: 0),
      _Sale(code: ' USD ', places: 2, total: 3, paid: 3, due: 0),
    ]);
    expect(_value(tester, 'history-total-USD'), 'USD 1.00');
    expect(_value(tester, 'history-total-usd'), 'usd 2.00');
    expect(_value(tester, 'history-total- USD '), ' USD  3.00');
    expect(_text(tester, 'history-saved-count'), 'Orders: 3');
  });
  testWidgets(
    'page-two invalid metadata affects whole filtered summary; search updates counts and validity',
    (tester) async {
      await open(tester, [
        for (var i = 0; i < 25; i++)
          _Sale(
            code: 'USD',
            places: 2,
            total: 1,
            paid: 1,
            due: 0,
            receipt: 'VALID-$i',
          ),
        const _Sale(
          code: 'USD',
          places: null,
          total: 1.00001,
          paid: 1,
          due: .00001,
          receipt: 'REVIEW-LAST',
        ),
      ]);
      unavailable(tester, 'USD');
      expect(_text(tester, 'history-saved-count'), 'Orders: 26');
      expect(find.text('REVIEW-LAST'), findsNothing);
      final t = AppLocalizations(const Locale('en'));
      await tester.tap(find.byTooltip(t.tr('nextPage')));
      await _settleHistory(tester);
      expect(find.text('REVIEW-LAST'), findsOneWidget);
      unavailable(tester, 'USD');
      expect(_text(tester, 'history-saved-count'), 'Orders: 26');
      await tester.enterText(find.byType(TextField), 'VALID-');
      await _settleHistory(tester);
      expect(_text(tester, 'history-saved-count'), 'Orders: 25');
      expect(_value(tester, 'history-total-USD'), 'USD 25.00');
      expect(
        find.byKey(const ValueKey('history-incomplete-totals')),
        findsNothing,
      );
      await tester.enterText(find.byType(TextField), '');
      await _settleHistory(tester);
      expect(_text(tester, 'history-saved-count'), 'Orders: 26');
      unavailable(tester, 'USD');
    },
  );
  testWidgets(
    'payment/date/archive filters retain the full filtered count and never invent empty zero',
    (tester) async {
      await open(tester, const [
        _Sale(code: 'USD', places: 2, total: 1, paid: 1, due: 0),
        _Sale(code: 'USD', places: 2, total: 2, paid: 2, due: 0),
        _Sale(
          code: 'USD',
          places: 2,
          total: 4,
          paid: 4,
          due: 0,
          method: 'card',
          old: true,
        ),
        _Sale(
          code: 'USD',
          places: 2,
          total: 8,
          paid: 8,
          due: 0,
          archived: true,
        ),
      ]);
      expect(_text(tester, 'history-saved-count'), 'Orders: 3');
      expect(_value(tester, 'history-total-USD'), 'USD 7.00');
      final t = AppLocalizations(const Locale('en'));
      await tester.tap(find.text(t.tr('today')));
      await _settleHistory(tester);
      expect(_text(tester, 'history-saved-count'), 'Orders: 2');
      expect(_value(tester, 'history-total-USD'), 'USD 3.00');
      await tester.tap(
        find.byWidgetPredicate((w) => w is DropdownButton<String>),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.tr('card')).last);
      await _settleHistory(tester);
      await tester.pumpAndSettle();
      expect(_text(tester, 'history-saved-count'), 'Orders: 0');
      expect(find.byKey(const ValueKey('history-total-USD')), findsNothing);
      await tester.tap(find.text(t.tr('anyTime')));
      await _settleHistory(tester);
      expect(_text(tester, 'history-saved-count'), 'Orders: 1');
      expect(_value(tester, 'history-total-USD'), 'USD 4.00');
      await tester.tap(
        find.byWidgetPredicate((w) => w is DropdownButton<String>),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.tr('allPaymentMethods')).last);
      await _settleHistory(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('history-saved-count'))
                .evaluate()
                .isNotEmpty &&
            _text(tester, 'history-saved-count') == 'Orders: 4',
      );
      expect(_value(tester, 'history-total-USD'), 'USD 15.00');
    },
  );
  testWidgets(
    'real cashier order provider keeps another cashier out of the summary',
    (tester) async {
      await open(tester, const [
        _Sale(code: 'USD', places: 2, total: 4, paid: 4, due: 0),
        _Sale(
          code: 'USD',
          places: 2,
          total: 100,
          paid: 100,
          due: 0,
          otherUser: true,
        ),
      ]);
      expect(_text(tester, 'history-saved-count'), 'Orders: 1');
      expect(_value(tester, 'history-total-USD'), 'USD 4.00');
      container.read(currentUserProvider.notifier).state = otherActor;
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('history-total-USD'))
                .evaluate()
                .isNotEmpty &&
            _value(tester, 'history-total-USD') == 'USD 100.00',
      );
      expect(_text(tester, 'history-saved-count'), 'Orders: 1');
    },
  );
  for (final locale in ['en', 'ar']) {
    testWidgets(
      '$locale many currency groups and notices scroll at narrow desktop/large text',
      (tester) async {
        await open(
          tester,
          [
            for (var i = 0; i < 30; i++)
              _Sale(code: 'X$i', places: 2, total: 1, paid: 1, due: 0),
            const _Sale(code: '', places: null),
          ],
          locale: locale,
          size: const Size(1000, 900),
          scale: 1.5,
        );
        final t = AppLocalizations(Locale(locale));
        expect(
          _text(tester, 'history-saved-count'),
          t.tr('historyOrderCount').replaceAll('{count}', '31'),
        );
        expect(
          find.byKey(const ValueKey('history-saved-count')).hitTestable(),
          findsOneWidget,
        );
        final summaryRect = tester.getRect(
          find.byKey(const ValueKey('history-saved-summary')),
        );
        expect(summaryRect.height, lessThanOrEqualTo(900 * .22 + .01));
        expect(
          tester.getSize(find.byType(TableScrollView)).height,
          greaterThan(80),
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('history-missing-currency-count')),
        );
        await tester.pump();
        expect(
          find
              .byKey(const ValueKey('history-missing-currency-count'))
              .hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'search accepts saved precision and raw total without losing legacy text matching',
    (tester) async {
      await open(tester, const [
        _Sale(),
        _Sale(code: 'ZZZ', places: null, total: 1.00001, paid: 1, due: .00001),
        _Sale(code: 'USD', places: 2, total: 9, paid: 9, due: 0),
      ]);
      await tester.enterText(find.byType(TextField), '1.001');
      await _settleHistory(tester);
      expect(_text(tester, 'history-saved-count'), 'Orders: 1');
      expect(_value(tester, 'history-row-total-${ids.first}'), 'JOD 1.001');
      await tester.enterText(find.byType(TextField), '1.00001');
      await _settleHistory(tester);
      expect(_text(tester, 'history-saved-count'), 'Orders: 1');
      expect(_value(tester, 'history-row-total-${ids[1]}'), 'ZZZ 1.00001');
      unavailable(tester, 'ZZZ');
      await tester.enterText(find.byType(TextField), '1.00');
      await _settleHistory(tester);
      expect(_text(tester, 'history-saved-count'), 'Orders: 2');
      await tester.enterText(find.byType(TextField), 'cash');
      await _settleHistory(tester);
      expect(_text(tester, 'history-saved-count'), 'Orders: 3');
      await tester.enterText(find.byType(TextField), 'Synthetic customer 1');
      await _settleHistory(tester);
      expect(_text(tester, 'history-saved-count'), 'Orders: 1');
    },
  );
  testWidgets('missing code with usable precision has honest non-raw notice', (
    tester,
  ) async {
    await open(tester, const [_Sale(code: '', total: 1, paid: 1, due: 0)]);
    expect(
      _value(tester, 'history-row-total-${ids.single}'),
      'Currency not recorded 1.000',
    );
    final notice =
        tester
            .widget<Tooltip>(
              find
                  .ancestor(
                    of: find.byKey(ValueKey('history-row-total-${ids.single}')),
                    matching: find.byType(Tooltip),
                  )
                  .first,
            )
            .message;
    expect(notice, 'Currency not recorded. Amounts use the saved precision.');
    expect(notice, isNot(contains('Raw')));
  });
  for (final locale in ['en', 'ar']) {
    testWidgets(
      '$locale history preserves snapshot names and clearly labels the current customer fallback without rewriting orders',
      (tester) async {
        final customer = await tester.runAsync(
          () => AppDatabase.instance.db.insert('customers', {
            'name': 'Renamed local customer',
          }),
        );
        await open(tester, [
          _Sale(customerId: customer),
          _Sale(customerId: customer, snapshotName: 'Name saved at sale'),
        ], locale: locale);
        await _until(
          tester,
          () => find.text('Renamed local customer').evaluate().isNotEmpty,
        );
        final before = await tester.runAsync(_rows);
        expect(
          _text(tester, 'history-customer-${ids[0]}'),
          'Renamed local customer',
        );
        expect(
          _text(tester, 'history-customer-${ids[1]}'),
          'Name saved at sale',
        );
        expect(
          find.text(
            AppLocalizations(Locale(locale)).tr('historyCustomerCurrentName'),
          ),
          findsOneWidget,
        );
        await tester.enterText(
          find.byType(TextField),
          'Renamed local customer',
        );
        await _settleHistory(tester);
        expect(
          find.byKey(ValueKey('history-customer-${ids[0]}')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('history-customer-${ids[1]}')),
          findsNothing,
        );
        await tester.runAsync(
          () => AppDatabase.instance.db.update(
            'customers',
            {'name': 'Current edited name'},
            where: 'id = ?',
            whereArgs: [customer],
          ),
        );
        container.invalidate(localCustomerDataProvider);
        await _settleHistory(tester);
        expect(
          find.byKey(ValueKey('history-customer-${ids[0]}')),
          findsNothing,
        );
        await tester.enterText(find.byType(TextField), '');
        await _until(
          tester,
          () => find.text('Current edited name').evaluate().isNotEmpty,
        );
        expect(
          _text(tester, 'history-customer-${ids[1]}'),
          'Name saved at sale',
        );
        expect(await tester.runAsync(_rows), before);
        expect(tester.takeException(), isNull);
      },
    );
    testWidgets(
      '$locale blank legacy customer name shows a stable reference and preserves financial history',
      (tester) async {
        final customer = await tester.runAsync(
          () => AppDatabase.instance.db.insert('customers', {'name': '   '}),
        );
        await open(tester, [_Sale(customerId: customer)], locale: locale);
        final before = await tester.runAsync(_rows);
        expect(
          _text(tester, 'history-customer-${ids.single}'),
          AppLocalizations(
            Locale(locale),
          ).tr('historyCustomerReference').replaceAll('{id}', '$customer'),
        );
        expect(
          find.text(
            AppLocalizations(Locale(locale)).tr('historyCustomerCurrentName'),
          ),
          findsNothing,
        );
        expect(await tester.runAsync(_rows), before);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
