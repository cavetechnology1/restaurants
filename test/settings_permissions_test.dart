// The Settings sidebar/dropdown against every role, against a real temp
// SQLite database. Standalone account/plans and local-owner pages are
// distinct; legacy Shops deep links must not bypass role permissions.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/features/settings/settings_screen.dart';
import 'package:cave_restaurants/features/settings/widgets/pos_services_page.dart';
import 'package:cave_restaurants/features/settings/widgets/local_owner_tab.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

Widget _host(String role, {String? page, Widget? home}) {
  return ProviderScope(
    overrides: [
      localStorageHealthProvider.overrideWith((_) => Stream.value(null)),
      currentUserProvider.overrideWith(
        (ref) =>
            UserSession(id: 1, username: role, displayName: role, role: role),
      ),
      // AppShell (wrapping every settings page) watches these unconditionally;
      // left un-overridden they hit the real network / an infinite polling
      // loop and leave timers pending after the test ends.
      silentUpdateCheckProvider.overrideWith((ref) async => null),
      isOnlineProvider.overrideWith((ref) => Stream.value(true)),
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
    child: MaterialApp(
      localizationsDelegates: const [AppLocalizations.delegate],
      supportedLocales: supportedLocales,
      home: home ?? SettingsScreen(initialPage: page),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  // Real DB/service calls inside AppShell's providers don't resolve on
  // flutter_test's fake clock (see widget_test.dart's own doc comment) -
  // pump with real delays instead of pumpAndSettle.
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    // AppSidebar reads the app version via package_info_plus, which has no
    // test-environment implementation; stub the channel so it resolves
    // instead of throwing an uncaught MissingPluginException.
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
    tempDir = await Directory.systemTemp.createTemp(
      'cave_restaurants_settings_perms_',
    );
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  testWidgets('owner sees every settings section', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    await tester.pumpWidget(_host('owner'));
    await _settle(tester);

    // Independent product exposes availability, not legacy Shops billing/sync.
    expect(find.text('POS account and plans'), findsOneWidget);
    expect(find.text('Plan & billing'), findsNothing);
    expect(find.text('Cloud Sync'), findsNothing);
    expect(find.byType(LocalOwnerTab), findsOneWidget);
    for (final label in [
      'Shop',
      'Currencies',
      'POS & products',
      'Local Employees',
      'Hardware',
      'Language & appearance',
      'Security & Access',
      'Archive & maintenance',
      'Backup & Restore',
    ]) {
      if (find.text(label).evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          find.text(label),
          150,
          scrollable: find.descendant(
            of: find.byKey(const ValueKey('settings-pages-list')),
            matching: find.byType(Scrollable),
          ),
        );
      }
      expect(find.text(label), findsOneWidget, reason: label);
    }
  });

  testWidgets('manager runs the shop but not users, backup, or account/cloud', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    await tester.pumpWidget(_host('manager'));
    await _settle(tester);

    expect(find.text('Shop'), findsOneWidget);
    expect(find.text('Hardware'), findsOneWidget);
    expect(find.text('Plan & billing'), findsNothing);
    expect(find.text('Cloud Sync'), findsNothing);
    expect(find.text('Local Employees'), findsNothing);
    expect(find.text('Backup & Restore'), findsNothing);
    // Lands on the first page it's allowed to see, not a blank screen.
    expect(find.text('Local Shop Details'), findsWidgets);
    // Connecting the shop to a Cave account is the owner's call.
    expect(find.text('Go to Account'), findsNothing);
  });

  testWidgets('cashier only gets the App page, and lands there directly', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    await tester.pumpWidget(_host('cashier'));
    await _settle(tester);

    expect(find.text('Plan & billing'), findsNothing);
    expect(find.text('Cloud Sync'), findsNothing);
    expect(find.text('Shop'), findsNothing);
    expect(find.text('Local Employees'), findsNothing);
    expect(find.text('Backup & Restore'), findsNothing);
    expect(find.text('Language & appearance'), findsOneWidget);
    // The page's tabs: language, appearance, fonts and updates.
    expect(find.widgetWithText(Tab, 'Language'), findsOneWidget);
    expect(find.widgetWithText(Tab, 'Appearance'), findsOneWidget);
    expect(find.widgetWithText(Tab, 'Font Settings'), findsOneWidget);
    expect(find.widgetWithText(Tab, 'Updates'), findsOneWidget);
  });

  testWidgets('owner can open current standalone account and plans page', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1400));
    await tester.pumpWidget(_host('owner', page: SettingsPages.posServices));
    await _settle(tester);
    expect(find.byType(PosServicesPage), findsOneWidget);
    expect(find.byType(LocalOwnerTab), findsNothing);
    final page = find.byType(PosServicesPage);
    expect(
      find.descendant(of: page, matching: find.text('Cave Account')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: page, matching: find.text('Cave Restaurants plans')),
      findsOneWidget,
    );
    expect(find.text('Online plan checks are not configured.'), findsOneWidget);
    expect(find.text('Cloud Sync'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final role in ['manager', 'cashier']) {
    testWidgets(
      '$role cannot bypass standalone or legacy account permissions by deep link',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1400, 900));
        for (final id in [
          SettingsPages.posServices,
          SettingsPages.localOwner,
          SettingsPages.account,
          SettingsPages.legacyAccountCloud,
          SettingsPages.subscription,
          SettingsPages.cloudSync,
        ]) {
          await tester.pumpWidget(_host(role, page: id));
          await _settle(tester);
          expect(
            find.byType(PosServicesPage),
            findsNothing,
            reason: '$role/$id',
          );
          expect(find.byType(LocalOwnerTab), findsNothing, reason: '$role/$id');
          expect(
            find.text('POS account and plans'),
            findsNothing,
            reason: '$role/$id',
          );
          expect(find.text('Plan & billing'), findsNothing);
          expect(find.text('Cloud Sync'), findsNothing);
          if (role == 'manager') {
            expect(find.text('Local Shop Details'), findsWidgets, reason: id);
          } else {
            expect(
              find.widgetWithText(Tab, 'Language'),
              findsOneWidget,
              reason: id,
            );
          }
          expect(tester.takeException(), isNull, reason: '$role/$id');
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }
      },
    );
  }

  testWidgets(
    'owner legacy account deep links resolve to local owner, not Shops services',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      for (final id in [
        'account',
        'accountCloud',
        'subscription',
        'cloudSync',
      ]) {
        await tester.pumpWidget(_host('owner', page: id));
        await _settle(tester);
        expect(find.byType(LocalOwnerTab), findsOneWidget, reason: id);
        expect(find.byType(PosServicesPage), findsNothing, reason: id);
        expect(find.text('Cloud Sync'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }
    },
  );

  testWidgets('narrow window: the dropdown offers only permitted pages', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(700, 900));
    await tester.pumpWidget(_host('cashier'));
    await _settle(tester);

    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pump();
    expect(find.text('Shop'), findsNothing);
    expect(find.text('Language & appearance'), findsWidgets);
  });

  testWidgets('the sidebar groups settings by what they are for', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1400));
    await tester.pumpWidget(_host('owner'));
    await _settle(tester);

    final headers = [
      for (final h in [
        'ACCOUNT',
        'SHOP',
        'PEOPLE & ACCESS',
        'RECEIPTS & DEVICES',
        'APP',
        'DATA',
      ])
        (h, tester.getTopLeft(find.text(h)).dy),
    ];
    // Each group sits below the one before it.
    for (var i = 1; i < headers.length; i++) {
      expect(
        headers[i].$2,
        greaterThan(headers[i - 1].$2),
        reason: headers[i].$1,
      );
    }
    // Pages are where the groups say.
    double y(String label) => tester.getTopLeft(find.text(label)).dy;
    expect(y('POS account and plans'), greaterThan(headers[0].$2));
    expect(y('POS account and plans'), lessThan(headers[1].$2));
    expect(find.text('Cloud Sync'), findsNothing);
    expect(find.text('Plan & billing'), findsNothing);
    expect(y('Local Employees'), greaterThan(headers[2].$2));
    expect(y('Security & Access'), lessThan(headers[3].$2));
    expect(y('POS & products'), lessThan(headers[2].$2));
  });

  testWidgets(
    'old links to language, appearance and fonts open that tab of the App page',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      for (final (page, tab) in [
        ('language', 'Language'),
        ('appearance', 'Appearance'),
        ('fonts', 'Font Settings'),
      ]) {
        await tester.pumpWidget(_host('owner', page: page));
        await _settle(tester);
        final selected =
            tester.widget<TabBar>(find.byType(TabBar)).controller ??
            DefaultTabController.of(tester.element(find.byType(TabBar)));
        final index = [
          'Language',
          'Appearance',
          'Font Settings',
          'Updates',
        ].indexOf(tab);
        expect(selected.index, index, reason: page);
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets('the drawer groups the shop menu the same way as the web', (
    tester,
  ) async {
    // AppSidebar decides wide or narrow from the window (MediaQuery), not the
    // surface: a tall, wide window shows every group's labels.
    tester.view.physicalSize = const Size(1400, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        'owner',
        home: const Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [AppSidebar(currentRoute: Routes.dashboard)],
          ),
        ),
      ),
    );
    await _settle(tester);

    double drawerY(String text) {
      expect(find.text(text), findsOneWidget, reason: text);
      return tester.getTopLeft(find.text(text)).dy;
    }

    final order = [
      'OVERVIEW',
      'SALES',
      'CATALOG',
      'CUSTOMERS',
      'STOCK',
      'MONEY & REPORTS',
      'SHOP',
    ];
    for (var i = 1; i < order.length; i++) {
      expect(
        drawerY(order[i]),
        greaterThan(drawerY(order[i - 1])),
        reason: order[i],
      );
    }
    // Items sit under their group.
    expect(
      drawerY('Orders'),
      inInclusiveRange(drawerY('SALES'), drawerY('CATALOG')),
    );
    expect(
      drawerY('Restock'),
      inInclusiveRange(drawerY('STOCK'), drawerY('MONEY & REPORTS')),
    );
    expect(
      drawerY('Expiry'),
      inInclusiveRange(drawerY('STOCK'), drawerY('MONEY & REPORTS')),
    );
    expect(
      drawerY('Tax & exports'),
      inInclusiveRange(drawerY('MONEY & REPORTS'), drawerY('SHOP')),
    );
    expect(
      drawerY('Expenses'),
      inInclusiveRange(drawerY('MONEY & REPORTS'), drawerY('SHOP')),
    );
    expect(drawerY('Help center'), greaterThan(drawerY('SHOP')));
  });

  test('settings ids resolve to the page that holds them', () {
    expect(resolveSettingsPage(null).page, SettingsPages.localOwner);
    for (final id in ['account', 'accountCloud', 'subscription', 'cloudSync']) {
      expect(
        resolveSettingsPage(id).page,
        SettingsPages.localOwner,
        reason: id,
      );
    }
    expect(
      resolveSettingsPage(SettingsPages.posServices).page,
      SettingsPages.posServices,
    );
    expect(resolveSettingsPage('branding').page, SettingsPages.shop);
    expect(resolveSettingsPage('fonts'), (
      page: SettingsPages.app,
      appTab: 'fonts',
    ));
    expect(resolveSettingsPage('language').page, SettingsPages.app);
    expect(resolveSettingsPage('appearance').appTab, 'appearance');
    expect(resolveSettingsPage('backup'), (page: 'backup', appTab: null));
    expect(resolveSettingsPage('others').page, SettingsPages.others);
  });
}
