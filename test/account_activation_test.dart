import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/accounts/canonical_account_profile.dart';
import 'support/canonical_profile_fixture.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/settings/widgets/account_tab.dart';
import 'package:cave_restaurants/features/settings/settings_screen.dart';
import 'package:cave_restaurants/features/settings/widgets/local_owner_tab.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_native_services_page.dart';
import 'package:cave_restaurants/features/shared/profile_ui.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Cloud extends CloudSyncService {
  _Cloud(this.license, this.token);
  final LicenseService license;
  final String token;
  bool activate = true, profileFails = false;
  CanonicalAccountProfile? canonicalResult;
  Completer<CanonicalAccountProfile?>? canonicalReady;
  final invalidations = StreamController<String>.broadcast(sync: true);
  int canonicalReads = 0;
  @override
  Stream<String> get accountProfileInvalidations => invalidations.stream;
  @override
  Future<CanonicalAccountProfile?> fetchCanonicalAccountProfile() async {
    canonicalReads++;
    final pending = canonicalReady;
    canonicalReady = null;
    return pending == null ? canonicalResult : pending.future;
  }

  Completer<void>? profileReady;
  int activations = 0, legacyProfileCalls = 0, signOuts = 0;
  String? linkedEmail = 'owner@example.test';
  @override
  Future<String?> getLinkedEmail() async => linkedEmail;
  @override
  Future<void> unlinkAccount() async {
    signOuts++;
    linkedEmail = null;
  }

  @override
  Future<bool> refreshRegistration() async {
    activations++;
    return activate && await license.cacheRegistration(token);
  }

  @override
  Future<void> ensureUserProfile() async {
    legacyProfileCalls++;
    await profileReady?.future;
    if (profileFails) throw StateError('Profile unavailable');
  }

  @override
  Future<AccountIdentity?> fetchAccountIdentity() async {
    legacyProfileCalls++;
    return const AccountIdentity(providers: ['password'], emailVerified: true);
  }

  @override
  Future<({Map<String, dynamic>? user, String? error})>
  fetchAccountDetails() async {
    legacyProfileCalls++;
    return (
      user: {
        'displayName': 'Legacy user',
        'displayNameAr': 'اسم قديم',
        'phoneNumber': '555-OLD',
        'photoURL': 'https://legacy.invalid/avatar',
      },
      error: null,
    );
  }

  @override
  Future<({bool success, String? displayName, String? photoUrl, String? error})>
  fetchAccountProfile() async {
    legacyProfileCalls++;
    return (
      success: true,
      displayName: 'Legacy Auth name',
      photoUrl: 'https://legacy.invalid/auth-avatar',
      error: null,
    );
  }
}

