import 'package:cave_restaurants/core/utils/saved_calendar_date.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/currency_service.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/reports_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/reports/expenses_screen.dart';
import 'package:cave_restaurants/features/reports/profit_screen.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Http extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(this);
}

class _Client extends Fake implements HttpClient {
  _Client(this.owner);
  final _Http owner;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    owner.calls++;
    throw const SocketException('synthetic no-network guard');
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    owner.calls++;
    throw const SocketException('synthetic no-network guard');
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 200 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: 'bounded real SQLite/UI outcome');
}

String _text(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
    .join('\n');

// These gates delay delivery/commit of real SQLite-backed operations. They
// never fabricate financial results or bypass the production replay contract.
class _Expenses extends ExpenseService {
  Completer<void>? unitGate, saveGate;
  bool unitReady = false, throwAfterCommit = false, holdLists = false;
  int saves = 0, finished = 0;
  final lists = <Completer<void>>[];
  final listReady = <int>{}, listErrors = <int>{};
  final ids = <String?>[];
  @override
  Future<ExpenseUnit?> captureExpenseUnit() async {
    final result = await super.captureExpenseUnit();
    unitReady = true;
    await unitGate?.future;
    return result;
  }

  @override
  Future<RecordedExpenseDates> listRecordedDates(SavedDateRange range) async {
    final index = lists.length, gate = Completer<void>();
    lists.add(gate);
    final result = await super.listRecordedDates(range);
    listReady.add(index);
    if (holdLists) await gate.future;
    if (listErrors.contains(index)) throw StateError('synthetic list failure');
    return result;
  }

  @override
  Future<int> save({
    int? id,
    required DateTime date,
    required String category,
    required double amount,
    String note = '',
    String? branchId,
    bool recurring = false,
    String? currencyCode,
    int? currencyDecimalPlaces,
    String? creationId,
    bool? dateChanged,
  }) async {
    saves++;
    ids.add(creationId);
    try {
      await saveGate?.future;
      final result = await super.save(
        id: id,
        date: date,
        category: category,
        amount: amount,
        note: note,
        branchId: branchId,
        recurring: recurring,
        currencyCode: currencyCode,
        currencyDecimalPlaces: currencyDecimalPlaces,
        creationId: creationId,
        dateChanged: dateChanged,
      );
      if (throwAfterCommit) {
        throwAfterCommit = false;
        throw StateError('synthetic acknowledgement loss');
      }
      return result;
    } finally {
      finished++;
    }
  }
}

class _Reports extends ReportsService {
  bool hold = true;
  final gates = <Completer<void>>[];
  final ready = <int>{}, errors = <int>{};
  @override
  Future<RecordedProfitDates> recordedSavedDateProfit(
    SavedDateRange? range,
  ) async {
    final index = gates.length, gate = Completer<void>();
    gates.add(gate);
    final result = await super.recordedSavedDateProfit(range);
    ready.add(index);
    if (hold) await gate.future;
    if (errors.contains(index)) throw StateError('synthetic report failure');
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const package = MethodChannel('dev.fluttercommunity.plus/package_info');
  const printing = MethodChannel('net.nfet.printing');
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  late Directory temp;
  late PathProviderPlatform oldPaths;
  late HttpOverrides? oldHttp;
  late _Http guard;
  ProviderContainer? container;
  int prints = 0, launches = 0, currentFormats = 0;
  Map<String, List<Map<String, Object?>>>? baseline;
  Set<String> permittedWrites = {};
  Future<Map<String, List<Map<String, Object?>>>> snapshot() async {
    final db = AppDatabase.instance.db;
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
    );
    return {
      for (final table in tables)
        table['name']! as String: await db.query(table['name']! as String),
    };
  }

  setUp(() async {
    baseline = null;
    permittedWrites = {};
    currentFormats = 0;
    temp = await Directory.systemTemp.createTemp('recorded-report-ui-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(temp.path);
    oldHttp = HttpOverrides.current;
    guard = _Http();
    HttpOverrides.global = guard;
    await expectLater(
      HttpClient().getUrl(Uri.https('canary.example.test')),
      throwsA(isA<SocketException>()),
    );
    expect(guard.calls, 1);
    guard.calls = 0;
    FlutterSecureStorage.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      package,
      (_) async => {
        'appName': 'Synthetic',
        'packageName': 'synthetic.reports',
        'version': '1',
        'buildNumber': '1',
      },
    );
    messenger.setMockMethodCallHandler(printing, (_) async {
      prints++;
      throw StateError('synthetic printing guard');
    });
    messenger.setMockMethodCallHandler(launcher, (_) async {
      launches++;
      throw StateError('synthetic launcher guard');
    });
    await expectLater(
      printing.invokeMethod<void>('canary'),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      launcher.invokeMethod<void>('canary'),
      throwsA(isA<PlatformException>()),
    );
    expect(prints, 1);
    expect(launches, 1);
    prints = launches = 0;
    await AppDatabase.instance.init();
    await CurrencyService().upsert(
      const CurrencyEntity(
        code: 'JOD',
        name: 'Edited dinar',
        symbol: 'TODAY',
        rateToBase: 987,
        decimalPlaces: 2,
        symbolPosition: 'before',
      ),
    );
  });
  tearDown(() async {
    container?.dispose();
    container = null;
    expect(guard.calls, 0);
    expect(prints, 0);
    expect(launches, 0);
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = oldPaths;
    HttpOverrides.global = oldHttp;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [package, printing, launcher]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    await temp.delete(recursive: true);
  });
  Future<void> open(
    WidgetTester tester,
    Widget screen, {
    String locale = 'en',
    ExpenseService? expenses,
    ReportsService? reports,
    bool settle = true,
    Size size = const Size(1280, 900),
    double scale = 1,
    Set<String> writable = const {},
  }) async {
    baseline = await tester.runAsync(snapshot);
    permittedWrites = writable;
    container = ProviderContainer(
      overrides: [
        if (expenses != null)
          recordedExpensesServiceProvider.overrideWithValue(expenses),
        if (reports != null)
          recordedProfitServiceProvider.overrideWithValue(reports),
        moneyFormatterProvider.overrideWith(
          (_) => (amount, {code}) {
            currentFormats++;
            throw StateError(
              'current formatter is forbidden for recorded reports',
            );
          },
        ),
        currentUserProvider.overrideWith(
          (_) => const UserSession(
            id: 1,
            username: 'synthetic',
            displayName: 'Synthetic owner',
            role: 'owner',
          ),
        ),
        cloudSyncEnabledProvider.overrideWith((_) async => false),
        isOnlineProvider.overrideWith((_) => Stream.value(false)),
        restaurantModeProvider.overrideWith((_) async => false),
        showPremiumFeaturesProvider.overrideWith((_) async => false),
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
    expect(
      () => container!.read(moneyFormatterProvider)(.001),
      throwsStateError,
    );
    expect(currentFormats, 1);
    currentFormats = 0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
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
          home: screen,
        ),
      ),
    );
    if (settle) {
      await _until(
        tester,
        () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );
    }
  }

  void uiCase(String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox());
        container?.dispose();
        container = null;
        await tester.pump();
        await tester.runAsync(
          () =>
              AppDatabase.instance.db.rawQuery('SELECT COUNT(*) FROM expenses'),
        );
        if (baseline != null) {
          final after = (await tester.runAsync(snapshot))!;
          expect(after.keys.toSet(), baseline!.keys.toSet());
          for (final table in baseline!.keys) {
            if (!permittedWrites.contains(table)) {
              expect(
                after[table],
                baseline![table],
                reason: 'unchanged table $table',
              );
            }
          }
        }
        expect(currentFormats, 0);
        expect(guard.calls, 0);
        expect(prints, 0);
        expect(launches, 0);
      }
    });
  }

  uiCase('recorded expense UI keeps JOD smallest unit separate from USD', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final service = ExpenseService();
      await service.save(
        date: DateTime.now(),
        category: 'rent',
        amount: .001,
        currencyCode: 'JOD',
        currencyDecimalPlaces: 3,
      );
      await service.save(
        date: DateTime.now(),
        category: 'utilities',
        amount: 10.25,
        currencyCode: 'USD',
        currencyDecimalPlaces: 2,
      );
    });
    await open(tester, const ExpensesScreen());
    expect(_text(tester), contains('JOD 0.001'));
    expect(_text(tester), contains('USD 10.25'));
    expect(_text(tester), isNot(contains('TODAY')));
    expect(tester.takeException(), isNull);
  });
  uiCase('legacy expense UI never labels raw money with current currency', (
    tester,
  ) async {
    await tester.runAsync(
      () => ExpenseService().save(
        date: DateTime.now(),
        category: 'rent',
        amount: 1.001,
      ),
    );
    await open(tester, const ExpensesScreen());
    expect(_text(tester), contains('1.001'));
    expect(_text(tester), contains('Currency not recorded'));
    expect(tester.takeException(), isNull);
  });
  uiCase(
    'profit UI separates recorded sale units and marks historical cost unknown',
    (tester) async {
      await tester.runAsync(() async {
        final db = AppDatabase.instance.db;
        for (final row in [('JOD', 3, 1.001), ('USD', 2, 10.25)]) {
          final product = await db.insert('products', {
            'name': 'Synthetic ${row.$1}',
            'sku': 'REPORT-${row.$1}',
            'barcode': '',
            'sell_price': row.$3,
            'currency_code': row.$1,
            'cost_price': 0,
          });
          final id = await db.insert('orders', {
            'receipt_number': 'SYNTHETIC-${row.$1}',
            'user_id': 1,
            'subtotal': row.$3,
            'total_amount': row.$3,
            'paid_amount': row.$3,
            'due_amount': 0,
            'currency_code': row.$1,
            'currency_decimal_places': row.$2,
            'status': 'completed',
            'payment_method': 'cash',
            'created_at': DateTime.now().toUtc().toIso8601String(),
          });
          await db.insert('order_items', {
            'order_id': id,
            'product_id': product,
            'product_name': 'Synthetic ${row.$1}',
            'qty': 1,
            'unit_price': row.$3,
            'line_total': row.$3,
            'unit_cost': .5,
          });
        }
      });
      await open(tester, const ProfitScreen());
      expect(_text(tester), contains('JOD 1.001'));
      expect(_text(tester), contains('USD 10.25'));
      expect(_text(tester), contains('Historical cost unavailable'));
      expect(tester.takeException(), isNull);
    },
  );
  Future<void> newDialog(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('expense-add')));
    await tester.pump();
    await _until(
      tester,
      () =>
          find.byKey(const ValueKey('expense-unit-loading')).evaluate().isEmpty,
    );
  }

  Future<void> finishSave(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('expense-save')));
    await _until(
      tester,
      () =>
          find.byType(AlertDialog).evaluate().isEmpty &&
          find.byKey(const ValueKey('expenses-loading')).evaluate().isEmpty,
    );
  }

  Future<void> configureJod(WidgetTester tester) async {
    await tester.runAsync(() async {
      await AppDatabase.instance.db.update('shop_profile', {
        'base_currency': 'JOD',
      }, where: 'id=1');
      await AppDatabase.instance.db.update(
        'currencies',
        {'decimal_places': 3},
        where: 'code=?',
        whereArgs: ['JOD'],
      );
    });
  }

  uiCase(
    'new form waits for atomic unit and freezes it across settings changes',
    (tester) async {
      await configureJod(tester);
      final service = _Expenses()..unitGate = Completer<void>();
      await open(
        tester,
        const ExpensesScreen(),
        expenses: service,
        writable: {'expenses', 'app_settings', 'shop_profile', 'currencies'},
      );
      await tester.tap(find.byKey(const ValueKey('expense-add')));
      await tester.pump();
      await _until(tester, () => service.unitReady);
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('expense-amount-input')),
            )
            .enabled,
        isFalse,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('expense-save')))
            .onPressed,
        isNull,
      );
      await tester.runAsync(() async {
        await AppDatabase.instance.db.update('shop_profile', {
          'base_currency': 'USD',
        }, where: 'id=1');
        await AppDatabase.instance.db.update(
          'currencies',
          {'decimal_places': 2},
          where: 'code=?',
          whereArgs: ['JOD'],
        );
      });
      service.unitGate!.complete();
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('expense-entry-unit'))
                .evaluate()
                .isNotEmpty,
      );
      expect(
        _text(tester),
        contains('Expense currency: JOD (3 decimal places)'),
      );
      await tester.enterText(
        find.byKey(const ValueKey('expense-amount-input')),
        '.001',
      );
      await finishSave(tester);
      final rows = await tester.runAsync(
        () => AppDatabase.instance.db.query('expenses'),
      );
      expect(rows, hasLength(1));
      expect(rows!.single['amount'], .001);
      expect(rows.single['currency_code'], 'JOD');
      expect(rows.single['currency_decimal_places'], 3);
      expect(_text(tester), contains('JOD 0.001'));
    },
  );
  uiCase('missing new unit disables input and cancel makes no expense', (
    tester,
  ) async {
    await tester.runAsync(
      () => AppDatabase.instance.db.update('shop_profile', {
        'base_currency': 'UNKNOWN',
      }, where: 'id=1'),
    );
    await open(tester, const ExpensesScreen());
    await newDialog(tester);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('expense-amount-input')))
          .enabled,
      isFalse,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('expense-save')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const ValueKey('expense-cancel')));
    await tester.pump();
    await _until(
      tester,
      () => find.byKey(const ValueKey('expenses-loading')).evaluate().isEmpty,
    );
    expect(
      await tester.runAsync(() => AppDatabase.instance.db.query('expenses')),
      isEmpty,
    );
  });
  uiCase('cancel before save makes no row or durable create receipt', (
    tester,
  ) async {
    await open(tester, const ExpensesScreen());
    await newDialog(tester);
    await tester.enterText(
      find.byKey(const ValueKey('expense-amount-input')),
      '7.25',
    );
    await tester.tap(find.byKey(const ValueKey('expense-cancel')));
    await tester.pump();
    await _until(
      tester,
      () => find.byKey(const ValueKey('expenses-loading')).evaluate().isEmpty,
    );
    expect(
      await tester.runAsync(() => AppDatabase.instance.db.query('expenses')),
      isEmpty,
    );
  });
  uiCase(
    'double save dispatches once and detached commit keeps frozen intent',
    (tester) async {
      await configureJod(tester);
      final service = _Expenses()..saveGate = Completer<void>();
      await open(
        tester,
        const ExpensesScreen(),
        expenses: service,
        writable: {'expenses', 'app_settings'},
      );
      await newDialog(tester);
      await tester.enterText(
        find.byKey(const ValueKey('expense-amount-input')),
        '.001',
      );
      await tester.enterText(
        find.byKey(const ValueKey('expense-note-input')),
        'Frozen note',
      );
      final save =
          tester
              .widget<FilledButton>(find.byKey(const ValueKey('expense-save')))
              .onPressed!;
      save();
      save();
      await tester.pump();
      expect(service.saves, 1);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('expense-note-input')))
            .enabled,
        isFalse,
      );
      expect(
        _text(tester),
        contains('Saving may finish after this dialog closes'),
      );
      await tester.pumpWidget(const SizedBox());
      container!.dispose();
      container = null;
      service.saveGate!.complete();
      await _until(tester, () => service.finished == 1);
      final rows =
          (await tester.runAsync(
            () => AppDatabase.instance.db.query('expenses'),
          ))!;
      expect(rows, hasLength(1));
      expect(rows.single['amount'], .001);
      expect(rows.single['note'], 'Frozen note');
      expect(rows.single['currency_code'], 'JOD');
      expect(rows.single['currency_decimal_places'], 3);
      final receipts =
          (await tester.runAsync(
            () => AppDatabase.instance.db.query(
              'app_settings',
              where: 'key LIKE ?',
              whereArgs: ['expense_creation_receipt_v1_%'],
            ),
          ))!;
      expect(receipts, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );
  uiCase(
    'uncertain create retries identical intent without duplicate or overwrite',
    (tester) async {
      final service = _Expenses()..throwAfterCommit = true;
      await open(
        tester,
        const ExpensesScreen(),
        expenses: service,
        writable: {'expenses', 'app_settings'},
      );
      await newDialog(tester);
      await tester.enterText(
        find.byKey(const ValueKey('expense-amount-input')),
        '5.25',
      );
      await tester.enterText(
        find.byKey(const ValueKey('expense-note-input')),
        'First note',
      );
      await tester.tap(find.byKey(const ValueKey('expense-save')));
      await _until(
        tester,
        () =>
            find
                .byKey(const ValueKey('expense-save-error'))
                .evaluate()
                .isNotEmpty,
      );
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('expense-amount-input')),
            )
            .enabled,
        isFalse,
      );
      await tester.runAsync(
        () =>
            AppDatabase.instance.db.update('expenses', {'note': 'Later edit'}),
      );
      await finishSave(tester);
      expect(service.saves, 2);
      expect(service.ids[0], service.ids[1]);
      expect(service.ids[0], isNotNull);
      final rows =
          (await tester.runAsync(
            () => AppDatabase.instance.db.query('expenses'),
          ))!;
      expect(rows, hasLength(1));
      expect(rows.single['amount'], 5.25);
      expect(rows.single['note'], 'Later edit');
    },
  );
  uiCase('deleted uncertain create cannot be resurrected by same form retry', (
    tester,
  ) async {
    final service = _Expenses()..throwAfterCommit = true;
    await open(
      tester,
      const ExpensesScreen(),
      expenses: service,
      writable: {'expenses', 'app_settings'},
    );
    await newDialog(tester);
    await tester.enterText(
      find.byKey(const ValueKey('expense-amount-input')),
      '5.25',
    );
    await tester.tap(find.byKey(const ValueKey('expense-save')));
    await _until(tester, () => service.finished == 1);
    await tester.runAsync(() => AppDatabase.instance.db.delete('expenses'));
    await tester.tap(find.byKey(const ValueKey('expense-save')));
    await _until(tester, () => service.finished == 2);
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('expense-save')))
          .onPressed,
      isNull,
    );
    expect(
      await tester.runAsync(() => AppDatabase.instance.db.query('expenses')),
      isEmpty,
    );
  });
  for (final known in [false, true]) {
    uiCase(
      'ordinary ${known ? 'known' : 'unknown'} expense edit preserves saved unit',
      (tester) async {
        final id =
            (await tester.runAsync(
              () => ExpenseService().save(
                date: DateTime.now(),
                category: 'rent',
                amount: 1.001,
                currencyCode: known ? 'JOD' : null,
                currencyDecimalPlaces: known ? 3 : null,
              ),
            ))!;
        await open(tester, const ExpensesScreen(), writable: {'expenses'});
        await tester.tap(find.byKey(ValueKey('expense-edit-$id')));
        await tester.pump();
        expect(
          _text(tester),
          contains(known ? 'JOD 1.001' : '1.001 · Currency not recorded'),
        );
        await tester.enterText(
          find.byKey(const ValueKey('expense-note-input')),
          'Edited note',
        );
        await finishSave(tester);
        final row =
            (await tester.runAsync(
              () => AppDatabase.instance.db.query(
                'expenses',
                where: 'id=?',
                whereArgs: [id],
              ),
            ))!.single;
        expect(row['amount'], 1.001);
        expect(row['currency_code'], known ? 'JOD' : null);
        expect(row['currency_decimal_places'], known ? 3 : null);
        expect(row['note'], 'Edited note');
      },
    );
  }
  uiCase(
    'delete confirmation uses recorded unit and cancellation preserves row',
    (tester) async {
      final id =
          (await tester.runAsync(
            () => ExpenseService().save(
              date: DateTime.now(),
              category: 'rent',
              amount: .001,
              currencyCode: 'JOD',
              currencyDecimalPlaces: 3,
            ),
          ))!;
      await open(tester, const ExpensesScreen());
      await tester.tap(find.byKey(ValueKey('expense-delete-$id')));
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('JOD 0.001'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Cancel'),
        ),
      );
      await tester.pump();
      expect(
        (await tester.runAsync(
          () => AppDatabase.instance.db.query('expenses'),
        ))!,
        hasLength(1),
      );
    },
  );
  uiCase('expense latest period wins and latest error hides prior totals', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.runAsync(() async {
      await ExpenseService().save(
        date: now,
        category: 'rent',
        amount: 7.25,
        currencyCode: 'USD',
        currencyDecimalPlaces: 2,
      );
      await ExpenseService().save(
        date: DateTime(now.year, now.month - 1, 15),
        category: 'rent',
        amount: 8.25,
        currencyCode: 'USD',
        currencyDecimalPlaces: 2,
      );
    });
    final service = _Expenses()..holdLists = true;
    await open(
      tester,
      const ExpensesScreen(),
      expenses: service,
      settle: false,
    );
    await _until(tester, () => service.listReady.contains(0));
    await tester.tap(find.byKey(const ValueKey('expenses-period-lastMonth')));
    await _until(tester, () => service.listReady.contains(1));
    service.lists[1].complete();
    await _until(tester, () => _text(tester).contains('USD 8.25'));
    service.lists[0].complete();
    await tester.pump();
    expect(_text(tester), isNot(contains('USD 7.25')));
    service.listErrors.add(2);
    await tester.tap(find.byKey(const ValueKey('expense-refresh')));
    await _until(tester, () => service.listReady.contains(2));
    service.lists[2].complete();
    await _until(
      tester,
      () => find.byKey(const ValueKey('expenses-error')).evaluate().isNotEmpty,
    );
    expect(_text(tester), isNot(contains('USD 8.25')));
  });
  uiCase(
    'profit latest period error wins and stale completion cannot restore it',
    (tester) async {
      final service = _Reports();
      await open(tester, const ProfitScreen(), reports: service, settle: false);
      await _until(tester, () => service.ready.contains(0));
      service.errors.add(1);
      await tester.tap(find.byKey(const ValueKey('profit-period-today')));
      await _until(tester, () => service.ready.contains(1));
      service.gates[1].complete();
      await _until(
        tester,
        () => find.byKey(const ValueKey('profit-error')).evaluate().isNotEmpty,
      );
      service.gates[0].complete();
      await tester.pump();
      expect(find.byKey(const ValueKey('profit-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('profit-counts')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('profit-retry')));
      await _until(tester, () => service.ready.contains(2));
      service.gates[2].complete();
      await _until(
        tester,
        () => find.byKey(const ValueKey('profit-counts')).evaluate().isNotEmpty,
      );
      expect(find.byKey(const ValueKey('profit-error')), findsNothing);
    },
  );
  uiCase('detached profit result does not read disposed scope', (tester) async {
    final service = _Reports();
    await open(tester, const ProfitScreen(), reports: service, settle: false);
    await _until(tester, () => service.ready.contains(0));
    await tester.pumpWidget(const SizedBox());
    container!.dispose();
    container = null;
    service.gates[0].complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
  for (final locale in ['en', 'ar']) {
    uiCase(
      'recorded expenses $locale narrow large text retains exact unit without overflow',
      (tester) async {
        await tester.runAsync(
          () => ExpenseService().save(
            date: DateTime.now(),
            category: 'rent',
            amount: .001,
            currencyCode: 'JOD',
            currencyDecimalPlaces: 3,
          ),
        );
        await open(
          tester,
          const ExpensesScreen(),
          locale: locale,
          size: const Size(640, 900),
          scale: 2,
        );
        expect(_text(tester), contains('JOD 0.001'));
        expect(tester.takeException(), isNull);
      },
    );
    uiCase(
      'recorded profit $locale narrow large text has all-local scope without overflow',
      (tester) async {
        await open(
          tester,
          const ProfitScreen(),
          locale: locale,
          size: const Size(640, 900),
          scale: 2,
        );
        expect(
          find.byKey(const ValueKey('profit-local-scope')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
  uiCase('repeated Add opens one form and precision rejection writes nothing', (
    tester,
  ) async {
    await open(tester, const ExpensesScreen());
    final add =
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('expense-add')))
            .onPressed!;
    add();
    add();
    await tester.pump();
    await _until(
      tester,
      () =>
          find
              .byKey(const ValueKey('expense-entry-unit'))
              .evaluate()
              .isNotEmpty,
    );
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('expense-amount-input')),
      '.001',
    );
    await tester.tap(find.byKey(const ValueKey('expense-save')));
    await tester.pump();
    expect(find.byKey(const ValueKey('expense-save-error')), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('expense-amount-input')))
          .enabled,
      isTrue,
    );
    expect(
      await tester.runAsync(() => AppDatabase.instance.db.query('expenses')),
      isEmpty,
    );
    await tester.tap(find.byKey(const ValueKey('expense-cancel')));
    await tester.pump();
    await _until(
      tester,
      () => find.byKey(const ValueKey('expenses-loading')).evaluate().isEmpty,
    );
  });
  uiCase('local session change blocks a form not yet submitted', (
    tester,
  ) async {
    await open(tester, const ExpensesScreen());
    await newDialog(tester);
    await tester.enterText(
      find.byKey(const ValueKey('expense-amount-input')),
      '5.25',
    );
    container!.read(currentUserProvider.notifier).state = const UserSession(
      id: 2,
      username: 'other',
      displayName: 'Other owner',
      role: 'owner',
    );
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('expense-save')))
          .onPressed,
      isNull,
    );
    expect(_text(tester), contains('The local session changed'));
    expect(
      await tester.runAsync(() => AppDatabase.instance.db.query('expenses')),
      isEmpty,
    );
  });
  uiCase('confirmed recorded expense deletion removes only that row', (
    tester,
  ) async {
    final id =
        (await tester.runAsync(
          () => ExpenseService().save(
            date: DateTime.now(),
            category: 'rent',
            amount: .001,
            currencyCode: 'JOD',
            currencyDecimalPlaces: 3,
          ),
        ))!;
    await open(tester, const ExpensesScreen(), writable: {'expenses'});
    await tester.tap(find.byKey(ValueKey('expense-delete-$id')));
    await tester.pump();
    final button = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(FilledButton),
    );
    await tester.tap(button);
    await tester.pump();
    await _until(
      tester,
      () =>
          find.byType(AlertDialog).evaluate().isEmpty &&
          find.byKey(const ValueKey('expenses-loading')).evaluate().isEmpty,
    );
    expect(
      await tester.runAsync(() => AppDatabase.instance.db.query('expenses')),
      isEmpty,
    );
  });
  uiCase('automatic monthly copy keeps original JOD precision in actual UI', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.runAsync(
      () => ExpenseService().save(
        date: DateTime(now.year, now.month - 1, 1),
        category: 'rent',
        amount: 1.001,
        currencyCode: 'JOD',
        currencyDecimalPlaces: 3,
        recurring: true,
      ),
    );
    await open(tester, const ExpensesScreen(), writable: {'expenses'});
    expect(_text(tester), contains('JOD 1.001'));
    final rows =
        (await tester.runAsync(
          () => AppDatabase.instance.db.query('expenses'),
        ))!;
    expect(rows, hasLength(2));
    final copy = rows.singleWhere((r) => r['recurring_of'] != null);
    expect(copy['amount'], 1.001);
    expect(copy['currency_code'], 'JOD');
    expect(copy['currency_decimal_places'], 3);
    await tester.tap(find.byKey(const ValueKey('expense-refresh')));
    await _until(
      tester,
      () => find.byKey(const ValueKey('expenses-loading')).evaluate().isEmpty,
    );
    expect(
      (await tester.runAsync(() => AppDatabase.instance.db.query('expenses')))!,
      hasLength(2),
    );
  });
  for (final unknown in [false, true]) {
    uiCase(
      'all-local profit includes other branch expenses with ${unknown ? 'unknown' : 'qualified'} net provenance',
      (tester) async {
        await tester.runAsync(() async {
          final db = AppDatabase.instance.db;
          await ThisBranch.save(
            const ShopBranch(id: 'a', nameEn: 'This branch'),
          );
          final product = await db.insert('products', {
            'name': 'Estimated JOD product',
            'sku': 'ESTIMATE-JOD',
            'barcode': '',
            'sell_price': 1.001,
            'cost_price': .5,
            'currency_code': 'JOD',
          });
          final order = await db.insert('orders', {
            'receipt_number': 'ESTIMATE-1',
            'user_id': 1,
            'subtotal': 1.001,
            'total_amount': 1.001,
            'paid_amount': 1.001,
            'due_amount': 0,
            'currency_code': 'JOD',
            'currency_decimal_places': 3,
            'status': 'completed',
            'payment_method': 'cash',
            'created_at': DateTime.now().toUtc().toIso8601String(),
          });
          await db.insert('order_items', {
            'order_id': order,
            'product_id': product,
            'product_name': 'Estimated JOD product',
            'qty': 1,
            'unit_price': 1.001,
            'line_total': 1.001,
            'unit_cost': 0,
          });
          await ExpenseService().save(
            date: DateTime.now(),
            category: 'rent',
            amount: .001,
            branchId: 'b',
            currencyCode: 'JOD',
            currencyDecimalPlaces: 3,
          );
          await ExpenseService().save(
            date: DateTime.now(),
            category: 'utilities',
            amount: .002,
            currencyCode: 'JOD',
            currencyDecimalPlaces: 3,
          );
          await ExpenseService().save(
            date: DateTime.now(),
            category: 'rent',
            amount: 10.25,
            branchId: 'c',
            currencyCode: 'USD',
            currencyDecimalPlaces: 2,
          );
          if (unknown) {
            await ExpenseService().save(
              date: DateTime.now(),
              category: 'rent',
              amount: .004,
            );
          }
        });
        await open(tester, const ProfitScreen());
        expect(
          _text(tester),
          contains('All locally stored branches and shop-wide expenses'),
        );
        String value(String key) =>
            tester.widget<Text>(find.byKey(ValueKey(key))).data!;
        expect(value('profit-sales-JOD'), 'JOD 1.001');
        expect(value('profit-expenses-JOD'), 'JOD 0.003');
        expect(value('profit-gross-JOD'), 'Unavailable');
        expect(value('profit-net-JOD'), 'Unavailable');
        expect(value('profit-estimated-gross-JOD'), 'JOD 0.501');
        expect(
          value('profit-estimated-net-JOD'),
          unknown ? 'Unavailable' : 'JOD 0.498',
        );
        expect(_text(tester), contains('Estimate using current product costs'));
        expect(
          find.byKey(const ValueKey('profit-unknown-expenses')),
          unknown ? findsOneWidget : findsNothing,
        );
        for (final group in ['category', 'day', 'product']) {
          await tester.tap(find.byKey(ValueKey('profit-group-$group')));
          await tester.pump();
          expect(find.byType(DataTable), findsWidgets);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final mode in ['stale-note', 'unchanged-picker', 'changed-picker']) {
    uiCase(
      'legacy offset date $mode preserves raw date unless civil day changes',
      (tester) async {
        final now = DateTime.now();
        final month = now.month.toString().padLeft(2, '0');
        final raw = '${now.year}-$month-01T00:30:00+02:00';
        final later = '${now.year}-$month-02T03:04:05+01:00';
        expect(
          DateTime.parse(raw).day,
          isNot(1),
          reason: 'fixture actually crosses the offset civil day',
        );
        final id =
            (await tester.runAsync(() async {
              final id = await ExpenseService().save(
                date: now,
                category: 'rent',
                amount: 1.001,
              );
              await AppDatabase.instance.db.update(
                'expenses',
                {'date': raw},
                where: 'id=?',
                whereArgs: [id],
              );
              return id;
            }))!;
        await open(tester, const ExpensesScreen(), writable: {'expenses'});
        expect(_text(tester), contains(raw));
        await tester.tap(find.byKey(ValueKey('expense-edit-$id')));
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining(raw),
          ),
          findsWidgets,
        );
        if (mode == 'stale-note') {
          await tester.runAsync(
            () => AppDatabase.instance.db.update(
              'expenses',
              {'date': later},
              where: 'id=?',
              whereArgs: [id],
            ),
          );
        } else {
          await tester.tap(find.byKey(const ValueKey('expense-date')));
          await tester.pump();
          final picker = tester.widget<CalendarDatePicker>(
            find.byType(CalendarDatePicker),
          );
          expect(picker.initialDate, DateTime(now.year, now.month, 1));
          if (mode == 'changed-picker') {
            await tester.tap(
              find
                  .descendant(
                    of: find.byType(CalendarDatePicker),
                    matching: find.text('2'),
                  )
                  .first,
            );
            await tester.pump();
          }
          await tester.tap(find.text('OK'));
          await tester.pump();
          await _until(
            tester,
            () => find.byType(DatePickerDialog).evaluate().isEmpty,
          );
        }
        await tester.enterText(
          find.byKey(const ValueKey('expense-note-input')),
          'Note-only unless explicit day change',
        );
        await finishSave(tester);
        final saved =
            (await tester.runAsync(
              () => AppDatabase.instance.db.query(
                'expenses',
                where: 'id=?',
                whereArgs: [id],
              ),
            ))!.single;
        expect(
          saved['date'],
          mode == 'stale-note'
              ? later
              : mode == 'unchanged-picker'
              ? raw
              : DateTime(now.year, now.month, 2, 12).toIso8601String(),
        );
        expect(saved['amount'], 1.001);
        expect(saved['currency_code'], isNull);
        expect(saved['currency_decimal_places'], isNull);
      },
    );
  }
  uiCase(
    'cancel during new unit capture has no later mutation or disposed update',
    (tester) async {
      final service = _Expenses()..unitGate = Completer<void>();
      await open(tester, const ExpensesScreen(), expenses: service);
      await tester.tap(find.byKey(const ValueKey('expense-add')));
      await tester.pump();
      await _until(tester, () => service.unitReady);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('expense-save')))
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('expense-cancel')));
      await tester.pump();
      service.unitGate!.complete();
      await tester.pump();
      await _until(
        tester,
        () => find.byKey(const ValueKey('expenses-loading')).evaluate().isEmpty,
      );
      expect(service.saves, 0);
      expect(
        await tester.runAsync(() => AppDatabase.instance.db.query('expenses')),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );
  uiCase(
    'session replacement while delete confirmation is open cannot delete',
    (tester) async {
      final id =
          (await tester.runAsync(
            () => ExpenseService().save(
              date: DateTime.now(),
              category: 'rent',
              amount: .001,
              currencyCode: 'JOD',
              currencyDecimalPlaces: 3,
            ),
          ))!;
      await open(tester, const ExpensesScreen());
      await tester.tap(find.byKey(ValueKey('expense-delete-$id')));
      await tester.pump();
      container!.read(currentUserProvider.notifier).state = const UserSession(
        id: 2,
        username: 'second',
        displayName: 'Second owner',
        role: 'owner',
      );
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
      await tester.pump();
      await _until(
        tester,
        () =>
            find.byType(AlertDialog).evaluate().isEmpty &&
            find.byKey(const ValueKey('expenses-loading')).evaluate().isEmpty,
      );
      expect(
        (await tester.runAsync(
          () => AppDatabase.instance.db.query('expenses'),
        ))!,
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    },
  );
  uiCase('same-principal new session object blocks an unsent form', (
    tester,
  ) async {
    await open(tester, const ExpensesScreen());
    await newDialog(tester);
    await tester.enterText(
      find.byKey(const ValueKey('expense-amount-input')),
      '5.25',
    );
    final previous = container!.read(currentUserProvider)!;
    final replacement = UserSession(
      id: previous.id,
      username: previous.username,
      displayName: previous.displayName,
      role: previous.role,
    );
    expect(identical(previous, replacement), isFalse);
    expect(replacement.id, previous.id);
    expect(replacement.role, previous.role);
    container!.read(currentUserProvider.notifier).state = replacement;
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('expense-save')))
          .onPressed,
      isNull,
    );
    expect(_text(tester), contains('The local session changed'));
    expect(
      await tester.runAsync(() => AppDatabase.instance.db.query('expenses')),
      isEmpty,
    );
  });
  uiCase(
    'same-principal new session while confirmation is open cannot delete',
    (tester) async {
      final id =
          (await tester.runAsync(
            () => ExpenseService().save(
              date: DateTime.now(),
              category: 'rent',
              amount: .001,
              currencyCode: 'JOD',
              currencyDecimalPlaces: 3,
            ),
          ))!;
      await open(tester, const ExpensesScreen());
      await tester.tap(find.byKey(ValueKey('expense-delete-$id')));
      await tester.pump();
      final previous = container!.read(currentUserProvider)!;
      final replacement = UserSession(
        id: previous.id,
        username: previous.username,
        displayName: previous.displayName,
        role: previous.role,
      );
      expect(identical(previous, replacement), isFalse);
      expect(replacement.id, previous.id);
      expect(replacement.role, previous.role);
      container!.read(currentUserProvider.notifier).state = replacement;
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
      await tester.pump();
      await _until(
        tester,
        () =>
            find.byType(AlertDialog).evaluate().isEmpty &&
            find.byKey(const ValueKey('expenses-loading')).evaluate().isEmpty,
      );
      expect(
        (await tester.runAsync(
          () => AppDatabase.instance.db.query('expenses'),
        ))!,
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final locale in ['en', 'ar']) {
    uiCase('saved expense day bounds and partial diagnostics $locale', (
      tester,
    ) async {
      final now = SavedCalendarDate.fromDateTime(DateTime.now());
      final first = SavedCalendarDate(now.year, now.month, 1);
      await tester.runAsync(() async {
        final service = ExpenseService();
        for (final item in [
          (first.key, .001),
          ('${now.key}T23:59:59-12:00', 2.001),
          ('not-a-date', 9.001),
        ]) {
          final id = await service.save(
            date: DateTime.now(),
            category: 'rent',
            amount: item.$2,
            currencyCode: 'JOD',
            currencyDecimalPlaces: 3,
          );
          await AppDatabase.instance.db.update(
            'expenses',
            {'date': item.$1},
            where: 'id=?',
            whereArgs: [id],
          );
        }
      });
      await open(tester, const ExpensesScreen(), locale: locale);
      expect(_text(tester), contains('JOD 0.001'));
      expect(_text(tester), contains('JOD 2.001'));
      expect(_text(tester), isNot(contains('JOD 9.001')));
      expect(
        find.byKey(const ValueKey('expenses-date-partial')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('expenses-saved-range')))
            .data,
        '${first.key} – ${now.key}',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('expenses-date-unassigned')),
            )
            .data,
        contains('1'),
      );
      expect(tester.takeException(), isNull);
    });
  }
  uiCase('profit all means valid saved dates with unassigned evidence', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final service = ExpenseService();
      for (final item in [('2001-01-01', 1.001), ('invalid-date', 9.001)]) {
        final id = await service.save(
          date: DateTime.now(),
          category: 'rent',
          amount: item.$2,
          currencyCode: 'JOD',
          currencyDecimalPlaces: 3,
        );
        await AppDatabase.instance.db.update(
          'expenses',
          {'date': item.$1},
          where: 'id=?',
          whereArgs: [id],
        );
      }
    });
    await open(tester, const ProfitScreen());
    await tester.tap(find.byKey(const ValueKey('profit-period-all')));
    await tester.pump();
    await _until(
      tester,
      () => find.byKey(const ValueKey('profit-loading')).evaluate().isEmpty,
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('profit-saved-range')))
          .data,
      'All valid saved dates',
    );
    expect(find.byKey(const ValueKey('profit-date-partial')), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('profit-expenses-JOD')))
          .data,
      'JOD 1.001',
    );
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('profit-net-JOD'))).data,
      'Unavailable',
    );
    expect(tester.takeException(), isNull);
  });
  uiCase(
    'startup skips invalid recurring neighbors and reports unassigned dates',
    (tester) async {
      await tester.runAsync(() async {
        final service = ExpenseService();
        await service.save(
          date: DateTime.now(),
          category: 'rent',
          amount: .001,
          currencyCode: 'JOD',
          currencyDecimalPlaces: 3,
        );
        for (final raw in ['bad-date', '2026-02-30']) {
          final id = await service.save(
            date: DateTime.now(),
            category: 'rent',
            amount: 9.001,
            currencyCode: 'JOD',
            currencyDecimalPlaces: 3,
            recurring: true,
          );
          await AppDatabase.instance.db.update(
            'expenses',
            {'date': raw},
            where: 'id=?',
            whereArgs: [id],
          );
        }
      });
      await open(tester, const ExpensesScreen());
      expect(find.byKey(const ValueKey('expenses-error')), findsNothing);
      expect(
        find.byKey(const ValueKey('expenses-date-warning')),
        findsOneWidget,
      );
      expect(_text(tester), contains('JOD 0.001'));
      expect(_text(tester), isNot(contains('JOD 9.001')));
      expect(tester.takeException(), isNull);
    },
  );
}
