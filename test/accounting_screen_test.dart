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
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/local_storage_health.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/features/reports/accounting_screen.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  @override
  Future<String?> getApplicationSupportPath() async => basePath;
  @override
  Future<String?> getApplicationDocumentsPath() async => basePath;
  @override
  Future<String?> getTemporaryPath() async => basePath;
}

Widget _host(
  Widget screen,
  Locale locale, {
  LocalStorageHealth? storageHealth,
  required _Orders orders,
  required _Expenses expenses,
  required _Prefs prefs,
}) => ProviderScope(
  overrides: [
    orderServiceProvider.overrideWithValue(orders),
    accountingExpenseServiceProvider.overrideWithValue(expenses),
    preferencesServiceProvider.overrideWithValue(prefs),
    localStorageHealthProvider.overrideWith((_) => Stream.value(storageHealth)),
    currentUserProvider.overrideWith(
      (ref) => const UserSession(
        id: 1,
        username: 'owner',
        displayName: 'صاحب المتجر Owner',
        role: 'owner',
      ),
    ),
    localeProvider.overrideWith((ref) => locale),
    silentUpdateCheckProvider.overrideWith((ref) async => null),
    // Offline: every online-only page shows its offline state instead of
    // reaching the network.
    isOnlineProvider.overrideWith((ref) => Stream.value(false)),
    licenseStatusProvider.overrideWith(
      (ref) => Stream.value(
        LicenseStatus(
          state: LicenseState.none,
          license: null,
          clock: ClockHealth.ok(DateTime.now()),
        ),
      ),
    ),
    shopPaymentsProvider.overrideWith((ref) async => const []),
  ],
  child: MaterialApp(
    theme: PosTheme.light(seedColor: Colors.indigo),
    locale: locale,
    supportedLocales: supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: screen,
  ),
);

/// The window the app sees (MediaQuery) and lays out in. (setSurfaceSize
/// alone would leave MediaQuery at the 800x600 test default.)
Future<void> _window(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  // Real database calls don't resolve on the fake clock.
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _Orders extends OrderService {
  final requests = <Completer<List<OrderEntity>>>[];
  final ranges = <DateTime?>[];
  final items = <Completer<List<OrderItemEntity>>>[];
  @override
  Future<List<OrderEntity>> listOrders({
    String? status,
    DateTime? from,
    DateTime? to,
    int? userId,
    bool includeArchived = true,
    bool financialEntries = false,
  }) {
    expectSync(financialEntries, isTrue);
    ranges.add(from);
    final request = Completer<List<OrderEntity>>();
    requests.add(request);
    return request.future;
  }

  @override
  Future<List<OrderItemEntity>> getItems(int orderId) {
    final request = Completer<List<OrderItemEntity>>();
    items.add(request);
    return request.future;
  }
}

class _Expenses extends ExpenseService {
  final requests = <Completer<List<LocalExpense>>>[];
  @override
  Future<List<LocalExpense>> list({DateTime? from, DateTime? to}) {
    final request = Completer<List<LocalExpense>>();
    requests.add(request);
    return request.future;
  }
}

class _Prefs extends PreferencesService {
  Completer<String?>? registration;
  @override
  Future<String?> getString(String key) async {
    if (key == 'vat_registered') {
      return registration?.future ?? Future.value('true');
    }
    return key == 'vat_rate' ? '11' : null;
  }

  @override
  Future<void> setString(String key, String value) async {}
}

class _Picker extends FilePicker {
  final names = <String?>[];
  Completer<String?>? pending;
  bool fail = false;
  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    names.add(fileName);
    if (fail) throw StateError('synthetic picker error');
    return pending?.future;
  }
}

