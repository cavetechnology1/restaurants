import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_paid_runtime.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/features/auth/user_management_screen.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_paid_benefits_card.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.directory);
  final String directory;
  @override
  Future<String?> getApplicationSupportPath() async => directory;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform paths;
  late Fixture f;
  late CloudPaidRuntime runtime;
  late ProviderContainer container;
  var legacyReads = 0;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'paid_staff_presentation_',
    );
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    final target = CloudBackendTarget(
      project: 'fictional-cloud',
      database: '(default)',
      namespace: 'cloud_tenant_sets/fixture_paid_employees',
      publicOrigin: 'https://cloud.example.test',
      accountsOrigin: 'https://accounts.example.test',
      accountsAudience: 'https://accounts-api.example.test',
    );
    f = Fixture(
      scope: CloudPaidScope(
        targetBinding: target.binding,
        organization: 'org',
        product: 'restaurants',
        instance: 'installation',
      ),
    );
    await f.init();
    runtime = CloudPaidRuntime.configured(
      profile: CloudNativeProfile.qualifiedRelease(
        target: target,
        qualificationSha256: 'b' * 64,
        targetBinding: target.binding,
      ),
      trust: f.trust,
      store: f.store,
      product: 'restaurants',
    );
    legacyReads = 0;
    container = ProviderContainer(
      overrides: [
        cloudPaidRuntimeProvider.overrideWithValue(runtime),
        localCapacityProvider.overrideWith((_) async {
          legacyReads++;
          throw StateError(
            'Unsigned/sentinel capacity must not be read in signed lane',
          );
        }),
        cloudSyncLinkedEmailProvider.overrideWith((_) async {
          legacyReads++;
          throw StateError('Legacy identity must not be read');
        }),
        cloudCapacityProvider.overrideWith((_) async {
          legacyReads++;
          throw StateError('Legacy capacity must not be read');
        }),
      ],
    );
    final auth = container.read(authServiceProvider);
    await auth.completeFirstRunSetup(
      displayName: 'Fictional Owner',
      username: 'owner',
      password: 'fictional-password',
      shopName: 'Fictional Shop',
    );
    final owner = (await auth.mainOwner())!;
    container.read(currentUserProvider.notifier).state = UserSession(
      id: owner.id,
      username: owner.username,
      displayName: owner.displayName,
      role: 'owner',
    );
    await auth.createUser(
      username: 'free_employee',
      displayName: 'Free employee',
      role: 'cashier',
      password: 'fictional-password',
    );
  });
  tearDown(() async {
    container.dispose();
    runtime.dispose();
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = paths;
    await directory.delete(recursive: true);
  });
  Future<void> install(int total) async {
    expect(
      await runtime.authority.acceptDelivery(
        scope: f.scope,
        challenge: f.challenge(),
        started: f.store.sample,
        delivery: await f.delivery(cashiers: total),
        isCurrent: () => true,
      ),
      isTrue,
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
      if (find.text('Fictional Owner').evaluate().isNotEmpty) break;
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> mount(WidgetTester tester, String language) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(language),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const Scaffold(body: UserManagementScreen()),
        ),
      ),
    );
    await settle(tester);
  }

  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language signed staff screen counts all active employees except primary owner and rechecks paused allowance',
      (tester) async {
        await tester.runAsync(() async {
          await install(3);
          final auth = container.read(authServiceProvider);
          await auth.createUser(
            username: 'extra_owner',
            displayName: 'Second local owner',
            role: 'owner',
            password: 'fictional-password',
          );
          await auth.createUser(
            username: 'inactive',
            displayName: 'Inactive retained employee',
            role: 'cashier',
            password: 'fictional-password',
          );
          final inactive = (await auth.listUsers()).singleWhere(
            (u) => u.username == 'inactive',
          );
          await auth.updateUser(inactive.id, isActive: false);
          expect(await countActiveLocalEmployees(auth), 2);
        });
        await mount(tester, language);
        expect(
          find.textContaining(
            language == 'ar' ? 'الموظفون النشطون: 2 من 3' : '2 / 3',
          ),
          findsOneWidget,
        );
        expect(find.text('Fictional Owner'), findsOneWidget);
        expect(find.text('Second local owner'), findsOneWidget);
        expect(find.text('Inactive retained employee'), findsOneWidget);
        expect(legacyReads, 0);
        final before = await tester.runAsync(
          () => container.read(authServiceProvider).listUsers(),
        );
        await tester.runAsync(runtime.authority.pause);
        final check = find.widgetWithText(
          TextButton,
          language == 'ar'
              ? 'التحقق من صلاحية الموظفين'
              : 'Check employee allowance',
        );
        await tester.ensureVisible(check);
        await tester.tap(check);
        await settle(tester);
        expect(
          find.text(
            language == 'ar'
                ? 'العدد الإضافي للموظفين متوقف مؤقتاً'
                : 'Additional employee allowance paused',
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            language == 'ar' ? 'الموظفون النشطون: 2 من 3' : '2 / 3',
          ),
          findsNothing,
        );
        expect(
          (await tester.runAsync(
            () => container.read(authServiceProvider).listUsers(),
          ))!.map((u) => u.toMap()).toList(),
          before!.map((u) => u.toMap()).toList(),
        );
        await tester.runAsync(
          () => expectLater(
            container
                .read(authServiceProvider)
                .createUser(
                  username: 'rejected',
                  displayName: 'Rejected extra',
                  role: 'cashier',
                  password: 'fictional-password',
                ),
            throwsStateError,
          ),
        );
        expect(legacyReads, 0);
      },
    );
  }
  testWidgets(
    'signed finite zero never becomes unlimited and keeps the permanent first employee',
    (tester) async {
      await tester.runAsync(() => install(0));
      await mount(tester, 'en');
      expect(find.text('1 / 1 active employees'), findsOneWidget);
      expect(find.textContaining('unlimited'), findsNothing);
      expect(legacyReads, 0);
    },
  );
  testWidgets(
    'staff access label becomes stale at signed offline bound without automatic IO',
    (tester) async {
      await tester.runAsync(() => install(3));
      await mount(tester, 'en');
      expect(find.text('Employee allowance active'), findsOneWidget);
      final calls = f.store.calls;
      await tester.pump(const Duration(seconds: 21));
      expect(
        tester.widget<Text>(find.byKey(const Key('paid-access-status'))).data,
        'Check employee allowance',
      );
      expect(find.text('Employee allowance active'), findsNothing);
      expect(f.store.calls, calls);
      expect(legacyReads, 0);
    },
  );
}
