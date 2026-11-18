// Every main screen and every Settings page opens without an error or a
// layout overflow - in English and Arabic (right to left), at the app's
// minimum window size and on a full-HD screen - against a real temp database seeded with
// mixed Arabic/English data (products, a customer, a sale with a due).
import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/backup_archive_worker.dart'
    show backupFileChecksum;
import 'package:cave_restaurants/features/settings/widgets/backup_tab.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/customer_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/local_storage_health.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/analytics/analytics_screen.dart';
import 'package:cave_restaurants/features/brands/brands_screen.dart';
import 'package:cave_restaurants/features/categories/categories_screen.dart';
import 'package:cave_restaurants/features/customers/customer_form_screen.dart';
import 'package:cave_restaurants/features/customers/customers_screen.dart';
import 'package:cave_restaurants/features/dashboard/dashboard_screen.dart';
import 'package:cave_restaurants/features/dues/due_list_screen.dart';
import 'package:cave_restaurants/features/help/help_center_screen.dart';
import 'package:cave_restaurants/features/products/product_form_screen.dart';
import 'package:cave_restaurants/features/products/products_screen.dart';
import 'package:cave_restaurants/features/sales/order_history_screen.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';
import 'package:cave_restaurants/features/settings/settings_screen.dart';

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

final _screens = <String, Widget Function()>{
  'dashboard': () => const DashboardScreen(),
  'pos': () => const PosScreen(),
  'products': () => const ProductsScreen(),
  'product form': () => const ProductFormScreen(),
  'customers': () => const CustomersScreen(),
  'customer form': () => const CustomerFormScreen(),
  'orders': () => const OrderHistoryScreen(),
  'dues': () => const DueListScreen(),
  'analytics': () => const AnalyticsScreen(),
  'categories': () => const CategoriesScreen(),
  'brands': () => const BrandsScreen(),
  'help center': () => const HelpCenterScreen(),
  for (final page in [
    'account',
    'cloudSync',
    'shop',
    'subscription',
    'currencies',
    'users',
    'receipt',
    'hardware',
    'language',
    'appearance',
    'fonts',
    'backup',
    'security',
    'maintenance',
    'others',
  ])
    'settings/$page': () => SettingsScreen(initialPage: page),
};