OrderEntity sale(
  int id, {
  String currency = 'USD',
  double total = 111,
  String status = 'completed',
  double tax = 0,
}) => OrderEntity(
  id: id,
  receiptNumber: 'TEST-$id',
  userId: 1,
  subtotal: total,
  discountAmount: 0,
  taxAmount: tax,
  totalAmount: total,
  paidAmount: total,
  dueAmount: 0,
  currencyCode: currency,
  exchangeRate: 1,
  paymentMethod: 'cash',
  status: status,
  createdAt: '2026-11-01T12:00:00',
);
Finder exportButton(String kind) => find.widgetWithText(OutlinedButton, kind);
bool enabled(WidgetTester tester, String kind) =>
    tester.widget<OutlinedButton>(exportButton(kind)).onPressed != null;
// A readable CSV is not proof that the export's awaited write/finally has
// completed. Observe the real UI busy state instead of a fixed I/O delay.
Future<void> _untilExportReady(WidgetTester tester, String kind) async {
  final elapsed = Stopwatch()..start();
  while (!enabled(tester, kind) &&
      elapsed.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(
    enabled(tester, kind),
    isTrue,
    reason: 'The prior export must finish before another export is invoked',
  );
}

Future<void> period(WidgetTester tester, String value) async {
  // Exercise the actual callback while a request is pending, without settling
  // the intentionally active progress indicator.
  tester
      .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
      .onChanged!(value);
  await _settle(tester);
}

void main() {
  late Directory temp;

  setUp(() async {
    // Each SQLite fixture also needs its own clock and operation queue.
    // A previous widget test's FakeAsync zone stops running at teardown.
    TrustedClock.instanceOverride = TrustedClock();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/package_info'),
          (call) async =>
              call.method == 'getAll'
                  ? {
                    'appName': 'Cave Restaurants',
                    'packageName': 'technology.cave.restaurants',
                    'version': '1.0.0',
                    'buildNumber': '1',
                  }
                  : null,
        );
    temp = await Directory.systemTemp.createTemp('cave_smoke_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  });

  tearDown(() async {
    TrustedClock.instanceOverride?.stop();
    TrustedClock.instanceOverride = null;
    await AppDatabase.instance.close();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  late _Orders orders;
  late _Expenses expenses;
  late _Prefs prefs;
  late _Picker picker;
  Future<void> show(WidgetTester tester, {String lang = 'en'}) async {
    orders = _Orders();
    expenses = _Expenses();
    prefs = _Prefs();
    picker = _Picker();
    FilePicker.platform = picker;
    await _window(tester, const Size(1000, 680));
    await tester.pumpWidget(
      _host(
        const AccountingScreen(),
        Locale(lang),
        orders: orders,
        expenses: expenses,
        prefs: prefs,
      ),
    );
    await _settle(tester);
  }

  Future<void> complete(
    WidgetTester tester,
    int index,
    List<OrderEntity> data,
  ) async {
    await _settle(tester);
    orders.requests[index].complete(data);
    await tester.pump();
    expenses.requests.last.complete([]);
    await tester.pump();
  }

  testWidgets(
    'newer period wins, late success/error cannot overwrite; empty is ready',
    (tester) async {
      await show(tester);
      expect(enabled(tester, 'Expenses (0)'), isFalse);
      await period(tester, 'lastMonth');
      await complete(tester, 1, []);
      orders.requests[0].completeError(StateError('old failure'));
      await tester.pump();
      expect(enabled(tester, 'Sales (0)'), isTrue);
      expect(tester.takeException(), isNull);
      await period(tester, 'year');
      await period(tester, '30d');
      await complete(tester, 3, [sale(1)]);
      orders.requests[2].complete([sale(2), sale(3)]);
      await tester.pump();
      expect(enabled(tester, 'Sales (1)'), isTrue);
      expect(find.text('Sales (2)'), findsNothing);
    },
  );
  for (final lang in ['en', 'ar']) {
    testWidgets(
      '$lang expense failure hides totals and exports, retry recovers at narrow width',
      (tester) async {
        await show(tester, lang: lang);
        tester.view.physicalSize = const Size(640, 800);
        orders.requests[0].complete([sale(1)]);
        await tester.pump();
        expenses.requests[0].completeError(
          StateError('synthetic expense failure'),
        );
        await tester.pump();
        expect(find.byType(DataTable), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        final retry = find.widgetWithIcon(TextButton, Icons.refresh);
        await tester.ensureVisible(retry);
        await tester.pumpAndSettle();
        await tester.ensureVisible(retry);
        await tester.pumpAndSettle();
        await tester.tap(retry);
        await tester.pump();
        await complete(tester, 1, [sale(1)]);
        expect(find.byType(DataTable), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets('item export is cancelled by period change and can be retried', (
    tester,
  ) async {
    await show(tester);
    await complete(tester, 0, [sale(1)]);
    tester.widget<OutlinedButton>(exportButton('Items sold')).onPressed!();
    await tester.pump();
    expect(orders.items, hasLength(1));
    expect(enabled(tester, 'Sales (1)'), isFalse);
    await period(tester, 'lastMonth');
    orders.items[0].complete([]);
    await tester.pump();
    expect(picker.names, isEmpty);
    await complete(tester, 1, [sale(2)]);
    tester.widget<OutlinedButton>(exportButton('Items sold')).onPressed!();
    await tester.pump();
    orders.items[1].complete([]);
    await tester.pump();
    final from = orders.ranges[1]!;
    expect(
      picker.names.single,
      'items-${from.year}-${from.month.toString().padLeft(2, '0')}-01.csv',
    );
  });
  testWidgets(
    'export error releases busy state; session and disposal discard pending data',
    (tester) async {
      await show(tester);
      await complete(tester, 0, [sale(1)]);
      picker.fail = true;
      tester.widget<OutlinedButton>(exportButton('Sales (1)')).onPressed!();
      await tester.pump();
      expect(enabled(tester, 'Sales (1)'), isTrue);
      expect(find.text('Export failed. Please try again.'), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AccountingScreen)),
      );
      container.read(currentUserProvider.notifier).state = const UserSession(
        id: 2,
        username: 'other',
        displayName: 'Other',
        role: 'owner',
      );
      await tester.pump();
      expect(enabled(tester, 'Sales (0)'), isFalse);
      await _settle(tester);
      await tester.pumpWidget(const SizedBox());
      orders.requests[1].completeError(StateError('disposed failure'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'initial VAT settings must finish before reports and exports are ready',
    (tester) async {
      orders = _Orders();
      expenses = _Expenses();
      prefs = _Prefs();
      prefs.registration = Completer<String?>();
      await _window(tester, const Size(1000, 680));
      await tester.pumpWidget(
        _host(
          const AccountingScreen(),
          const Locale('en'),
          orders: orders,
          expenses: expenses,
          prefs: prefs,
        ),
      );
      await _settle(tester);
      expect(orders.requests, isEmpty);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNull,
      );
      expect(enabled(tester, 'Expenses (0)'), isFalse);
      prefs.registration!.completeError(StateError('preferences unavailable'));
      await tester.pump();
      expect(find.byType(DataTable), findsNothing);
      prefs.registration = null;
      tester
          .widget<TextButton>(find.widgetWithIcon(TextButton, Icons.refresh))
          .onPressed!();
      await tester.pump();
      await complete(tester, 0, []);
      expect(enabled(tester, 'Sales (0)'), isTrue);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
    },
  );

  testWidgets('late expense success and error cannot replace a newer report', (
    tester,
  ) async {
    await show(tester);
    orders.requests[0].complete([sale(1)]);
    await tester.pump();
    await period(tester, 'lastMonth');
    await complete(tester, 1, []);
    expenses.requests[0].complete([
      LocalExpense(
        id: 1,
        cloudId: 'fake',
        date: DateTime(2026),
        category: 'other',
        amount: 99,
      ),
    ]);
    await tester.pump();
    expect(enabled(tester, 'Expenses (0)'), isTrue);
    await period(tester, 'year');
    orders.requests[2].complete([sale(2)]);
    await tester.pump();
    await period(tester, '30d');
    await complete(tester, 3, []);
    expenses.requests[2].completeError(StateError('old expense failure'));
    await tester.pump();
    expect(enabled(tester, 'Sales (0)'), isTrue);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'logout cancels item export; late picker result after disposal writes nothing',
    (tester) async {
      await show(tester);
      await complete(tester, 0, [sale(1)]);
      tester.widget<OutlinedButton>(exportButton('Items sold')).onPressed!();
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AccountingScreen)),
      );
      container.read(currentUserProvider.notifier).state = null;
      orders.items[0].completeError(StateError('stale item error'));
      await tester.pump();
      expect(picker.names, isEmpty);
      expect(enabled(tester, 'Expenses (0)'), isFalse);
      container.read(currentUserProvider.notifier).state = const UserSession(
        id: 3,
        username: 'owner',
        displayName: 'Owner',
        role: 'owner',
      );
      await complete(tester, 1, []);
      picker.pending = Completer<String?>();
      tester.widget<OutlinedButton>(exportButton('Expenses (0)')).onPressed!();
      await tester.pump();
      final target = File('${temp.path}/must-not-exist.csv');
      await tester.pumpWidget(const SizedBox());
      picker.pending!.complete(target.path);
      await _settle(tester);
      expect(target.existsSync(), isFalse);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('JOD credit-only report and CSV preserve smallest signed unit', (
    tester,
  ) async {
    await show(tester);
    await complete(tester, 0, [
      sale(
        1,
        currency: 'JOD',
        total: -0.001,
        tax: -0.001,
        status: 'return_credit',
      ),
    ]);
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('JOD -0.001'), findsWidgets);
    picker.pending = Completer<String?>();
    tester.widget<OutlinedButton>(exportButton('Sales (1)')).onPressed!();
    await tester.pump();
    expect(enabled(tester, 'Sales (1)'), isFalse);
    final target = File('${temp.path}/jod-credit.csv');
    picker.pending!.complete(target.path);
    await _untilExportReady(tester, 'Sales (1)');
    final csv = await tester.runAsync(() => target.readAsString());
    expect(
      csv,
      contains('cash,-0.001,0,-0.001,-0.001,-0.001,0,JOD,return_credit'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'mixed and unknown currencies show warning while export stays available',
    (tester) async {
      await show(tester);
      await complete(tester, 0, [sale(1), sale(2, currency: 'JOD')]);
      expect(find.byType(DataTable), findsNothing);
      expect(
        find.textContaining('A combined total is unavailable'),
        findsOneWidget,
      );
      expect(enabled(tester, 'Sales (2)'), isTrue);
      await period(tester, 'year');
      await complete(tester, 1, [sale(3, currency: '')]);
      expect(find.byType(DataTable), findsNothing);
      expect(
        find.textContaining('A combined total is unavailable'),
        findsOneWidget,
      );
      expect(enabled(tester, 'Sales (1)'), isTrue);
    },
  );
  for (final lang in ['en', 'ar']) {
    testWidgets('VAT provenance warning and CSV alignment in $lang', (
      tester,
    ) async {
      await show(tester, lang: lang);
      await complete(tester, 0, [
        sale(1),
        sale(2, tax: 5),
        sale(3, total: -111),
        sale(4, total: -11, tax: -1, status: 'return_credit'),
        sale(5, total: -11, status: 'return_credit'),
        sale(6, status: 'refunded'),
      ]);
      final t = AppLocalizations.of(
        tester.element(find.byType(AccountingScreen)),
      );
      expect(find.text(t.tr('accountingVatInferenceWarning')), findsOneWidget);
      expect(
        find.text(
          t.tr('accountingVatInferredCount').replaceAll('{count}', '2'),
        ),
        findsNWidgets(2),
      );
      picker.pending = Completer<String?>();
      tester
          .widget<OutlinedButton>(
            exportButton('${t.tr('accountingExportSales')} (6)'),
          )
          .onPressed!();
      await tester.pump();
      expect(enabled(tester, '${t.tr('accountingExportSales')} (6)'), isFalse);
      final target = File('${temp.path}/vat-$lang.csv');
      picker.pending!.complete(target.path);
      await _untilExportReady(tester, '${t.tr('accountingExportSales')} (6)');
      final csv = (await tester.runAsync(() => target.readAsString()))!;
      final lines = csv.trim().split('\r\n');
      expect(lines, hasLength(7));
      // These fixtures and localized provenance labels contain no commas.
      for (final line in lines) {
        expect(line.split(','), hasLength(15));
      }
      expect(lines[1], contains(',0,${t.tr('accountingVatInferredBasis')},11'));
      expect(lines[2], endsWith(',5,${t.tr('accountingVatStored')},'));
      expect(lines[3], contains('cash,-111,0,-11,-111,-111,0,USD,completed'));
      expect(lines[4], endsWith(',-1,${t.tr('accountingVatStored')},'));
      expect(lines[5], endsWith(',0,${t.tr('accountingVatStored')},'));
      expect(lines[6], endsWith(',0,${t.tr('accountingVatRefundExcluded')},'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('zero-rate VAT-off and unknown precision remain uncertain', (
    tester,
  ) async {
    await show(tester);
    await complete(tester, 0, [sale(1, currency: 'UNKNOWN')]);
    picker.pending = Completer<String?>();
    tester.widget<OutlinedButton>(exportButton('Sales (1)')).onPressed!();
    await tester.pump();
    expect(
      enabled(tester, 'Sales (1)'),
      isFalse,
      reason: 'The controlled pending picker keeps the first export busy',
    );
    final unknown = File('${temp.path}/vat-unknown.csv');
    picker.pending!.complete(unknown.path);
    await _untilExportReady(tester, 'Sales (1)');
    final unknownCsv = await tester.runAsync(() => unknown.readAsString());
    expect(
      unknownCsv,
      contains(
        'cash,111,0,,111,111,0,UNKNOWN,completed,0,Unavailable: unknown currency precision; zero/missing tax unresolved,',
      ),
    );
    tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged!(
      false,
    );
    await tester.pump();
    picker.pending = Completer<String?>();
    await _untilExportReady(tester, 'Sales (1)');
    tester.widget<OutlinedButton>(exportButton('Sales (1)')).onPressed!();
    await tester.pump();
    expect(
      enabled(tester, 'Sales (1)'),
      isFalse,
      reason:
          'The second export is independently busy until its picker resolves',
    );
    final off = File('${temp.path}/vat-off.csv');
    picker.pending!.complete(off.path);
    await _untilExportReady(tester, 'Sales (1)');
    final offCsv = await tester.runAsync(() => off.readAsString());
    expect(
      offCsv,
      contains(
        'cash,111,0,0,111,111,0,UNKNOWN,completed,0,Current VAT setting is off; zero/missing tax unresolved,0',
      ),
    );
    await period(tester, 'year');
    await complete(tester, 1, [sale(2)]);
    expect(
      find.textContaining('VAT and net totals include estimates'),
      findsOneWidget,
    );
    expect(find.text('1 estimated sale(s)'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('stored-only and zero-tax credit totals do not claim inference', (
    tester,
  ) async {
    await show(tester);
    await complete(tester, 0, [
      sale(1, tax: 5),
      sale(2, total: -11, status: 'return_credit'),
    ]);
    expect(
      find.textContaining('VAT and net totals include estimates'),
      findsNothing,
    );
    expect(
      find.text('Stored amount (tax treatment unverified)'),
      findsNWidgets(2),
    );
    expect(tester.takeException(), isNull);
  });
}
