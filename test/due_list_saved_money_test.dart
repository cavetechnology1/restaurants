// Actual Dues screen + real money/currency/order providers on disposable DB.
// Only impossible SQLite NaN fixtures override the order list, never money.
import 'dart:io';
import 'dart:async';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/currency_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/dues/due_list_screen.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';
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
  });
  final String code;
  final int? places;
  final double total, paid, due;
  String? get receipt => null;
  String get method => 'cash';
  bool get old => false;
  bool get archived => false;
  bool get otherUser => false;
}

class _DelayedPayment extends OrderService {
  final committed = Completer<void>();
  final release = Completer<void>();
  bool returned = false;
  int calls = 0;
  @override
  Future<int> recordDuePayment({
    required int orderId,
    required double amount,
    required String method,
    required int userId,
    String? operationId,
  }) async {
    calls++;
    final id = await super.recordDuePayment(
      orderId: orderId,
      amount: amount,
      method: method,
      userId: userId,
      operationId: operationId,
    );
    committed.complete();
    await release.future;
    returned = true;
    return id;
  }
}

class _RejectedPayment extends OrderService {
  final started = Completer<void>();
  final release = Completer<void>();
  bool returned = false;
  @override
  Future<int> recordDuePayment({
    required int orderId,
    required double amount,
    required String method,
    required int userId,
    String? operationId,
  }) async {
    started.complete();
    await release.future;
    returned = true;
    throw StateError('Synthetic concurrent balance change');
  }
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
  var containerDisposed = false;
  late List<Map<String, Object?>> saved;
  late List<int> ids;
  late UserSession actor, otherActor;
  late int launches, prints;
  setUp(() async {
    containerDisposed = false;
    root = await Directory.systemTemp.createTemp('saved-dues-money-');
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
    if (!containerDisposed) container.dispose();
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
    OrderService? service,
    bool assertUnchanged = true,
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
          'customer_name': 'Synthetic customer $i',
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
          if (service != null) orderServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith((_) => actor),
          if (corrupt) dueOrdersProvider.overrideWith((_) async => injected),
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
      await container.read(dueOrdersProvider.future);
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
          home: const DueListScreen(),
        ),
      ),
    );
    await _until(tester, () => find.byType(DataTable).evaluate().isNotEmpty);
    expect(find.byType(DueListScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      if (assertUnchanged) expect(await tester.runAsync(_rows), saved);
    });
  }

  testWidgets('saved due rows preserve JOD and tiny debt after settings edit', (
    tester,
  ) async {
    await open(tester, const [_Sale()]);
    expect(find.text('JOD 1.001'), findsOneWidget);
    expect(find.text('JOD 0.001'), findsWidgets);
    expect(find.textContaining('TODAY-JOD'), findsNothing);
  });
  testWidgets('mixed due currencies never become a base currency total', (
    tester,
  ) async {
    await open(tester, const [
      _Sale(),
      _Sale(code: 'USD', places: 2, total: 10, paid: 0, due: 10),
    ]);
    expect(find.text('JOD 0.001'), findsWidgets);
    expect(find.text('USD 10.00'), findsWidgets);
    expect(find.textContaining('10.001'), findsNothing);
  });
  testWidgets('missing precision collection input retains raw tiny debt', (
    tester,
  ) async {
    await open(tester, const [_Sale(places: null)]);
    await tester.tap(find.widgetWithText(FilledButton, 'Pay'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '0.001',
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });
  for (final places in <int?>[null, -1, 5, 2]) {
    testWidgets('unsafe saved precision $places remains raw and unaggregated', (
      tester,
    ) async {
      await open(tester, [_Sale(places: places)]);
      expect(find.text('JOD 0.001'), findsOneWidget);
      expect(find.byKey(const ValueKey('dues-total-JOD')), findsNothing);
      expect(
        find.byKey(const ValueKey('dues-unavailable-JOD')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('dues-incomplete-totals')),
        findsOneWidget,
      );
    });
  }
  testWidgets(
    'same currency with conflicting saved precision has no aggregate',
    (tester) async {
      await open(tester, const [
        _Sale(),
        _Sale(places: 2, total: 2, paid: 1, due: 1),
      ]);
      expect(find.byKey(const ValueKey('dues-total-JOD')), findsNothing);
      expect(find.text('JOD 0.001'), findsOneWidget);
      expect(find.text('JOD 1.00'), findsWidgets);
    },
  );
  testWidgets(
    'unknown code is kept while blank codes are never one invented unit',
    (tester) async {
      await open(tester, const [
        _Sale(code: 'ZZZ'),
        _Sale(code: ''),
        _Sale(code: '  '),
      ]);
      expect(find.text('ZZZ 0.001'), findsWidgets);
      expect(find.byKey(const ValueKey('dues-total-')), findsNothing);
      expect(find.byKey(const ValueKey('dues-total-  ')), findsNothing);
      expect(
        find.byKey(const ValueKey('dues-incomplete-totals')),
        findsOneWidget,
      );
    },
  );
  testWidgets('nonfinite recorded source is visible but never totalled', (
    tester,
  ) async {
    await open(tester, const [_Sale(total: double.nan)]);
    expect(find.text('JOD NaN'), findsOneWidget);
    expect(find.byKey(const ValueKey('dues-total-JOD')), findsNothing);
    expect(
      find.byKey(const ValueKey('dues-incomplete-totals')),
      findsOneWidget,
    );
  });
  testWidgets('exact compatible sums do not accumulate binary noise', (
    tester,
  ) async {
    await open(tester, const [
      _Sale(code: 'USD', places: 2, total: .1, paid: 0, due: .1),
      _Sale(code: 'USD', places: 2, total: .2, paid: 0, due: .2),
    ]);
    expect(
      tester.widget<LtrText>(find.byKey(const ValueKey('dues-total-USD'))).text,
      'USD 0.30',
    );
  });
  for (final language in ['en', 'ar']) {
    testWidgets('mixed dues layout is bounded and LTR in $language', (
      tester,
    ) async {
      await open(
        tester,
        const [
          _Sale(),
          _Sale(code: 'USD', places: 2, total: 10, paid: 0, due: 10),
        ],
        locale: language,
        size: const Size(900, 700),
        scale: 1.3,
      );
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widget<LtrText>(find.byKey(const ValueKey('dues-total-JOD')))
            .text,
        'JOD 0.001',
      );
    });
  }
  testWidgets(
    'screen removal while collection dialog awaits starts no payment',
    (tester) async {
      await open(tester, const [_Sale()]);
      await tester.tap(find.widgetWithText(FilledButton, 'Pay'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        await tester.runAsync(
          () => AppDatabase.instance.db.query('due_payments'),
        ),
        isEmpty,
      );
    },
  );
  testWidgets(
    'service canary: raw display does not repair missing-precision settlement',
    (tester) async {
      await open(tester, const [_Sale(places: null)]);
      await tester.runAsync(() async {
        // Existing service falls back to today's JOD precision2; .001 becomes
        // zero minor units and is rejected. This separate blocker is NOT fixed.
        await expectLater(
          container
              .read(orderServiceProvider)
              .recordDuePayment(
                orderId: ids.single,
                amount: .001,
                method: 'cash',
                userId: actor.id,
                operationId: 'synthetic-legacy-due',
              ),
          throwsArgumentError,
        );
        expect(await AppDatabase.instance.db.query('due_payments'), isEmpty);
      });
    },
  );
  for (final disposeScope in [false, true]) {
    testWidgets(
      'durable payment completes after screen removal, scope disposed=$disposeScope',
      (tester) async {
        final service = _DelayedPayment();
        await open(
          tester,
          const [_Sale(code: 'USD', places: 2, total: 10, paid: 0, due: 10)],
          service: service,
          assertUnchanged: false,
        );
        await tester.runAsync(() => container.read(orderListProvider.future));
        await tester.tap(find.widgetWithText(FilledButton, 'Pay'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Pay').last);
        await _until(tester, () => service.committed.isCompleted);
        await tester.pumpWidget(const SizedBox());
        if (disposeScope) {
          container.dispose();
          containerDisposed = true;
        }
        service.release.complete();
        await _until(tester, () => service.returned);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final rows = await _rows();
          expect(rows.single['paid_amount'], 10.0);
          expect(rows.single['due_amount'], 0.0);
          expect(
            (await AppDatabase.instance.db.query('due_payments')).length,
            1,
          );
          if (!disposeScope) {
            expect(await container.read(dueOrdersProvider.future), isEmpty);
            expect(
              (await container.read(orderListProvider.future)).single.dueAmount,
              0.0,
            );
          }
        });
      },
    );
  }
  for (final actorChange in [
    'signed-out',
    'different-user',
    'replacement-session',
  ]) {
    testWidgets('dialog cannot start payment after $actorChange', (
      tester,
    ) async {
      final service = _DelayedPayment();
      await open(tester, const [
        _Sale(code: 'USD', places: 2, total: 10, paid: 0, due: 10),
      ], service: service);
      await tester.tap(find.widgetWithText(FilledButton, 'Pay'));
      await tester.pumpAndSettle();
      container.read(currentUserProvider.notifier).state =
          actorChange == 'signed-out'
              ? null
              : actorChange == 'different-user'
              ? otherActor
              : UserSession(
                id: actor.id,
                username: actor.username,
                displayName: actor.displayName,
                role: actor.role,
              );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Pay').last);
      await tester.pumpAndSettle();
      expect(service.calls, 0);
      expect(tester.takeException(), isNull);
      expect(
        await tester.runAsync(
          () => AppDatabase.instance.db.query('due_payments'),
        ),
        isEmpty,
      );
    });
  }
  testWidgets(
    'rejected pending payment refreshes live caches after screen removal',
    (tester) async {
      final service = _RejectedPayment();
      await open(
        tester,
        const [_Sale(code: 'USD', places: 2, total: 10, paid: 0, due: 10)],
        service: service,
        assertUnchanged: false,
      );
      await tester.runAsync(() => container.read(orderListProvider.future));
      await tester.tap(find.widgetWithText(FilledButton, 'Pay'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Pay').last);
      await _until(tester, () => service.started.isCompleted);
      // Disposable fixture simulates the new balance that caused rejection.
      await tester.runAsync(
        () => AppDatabase.instance.db.update(
          'orders',
          {'paid_amount': 1.0, 'due_amount': 9.0},
          where: 'id=?',
          whereArgs: [ids.single],
        ),
      );
      await tester.pumpWidget(const SizedBox());
      service.release.complete();
      await _until(tester, () => service.returned);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        expect(
          (await container.read(dueOrdersProvider.future)).single.dueAmount,
          9.0,
        );
        expect(
          (await container.read(orderListProvider.future)).single.dueAmount,
          9.0,
        );
        expect(await AppDatabase.instance.db.query('due_payments'), isEmpty);
      });
    },
  );
}
