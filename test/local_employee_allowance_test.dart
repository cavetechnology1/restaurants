import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _License extends LicenseService {
  _License(String key) : super(verificationKey: key);
  // Capacity policy fixture only, not evidence of a valid Restaurants issuer.
  bool registered = true;
  @override
  Future<bool> isRegistered() async => registered;
  LicenseStatus? paid;
  @override
  Future<LicenseStatus> status() async => paid ?? await super.status();
}

void main() {
  final fixture =
      jsonDecode(File('test/fixtures/registration.json').readAsStringSync())
          as Map<String, dynamic>;
  late Directory root;
  late _License license;
  late AuthService auth;
  late PathProviderPlatform previousPaths;
  setUp(() async {
    previousPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('cave_employee_allowance_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    await prefs.setString('pos_installation_id', fixture['installationId']);
    license = _License(fixture['publicKey']);
    // POS registration fixtures are deliberately not accepted by Restaurants.
    auth = AuthService(license: license);
    if (await auth.mainOwner() == null) {
      await auth.createUser(
        username: 'local_owner',
        displayName: 'Owner',
        role: 'owner',
        password: 'owner-password',
      );
    }
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  Future<void> add(String name, {String role = 'cashier'}) => auth.createUser(
    username: name,
    displayName: name,
    role: role,
    password: 'employee-password',
  );

  test(
    'real Restaurants verifier rejects copied POS registration authority',
    () async {
      final real = LicenseService(verificationKey: fixture['publicKey']);
      expect(
        real.verifyRegistration(fixture['token'], fixture['installationId']),
        isNull,
      );
      expect(await real.cacheRegistration(fixture['token']), false);
      expect(await real.isRegistered(), false);
    },
  );
  test(
    'unregistered capacity retains one free employee without activation',
    () async {
      license.registered = false;
      await add('first');
      await expectLater(add('second'), throwsStateError);
    },
  );
  test(
    'synthetic registered capacity includes three employees and races cannot create a fourth',
    () async {
      await add('cashier');
      await add('manager', role: 'manager');
      Future<bool> attempt(String name) async {
        try {
          await add(name);
          return true;
        } on StateError {
          return false;
        }
      }

      final results = await Future.wait([attempt('third'), attempt('fourth')]);
      expect(results.where((ok) => ok).length, 1);
      final owner = await auth.mainOwner();
      expect(
        (await auth.listUsers())
            .where((u) => u.isActive && u.id != owner!.id)
            .length,
        3,
      );
      await expectLater(add('extra-owner', role: 'owner'), throwsStateError);
      final employee = (await auth.listUsers()).firstWhere(
        (u) => u.username == 'cashier',
      );
      await auth.updateUser(employee.id, role: 'owner');
      await expectLater(add('role-bypass'), throwsStateError);
      await auth.updateUser(employee.id, isActive: false);
      await add('replacement');
      await expectLater(
        auth.updateUser(employee.id, isActive: true),
        throwsStateError,
      );
      expect((await auth.mainOwner())!.id, owner!.id);
    },
  );

  test(
    'synthetic paid capacity expands the team and expiry keeps existing employees usable',
    () async {
      final now = DateTime.utc(2026, 10, 13);
      LicenseStatus status(int days) => evaluateLicense(
        LicensePayload(
          licenseId: 'paid',
          planId: 'growth',
          planName: 'Growth',
          tier: 'common',
          limits: const {'cashiers': 10},
          expiresAt: now.add(Duration(days: days)),
          issuedAt: now,
        ),
        ClockHealth.ok(now),
      );
      license.paid = status(30);
      for (var i = 0; i < 10; i++) {
        await add('employee_$i');
      }
      await expectLater(add('eleventh'), throwsStateError);
      license.paid = status(-8);
      final employee = (await auth.listUsers()).firstWhere(
        (u) => u.username == 'employee_9',
      );
      await auth.updateUser(employee.id, displayName: 'Still employed');
      expect(await auth.loginById(employee.id, 'employee-password'), isNotNull);
      await expectLater(add('after-expiry'), throwsStateError);
      await auth.updateUser(employee.id, isActive: false);
      await expectLater(
        auth.updateUser(employee.id, isActive: true),
        throwsStateError,
      );
      license.paid = status(30);
      await auth.updateUser(employee.id, isActive: true);
      expect((await auth.listUsers()).where((u) => u.isActive).length, 11);
    },
  );
}