Future<void> _settleIo(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture =
      jsonDecode(File('test/fixtures/registration.json').readAsStringSync())
          as Map<String, dynamic>;
  late Directory root;
  late LicenseService license;
  late _Cloud cloud;
  late ProviderContainer container;
  late StreamController<bool> connectivity;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('cave_account_activation_');
    // A clock of its own per test: the shared one keeps a queue of reads, and
    // one left pending when a test's database closes would block every later
    // test that asks the license for its status.
    TrustedClock.instanceOverride = TrustedClock();
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    await prefs.setString('pos_installation_id', fixture['installationId']);
    license = LicenseService(verificationKey: fixture['publicKey']);
    expect((await license.localLimits())['products'], 0);
    cloud = _Cloud(license, fixture['token']);
    connectivity = StreamController<bool>.broadcast();
    container = ProviderContainer(
      overrides: [
        cloudSyncServiceProvider.overrideWithValue(cloud),
        localStorageHealthProvider.overrideWith((_) => Stream.value(null)),
        silentUpdateCheckProvider.overrideWith((_) async => null),
        // The page shows the license, whose provider keeps a minute timer.
        licenseStatusProvider.overrideWith((_) => const Stream.empty()),
        // The connected-shop card reads the profile: no database timers here.
        shopProfileProvider.overrideWith(
          (_) async =>
              const ShopProfile(name: 'Test Shop', baseCurrency: 'USD'),
        ),
        cloudSyncLinkedShopIdProvider.overrideWith((_) async => 'test-shop'),
        cloudSyncLinkedShopNameProvider.overrideWith((_) async => 'Test Shop'),
        currentUserProvider.overrideWith(
          (_) => const UserSession(
            id: 1,
            username: 'owner',
            displayName: 'Owner',
            role: 'owner',
          ),
        ),
        isOnlineProvider.overrideWith((_) => connectivity.stream),
        // Use the fixture's public key, but keep signed verification and real
        // SQLite storage. Email alone must not unlock extra employee allowances.
        localCapacityProvider.overrideWith((ref) async {
          ref.watch(posLicenseProvider);
          return license.localLimits();
        }),
      ],
    );
  });
  tearDown(() async {
    TrustedClock.instanceOverride?.stop();
    TrustedClock.instanceOverride = null;
    container.dispose();
    await cloud.invalidations.close();
    await connectivity.close();
    await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });

  Future<void> mount(WidgetTester tester, {String locale = 'en'}) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: supportedLocales,
          home: const Scaffold(body: AccountTab()),
        ),
      ),
    );
    await _settleIo(tester);
  }

  testWidgets(
    'loading connectivity does not skip optional activation; catalog stays unlimited',
    (tester) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (_, ref, _) {
              ref.watch(localCapacityProvider);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await _settleIo(tester);
      expect(container.read(localCapacityProvider).valueOrNull?['products'], 0);
      await mount(tester);
      expect(cloud.activations, greaterThan(0));
      expect(find.text('Cave Account'), findsOneWidget);
      expect(find.text('owner@example.test'), findsNothing);
      expect(cloud.legacyProfileCalls, 0);
      expect(find.text('Unlock unlimited local records'), findsNothing);
      expect(find.text('Unlimited local records'), findsOneWidget);
      expect(container.read(localCapacityProvider).valueOrNull?['products'], 0);
      // Activated: no cap on local products. The limits come from the real
      // license.localLimits() through localCapacityProvider above; calling the
      // license again from runAsync would wait on the trusted clock's queue,
      // which still holds reads started inside the fake-async zone.
      expect(
        limitAllowsCreation(
          container.read(localCapacityProvider).valueOrNull?['products'],
          1000,
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets(
    'offline sign-in retries automatically when connectivity returns',
    (tester) async {
      container.read(isOnlineProvider);
      connectivity.add(false);
      await tester.pump();
      await mount(tester);
      expect(cloud.activations, 0);
      expect(find.text('Activate unlimited local records'), findsNothing);
      expect(find.text('Sign in with Cave'), findsNothing);
      connectivity.add(true);
      await _settleIo(tester);
      expect(cloud.activations, greaterThan(0));
      expect(container.read(localCapacityProvider).valueOrNull?['products'], 0);
      expect(find.text('Activate unlimited local records'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets(
    'legacy profile reads and writes are not needed for verified activation',
    (tester) async {
      cloud.profileFails = true;
      await mount(tester);
      expect(container.read(localCapacityProvider).valueOrNull?['products'], 0);
      expect(find.text('Unlock unlimited local records'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(cloud.legacyProfileCalls, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets('a stalled legacy profile lookup is never started', (
    tester,
  ) async {
    cloud.profileReady = Completer<void>();
    await mount(tester);
    expect(container.read(localCapacityProvider).valueOrNull?['products'], 0);
    expect(find.text('Activate unlimited local records'), findsNothing);
    expect(find.text('Unlimited local records'), findsOneWidget);
    cloud.profileReady!.complete();
    await _settleIo(tester);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(seconds: 45)));

  testWidgets(
    'failed optional activation never limits the local catalog and refresh can retry',
    (tester) async {
      cloud.activate = false;
      await mount(tester);
      expect(find.text('Activate unlimited local records'), findsNothing);
      expect(find.textContaining('have not been activated'), findsNothing);
      expect(find.text('Create a free Cave account'), findsNothing);
      expect(container.read(localCapacityProvider).valueOrNull?['products'], 0);
      cloud.activate = true;
      await tester.tap(find.widgetWithText(OutlinedButton, 'Refresh').first);
      await _settleIo(tester);
      expect(container.read(localCapacityProvider).valueOrNull?['products'], 0);
      expect(find.text('Activate unlimited local records'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets('refresh and browser return never display legacy personal data', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Refresh').first);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _settleIo(tester);
    expect(cloud.activations, greaterThan(1));
    expect(cloud.legacyProfileCalls, 0);
    for (final value in [
      'Legacy user',
      'Legacy Auth name',
      'اسم قديم',
      '555-OLD',
      'owner@example.test',
    ]) {
      expect(find.text(value), findsNothing);
    }
    final header = tester.widget<ProfileHeader>(find.byType(ProfileHeader));
    expect(header.avatar, isA<Icon>());
    expect(header.title, 'Cave Account');
    expect(
      find.text(
        'Your Cave Accounts profile is unavailable in this app. Open Cave Accounts to view or update it.',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'offline refresh preserves shop display without personal fallback',
    (tester) async {
      await mount(tester);
      connectivity.add(false);
      await _settleIo(tester);
      final activations = cloud.activations;
      await tester.tap(find.widgetWithText(OutlinedButton, 'Refresh').first);
      await _settleIo(tester);
      expect(cloud.activations, activations);
      expect(cloud.legacyProfileCalls, 0);
      expect(find.text('Test Shop'), findsOneWidget);
      expect(
        find.text(
          'You are offline. Your personal profile is unavailable. Local sales and saved shop information remain available.',
        ),
        findsOneWidget,
      );
      expect(container.read(localCapacityProvider).valueOrNull?['products'], 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'real Restaurants account state never exposes legacy browser management',
    (tester) async {
      const packageChannel = MethodChannel(
        'dev.fluttercommunity.plus/package_info',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        packageChannel,
        (_) async => {
          'appName': 'Cave Restaurants',
          'packageName': 'technology.cave.restaurants',
          'version': '1.0.0',
          'buildNumber': '1',
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          packageChannel,
          null,
        ),
      );
      var launches = 0;
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'launch') launches++;
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      // Current navigation resolves the retired account deep-link to native
      // local ownership, never the old account-management browser fallback.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: const [AppLocalizations.delegate],
            supportedLocales: supportedLocales,
            home: const SettingsScreen(initialPage: SettingsPages.account),
          ),
        ),
      );
      await _settleIo(tester);
      expect(find.byType(LocalOwnerTab), findsOneWidget);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: const [AppLocalizations.delegate],
            supportedLocales: supportedLocales,
            home: const SettingsScreen(initialPage: SettingsPages.posServices),
          ),
        ),
      );
      await _settleIo(tester);
      expect(find.byType(CloudNativeServicesPage), findsOneWidget);
      expect(find.byType(AccountTab), findsNothing);
      expect(find.text('Manage Cave account in browser'), findsNothing);
      expect(launches, 0);
      expect(cloud.activations, 0);
      expect(cloud.canonicalReads, 0);
      expect(cloud.legacyProfileCalls, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('cancel and confirm sign-out cannot retain a personal profile', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.text('Sign Out'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(cloud.signOuts, 0);
    expect(find.byType(ProfileHeader), findsOneWidget);
    await tester.tap(find.text('Sign Out'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
    await _settleIo(tester);
    expect(cloud.signOuts, 1);
    expect(find.byType(ProfileHeader), findsNothing);
    expect(cloud.legacyProfileCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('only the canonical projection supplies personal names', (
    tester,
  ) async {
    cloud.canonicalResult = await tester.runAsync<CanonicalAccountProfile?>(
      () => syntheticProfile(),
    );
    await mount(tester);
    expect(find.text('Canonical Owner'), findsWidgets);
    expect(find.text('الاسم المركزي'), findsWidgets);
    expect(find.text('owner@example.test'), findsNothing);
    expect(cloud.legacyProfileCalls, 0);
    expect(find.text('Test Shop'), findsOneWidget);
    expect(container.read(localCapacityProvider).valueOrNull?['products'], 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a pending or failed refresh clears the prior canonical profile',
    (tester) async {
      cloud.canonicalResult = await tester.runAsync<CanonicalAccountProfile?>(
        () => syntheticProfile(),
      );
      await mount(tester);
      expect(find.text('Canonical Owner'), findsWidgets);
      final pending = Completer<CanonicalAccountProfile?>();
      cloud.canonicalReady = pending;
      cloud.canonicalResult = null;
      await tester.tap(find.widgetWithText(OutlinedButton, 'Refresh').first);
      await tester.pump();
      expect(find.text('Canonical Owner'), findsNothing);
      pending.complete(null);
      await _settleIo(tester);
      expect(find.text('Canonical Owner'), findsNothing);
      expect(find.textContaining('profile is unavailable'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'offline and background transitions clear canonical names immediately',
    (tester) async {
      cloud.canonicalResult = await tester.runAsync<CanonicalAccountProfile?>(
        () => syntheticProfile(),
      );
      await mount(tester);
      expect(find.text('Canonical Owner'), findsWidgets);
      connectivity.add(false);
      await tester.pump();
      expect(container.read(isOnlineProvider).valueOrNull, false);
      await tester.pump();
      expect(find.text('Canonical Owner'), findsNothing);
      expect(find.text('Test Shop'), findsOneWidget);
      connectivity.add(true);
      await _settleIo(tester);
      expect(find.text('Canonical Owner'), findsWidgets);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('Canonical Owner'), findsNothing);
      cloud.canonicalResult = null;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settleIo(tester);
      expect(find.text('Canonical Owner'), findsNothing);
      expect(cloud.legacyProfileCalls, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('session changes clear an already visible canonical profile', (
    tester,
  ) async {
    cloud.canonicalResult = await tester.runAsync<CanonicalAccountProfile?>(
      () => syntheticProfile(),
    );
    await mount(tester);
    expect(find.text('Canonical Owner'), findsWidgets);
    cloud.invalidations.add('restaurants-unconfigured');
    await tester.pump();
    expect(find.text('Canonical Owner'), findsNothing);
    expect(find.text('Test Shop'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a session change during a read suppresses the late profile', (
    tester,
  ) async {
    final profile = await tester.runAsync<CanonicalAccountProfile?>(
      () => syntheticProfile(),
    );
    final pending = Completer<CanonicalAccountProfile?>();
    cloud.canonicalReady = pending;
    await mount(tester);
    expect(cloud.canonicalReads, 1);
    cloud.invalidations.add('restaurants-unconfigured');
    pending.complete(profile);
    await _settleIo(tester);
    expect(cloud.canonicalReads, greaterThan(1));
    expect(find.text('Canonical Owner'), findsNothing);
    expect(cloud.legacyProfileCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('canonical display expires without extending source session', (
    tester,
  ) async {
    cloud.canonicalResult = await tester.runAsync<CanonicalAccountProfile?>(
      () => syntheticProfile(lifetimeMs: 1000),
    );
    await mount(tester);
    expect(find.text('Canonical Owner'), findsWidgets);
    final reads = cloud.canonicalReads;
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Canonical Owner'), findsNothing);
    expect(cloud.canonicalReads, reads);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a background-mounted Account view does not request a personal profile',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      cloud.canonicalResult = await tester.runAsync<CanonicalAccountProfile?>(
        () => syntheticProfile(),
      );
      await mount(tester);
      expect(cloud.canonicalReads, 0);
      expect(find.text('Canonical Owner'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('canonical names render in the Arabic account layout', (
    tester,
  ) async {
    cloud.canonicalResult = await tester.runAsync<CanonicalAccountProfile?>(
      () => syntheticProfile(),
    );
    await mount(tester, locale: 'ar');
    expect(find.text('الاسم المركزي'), findsWidgets);
    expect(
      Directionality.of(tester.element(find.byType(ProfileHeader))),
      TextDirection.rtl,
    );
    expect(cloud.legacyProfileCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final locale in ['en', 'ar']) {
    testWidgets(
      'rejected legacy proof leaves offline catalog unlimited and sign-out translated ($locale)',
      (tester) async {
        expect(
          await tester.runAsync(
            () => license.cacheRegistration(fixture['token']),
          ),
          isFalse,
          reason: 'A signed POS proof must not activate Restaurants',
        );
        container.invalidate(localCapacityProvider);
        container.read(isOnlineProvider);
        connectivity.add(false);
        await tester.pump();
        await mount(tester, locale: locale);
        expect(cloud.activations, 0);
        expect(cloud.legacyProfileCalls, 0);
        expect(
          find.text(
            locale == 'en'
                ? 'Your personal profile is managed in Cave Accounts.'
                : 'تُدار بيانات ملفك الشخصي في حسابات كهف.',
          ),
          findsOneWidget,
        );
        expect(
          container.read(localCapacityProvider).valueOrNull?['products'],
          0,
        );
        expect(find.text('accountSignOutTitle'), findsNothing);
        final signOut = locale == 'en' ? 'Sign Out' : 'تسجيل الخروج';
        expect(find.text(signOut), findsOneWidget);
        await tester.tap(find.text(signOut));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(AlertDialog, signOut), findsOneWidget);
        expect(find.text('accountSignOutTitle'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      timeout: const Timeout(Duration(seconds: 45)),
    );
  }
}