Widget _host(
  Widget screen,
  Locale locale, {
  LocalStorageHealth? storageHealth,
  BackupService? backupService,
}) => ProviderScope(
  overrides: [
    if (backupService != null)
      backupServiceProvider.overrideWithValue(backupService),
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

/// Page-specific completion, not a longer fixed sleep: this spinner spans the
/// genuine scheduled snapshot/publication/retention, prefs, and backup listing.
Finder _backupLoading() => find.descendant(
  of: find.byType(BackupTab),
  matching: find.byType(CircularProgressIndicator),
);
Future<void> _backupLoaded(WidgetTester tester, {VoidCallback? onPoll}) async {
  expect(find.byType(BackupTab), findsOneWidget);
  final clock = Stopwatch()..start();
  while (_backupLoading().evaluate().isNotEmpty &&
      clock.elapsed < const Duration(seconds: 10)) {
    onPoll?.call();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(find.byType(BackupTab), findsOneWidget);
  expect(
    _backupLoading(),
    findsNothing,
    reason: 'real BackupTab load completed before unmount',
  );
  expect(tester.takeException(), isNull);
}

Future<T> _sqlComplete<T>(
  WidgetTester tester,
  Future<T> Function() start,
) async {
  var done = false;
  final pending = start();
  pending.then<void>(
    (_) {
      done = true;
    },
    onError: (Object e, StackTrace st) {
      done = true;
    },
  );
  final clock = Stopwatch()..start();
  while (!done && clock.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(
    done,
    isTrue,
    reason: 'real in-body SQLite operation completed before fixture teardown',
  );
  return pending;
}

class _HeldRealBackup extends BackupService {
  _HeldRealBackup(this.release) : super(now: () => DateTime(2026, 11, 18, 12));
  final Future<void> release;
  bool started = false, finished = false;
  @override
  Future<void> ensureScheduledAutoBackup(PreferencesService preferences) async {
    started = true;
    await release;
    try {
      await super.ensureScheduledAutoBackup(preferences);
    } finally {
      finished = true;
    }
  }
}

Future<Map<String, List<Map<String, Object?>>>> _businessRows() async => {
  for (final table in [
    'users',
    'shop_profile',
    'products',
    'customers',
    'orders',
    'order_items',
    'order_tenders',
    'due_payments',
    'stock_movements',
  ])
    table: await AppDatabase.instance.db.query(table, orderBy: 'rowid'),
};

Future<void> _seed() async {
  final db = AppDatabase.instance.db;
  await db.update('shop_profile', {
    'name': 'Corner Shop with a long name for the sidebar',
    'name_ar': 'متجر الزاوية للمواد الغذائية والخضار',
    'phone': '+961 70 123 456',
  });
  await db.insert('currencies', {
    'code': 'LBP',
    'name': 'Lebanese Pound',
    'name_ar': 'ليرة لبنانية',
    'symbol': 'ل.ل',
    'rate_to_base': 89500.0,
    'decimal_places': 0,
    'symbol_position': 'after',
  });
  await db.insert('categories', {'name': 'مشروبات Drinks'});
  final cloud = CloudSyncService();
  final products = ProductService(cloud);
  final created = await products.create(
    const ProductEntity(
      id: 0,
      name: 'عصير برتقال طبيعي Fresh Orange Juice 1L',
      sku: 'OJ-1',
      barcode: '6221000000017',
      costPrice: 1.2,
      sellPrice: 2.5,
      stockQty: 3,
      lowStockThreshold: 5,
      currencyCode: 'USD',
    ),
  );
  final customer = await CustomerService(cloud).create(
    const CustomerEntity(
      id: 0,
      name: 'وائل الخوري Wael Khoury',
      phone: '+961 3 000 111',
    ),
  );
  final product = (await products.listProducts()).firstWhere(
    (p) => p.id == created.id,
  );
  await OrderService().createOrder(
    items: [CartItem(product: product, qty: 2, unitPrice: 2.5)],
    userId: 1,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: 2,
    paymentMethod: 'cash',
    currencyCode: 'USD',
    exchangeRate: 1,
    customerId: customer.id,
  );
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
    await _seed();
  });

  tearDown(() async {
    TrustedClock.instanceOverride?.stop();
    TrustedClock.instanceOverride = null;
    await AppDatabase.instance.close();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  testWidgets('low disk space warns without obstructing checkout', (
    tester,
  ) async {
    await _window(tester, const Size(1000, 680));
    await tester.pumpWidget(
      _host(
        const PosScreen(),
        const Locale('en'),
        storageHealth: const LocalStorageHealth(
          databaseBytes: 1,
          imageBytes: 0,
          products: 3,
          customers: 1,
          orders: 1,
          freeBytes: 100,
        ),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('Disk space is low'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await _settle(tester);
  });

  testWidgets(
    'backup smoke waits for held real scheduled backup and closed publication ledger',
    (tester) async {
      await _window(tester, const Size(1000, 680));
      final gate = Completer<void>();
      final backup = _HeldRealBackup(gate.future);
      final prefs = PreferencesService();
      await _sqlComplete(
        tester,
        () => prefs.setString(BackupService.autoBackupTimeKey, '02:00'),
      );
      final defaults = await _sqlComplete(
        tester,
        () => backup.loadSettings(prefs),
      );
      expect(defaults.autoBackupEnabled, isTrue);
      expect(defaults.autoBackupRetentionDays, 7);
      expect(
        await _sqlComplete(
          tester,
          () => prefs.getString(BackupService.lastAutoBackupDateKey),
        ),
        isNull,
      );
      final before = await _sqlComplete(tester, _businessRows);
      var heldPolls = 0;
      try {
        // Two real eligible synthetic days and a canary-only one-day budget make
        // retention observable. Ordinary screen cases retain their real defaults.
        await _sqlComplete(
          tester,
          () => prefs.setInt(BackupService.autoBackupRetentionDaysKey, 1),
        );
        final prior = BackupService(now: () => DateTime(2026, 11, 17, 12));
        await _sqlComplete(
          tester,
          () => prior.ensureScheduledAutoBackup(prefs),
        );
        final previous = await _sqlComplete(tester, () => prior.listBackups());
        expect(previous, hasLength(1));
        final retired = previous.single.path;
        expect(
          await _sqlComplete(tester, () => File(retired).exists()),
          isTrue,
        );
        expect(
          await _sqlComplete(
            tester,
            () => prefs.getString(BackupService.lastAutoBackupDateKey),
          ),
          '2026-11-17',
        );
        await tester.pumpWidget(
          _host(
            const SettingsScreen(initialPage: 'backup'),
            const Locale('en'),
            backupService: backup,
          ),
        );
        await _settle(tester);
        expect(backup.started, isTrue);
        expect(backup.finished, isFalse);
        expect(_backupLoading(), findsOneWidget);
        await _backupLoaded(
          tester,
          onPoll: () {
            if (!gate.isCompleted) {
              expect(backup.finished, isFalse);
              expect(_backupLoading(), findsOneWidget);
              if (++heldPolls == 3) gate.complete();
            }
          },
        );
        expect(heldPolls, 3);
        expect(backup.finished, isTrue);
        expect(BackupService.isBusy, isFalse);
        expect(
          await _sqlComplete(
            tester,
            () => prefs.getString(BackupService.lastAutoBackupDateKey),
          ),
          '2026-11-18',
        );
        final files = await _sqlComplete(tester, () => backup.listBackups());
        final snapshots =
            files.where((file) => file.path.endsWith('.db')).toList();
        expect(snapshots, hasLength(1));
        final snapshot = snapshots.single;
        expect(snapshot.path, isNot(retired));
        final publication = await _sqlComplete(tester, () async {
          final retiredExists = await File(retired).exists();
          final header =
              (await File(snapshot.path).readAsBytes()).take(16).toList();
          final ledger = await databaseFactoryFfi.openDatabase(
            '${temp.path}/restaurants-backup-publications-v1.sqlite',
            options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
          );
          late List<Map<String, Object?>> published;
          try {
            published = await ledger.query('published');
          } finally {
            await ledger.close();
          }
          return (
            retiredExists: retiredExists,
            header: header,
            published: published,
            checksum: await backupFileChecksum(snapshot.path),
            bytes: await File(snapshot.path).length(),
            ledgerClosed: !ledger.isOpen,
          );
        });
        expect(
          publication.retiredExists,
          isFalse,
          reason:
              'real retention retired only the owned previous-day publication',
        );
        expect(publication.header, [
          83,
          81,
          76,
          105,
          116,
          101,
          32,
          102,
          111,
          114,
          109,
          97,
          116,
          32,
          51,
          0,
        ]);
        expect(publication.ledgerClosed, isTrue);
        expect(publication.published, hasLength(1));
        expect(publication.published.single['day'], '2026-11-18');
        expect(publication.published.single['slot'], '1200');
        expect(
          publication.published.single['name'],
          File(snapshot.path).uri.pathSegments.last,
        );
        expect(publication.published.single['sha'], publication.checksum);
        expect(publication.published.single['bytes'], publication.bytes);
        expect(await _sqlComplete(tester, _businessRows), before);
      } finally {
        if (!gate.isCompleted) gate.complete();
        if (find.byType(BackupTab).evaluate().isNotEmpty) {
          await _backupLoaded(tester);
        }
        await tester.pumpWidget(const SizedBox());
        await _settle(tester);
        await _sqlComplete(
          tester,
          () => AppDatabase.instance.db.rawQuery('SELECT 1'),
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final size in const [Size(1000, 680), Size(1920, 1080)]) {
      for (final entry in _screens.entries) {
        testWidgets(
          '${entry.key} · ${locale.languageCode} · ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            await _window(tester, size);
            await tester.pumpWidget(_host(entry.value(), locale));
            // Any error or overflow fails the test on its own, with the
            // widget that caused it.
            await _settle(tester);
            if (entry.key == 'settings/backup') {
              await _backupLoaded(tester);
            }
            // Leave nothing running into the next test.
            await tester.pumpWidget(const SizedBox());
            await _settle(tester);
            if (entry.key == 'settings/backup') {
              await _sqlComplete(
                tester,
                () => AppDatabase.instance.db.rawQuery('SELECT 1'),
              );
              expect(tester.takeException(), isNull);
            }
          },
        );
      }
    }
  }

  for (final (locale, name) in const [
    (Locale('ar'), 'متجر الزاوية للمواد الغذائية والخضار'),
    (Locale('en'), 'Corner Shop with a long name for the sidebar'),
  ]) {
    testWidgets('the sidebar shows the shop name in ${locale.languageCode}', (
      tester,
    ) async {
      await _window(tester, const Size(1920, 1080));
      await tester.pumpWidget(_host(const DashboardScreen(), locale));
      await _settle(tester);
      expect(find.text(name), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
    });
  }
}
