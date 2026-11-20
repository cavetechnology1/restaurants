import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/accounts/identity_build_policy.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/analytics_service.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_paid_runtime.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.directory);
  final String directory;
  @override
  Future<String?> getApplicationSupportPath() async => directory;
}

void main() {
  late Directory directory;
  late Fixture fixture;
  late CloudPaidRuntime runtime;
  late ProviderContainer container;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('paid_employee_sqlite_');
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
    fixture = Fixture(
      scope: CloudPaidScope(
        targetBinding: target.binding,
        organization: 'org',
        product: 'restaurants',
        instance: 'installation',
      ),
    );
    await fixture.init();
    runtime = CloudPaidRuntime.configured(
      profile: CloudNativeProfile.qualifiedRelease(
        target: target,
        qualificationSha256: 'b' * 64,
        targetBinding: target.binding,
      ),
      trust: fixture.trust,
      store: fixture.store,
      product: 'restaurants',
    );
    container = ProviderContainer(
      overrides: [cloudPaidRuntimeProvider.overrideWithValue(runtime)],
    );
    await container
        .read(authServiceProvider)
        .completeFirstRunSetup(
          displayName: 'Fictional Owner',
          username: 'owner',
          password: 'fictional-password',
          shopName: 'Fictional Shop',
        );
  });
  tearDown(() async {
    container.dispose();
    runtime.dispose();
    await AppDatabase.instance.close();
    await directory.delete(recursive: true);
  });
  Future<void> add(String name, {String role = 'cashier'}) => container
      .read(authServiceProvider)
      .createUser(
        username: name,
        displayName: name,
        role: role,
        password: 'password',
      );
  Future<void> install({int cashiers = 2}) async {
    expect(
      await runtime.authority.acceptDelivery(
        scope: fixture.scope,
        challenge: fixture.challenge(),
        started: fixture.store.sample,
        delivery: await fixture.delivery(cashiers: cashiers),
        isCurrent: () => true,
      ),
      isTrue,
    );
  }

  test(
    'production analytics keeps period reports and requires a fresh lease for lifetime in Cloud customer edition',
    () async {
      final analytics = container.read(analyticsServiceProvider);
      final range = SavedDateRange.trailingDays(DateTime(2026, 11, 20), 7);
      await analytics.recordedSavedDatePeriod(range);
      expect(fixture.store.calls, 0);
      if (!IdentityBuildPolicy.cloudCustomer) {
        await analytics.recordedLeaders();
        expect(fixture.store.calls, 0);
        return;
      }
      await expectLater(
        analytics.recordedLeaders(),
        throwsA(isA<FullOfflineAnalyticsRequired>()),
      );
      await install();
      await expectLater(
        analytics.recordedLeaders(),
        throwsA(isA<FullOfflineAnalyticsRequired>()),
      );
      final payload = fixture.payload(revision: 2)
        ..['features'] = [cloudFullOfflineCapability];
      final nonce = paidEncode(List.filled(32, 6));
      expect(
        await runtime.authority.acceptDelivery(
          scope: fixture.scope,
          challenge: fixture.challenge(nonce: nonce),
          started: fixture.store.sample,
          delivery: await fixture.delivery(
            revision: 2,
            leasePayload: payload,
            nonce: nonce,
          ),
          isCurrent: () => true,
        ),
        isTrue,
      );
      await analytics.recordedLeaders();
      await runtime.authority.pause();
      await expectLater(
        analytics.recordedLeaders(),
        throwsA(isA<FullOfflineAnalyticsRequired>()),
      );
      await analytics.recordedSavedDatePeriod(range);
    },
  );

  test(
    'production auth provider shares one license service; first employee is zero paid IO',
    () async {
      expect(
        identical(
          container.read(localLicenseServiceProvider),
          container.read(localLicenseServiceProvider),
        ),
        isTrue,
      );
      expect(fixture.store.calls, 0);
      await add('free_employee');
      expect(fixture.store.calls, 0);
      expect(
        (await container.read(authServiceProvider).listUsers())
            .where((u) => u.isActive)
            .length,
        2,
      );
      await expectLater(add('extra_without_delivery'), throwsStateError);
      expect((await container.read(authServiceProvider).listUsers()).length, 2);
    },
  );
  test(
    'finite TOTAL paid allowance includes extra owners and all other active roles',
    () async {
      await add('extra_owner', role: 'owner');
      expect(fixture.store.calls, 0);
      await install(cashiers: 2);
      await add('manager', role: 'manager');
      await expectLater(add('third_employee'), throwsStateError);
      final users = await container.read(authServiceProvider).listUsers();
      expect(users.where((u) => u.isActive).length, 3);
      expect(users.where((u) => u.role == 'owner').length, 2);
    },
  );
  test(
    'deactivation preserves records; reactivation rechecks current paid allowance',
    () async {
      await add('free_employee');
      await install(cashiers: 2);
      await add('paid_employee');
      final auth = container.read(authServiceProvider),
          paid = (await container.read(authServiceProvider).listUsers())
              .singleWhere((u) => u.username == 'paid_employee');
      await auth.updateUser(paid.id, isActive: false);
      await runtime.authority.pause();
      await expectLater(
        auth.updateUser(paid.id, isActive: true),
        throwsStateError,
      );
      final row = (await auth.listUsers()).singleWhere((u) => u.id == paid.id);
      expect(row.isActive, isFalse);
      expect(await auth.login('free_employee', 'password'), isNotNull);
      expect((await auth.listUsers()).length, 3);
    },
  );
  test(
    'two concurrent additions cannot consume the same final paid seat',
    () async {
      await add('free_employee');
      await install(cashiers: 2);
      final outcomes = await Future.wait(
        ['one', 'two'].map((name) async {
          try {
            await add(name);
            return true;
          } on StateError {
            return false;
          }
        }),
      );
      expect(outcomes.where((v) => v).length, 1);
      expect(
        (await container.read(authServiceProvider).listUsers())
            .where((u) => u.isActive)
            .length,
        3,
      );
    },
  );
  test(
    'clock reboot/expiry hold new paid additions without disabling existing employees',
    () async {
      await add('free_employee');
      await install(cashiers: 3);
      await add('existing_paid');
      fixture.store.sample = CloudPaidClockSample(
        boot: '11234567-89ab-cdef-0123-456789abcdef',
        continuousMs: 5,
      );
      await expectLater(add('blocked'), throwsStateError);
      final auth = container.read(authServiceProvider);
      expect(await auth.login('existing_paid', 'password'), isNotNull);
      final free = (await auth.listUsers()).singleWhere(
        (u) => u.username == 'free_employee',
      );
      await auth.updateUser(free.id, isActive: false);
      final paid = (await auth.listUsers()).singleWhere(
        (u) => u.username == 'existing_paid',
      );
      await auth.updateUser(paid.id, isActive: false);
      await add('replacement_free');
      expect((await auth.listUsers()).where((u) => u.isActive).length, 2);
    },
  );
}
