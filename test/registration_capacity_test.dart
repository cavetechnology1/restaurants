import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final foreign =
      jsonDecode(File('test/fixtures/registration.json').readAsStringSync())
          as Map<String, dynamic>;
  const installation = 'synthetic-restaurants-installation';
  late RSAPrivateKey privateKey;
  late LicenseService service;
  setUpAll(() {
    // Ephemeral test-only authority. Never a production signing credential.
    final pair = CryptoUtils.generateRSAKeyPair();
    privateKey = pair.privateKey as RSAPrivateKey;
    service = LicenseService(
      verificationKey: CryptoUtils.encodeRSAPublicKeyToPem(
        pair.publicKey as RSAPublicKey,
      ),
    );
  });
  Map<String, dynamic> registration() => {
    'schemaVersion': 1,
    'issuer': 'restaurants-unconfigured',
    'audience': 'cave-restaurants',
    'purpose': 'registration',
    'installationId': installation,
    'accountId': 'owner',
    'edition': 'registeredFree',
  };
  Map<String, dynamic> subscription() => {
    'schemaVersion': 1,
    'issuer': 'restaurants-unconfigured',
    'audience': 'cave-restaurants',
    'purpose': 'subscription',
    'licenseId': 'synthetic-license',
    'planId': 'synthetic-plan',
    'limits': {'cashiers': 10},
    'issuedAt': '2019-01-01T00:00:00Z',
    'expiresAt': '2020-01-01T00:00:00Z',
  };
  String sign(Map<String, dynamic> claims) {
    final body = base64Url.encode(utf8.encode(jsonEncode(claims)));
    final signature = CryptoUtils.rsaSign(
      privateKey,
      Uint8List.fromList(utf8.encode(body)),
      algorithmName: 'SHA-256/RSA',
    );
    return '$body.${base64Url.encode(signature)}';
  }

  test(
    'permanent scoped registration verifies offline for this installation',
    () {
      final token = sign(registration());
      expect(
        service.verifyRegistration(token, installation)?['accountId'],
        'owner',
      );
      expect(service.verifyRegistration(token, 'other'), isNull);
      expect(service.verifyAndParse(token), isNull);
    },
  );
  test('signed registration rejects each scope mismatch and expiration', () {
    for (final entry
        in {
          'schemaVersion': 2,
          'issuer': 'cave-shops',
          'audience': 'cave-pos',
          'purpose': 'subscription',
          'expiresAt': '2099-01-01',
        }.entries) {
      final claims = registration()..[entry.key] = entry.value;
      expect(
        service.verifyRegistration(sign(claims), installation),
        isNull,
        reason: entry.key,
      );
    }
    for (final key in ['schemaVersion', 'issuer', 'audience', 'purpose']) {
      expect(
        service.verifyRegistration(
          sign(registration()..remove(key)),
          installation,
        ),
        isNull,
        reason: 'missing $key',
      );
    }
    expect(
      service.verifyRegistration('${sign(registration())}x', installation),
      isNull,
    );
  });
  test(
    'foreign signed POS registration is rejected even with its matching key',
    () {
      final verifier = LicenseService(
        verificationKey: foreign['publicKey'] as String,
      );
      for (final key in [
        'token',
        'wrongAudience',
        'wrongPurpose',
        'expiring',
      ]) {
        expect(
          verifier.verifyRegistration(foreign[key], foreign['installationId']),
          isNull,
        );
      }
    },
  );
  test('paid proof requires all signed product scope fields', () {
    expect(
      service.verifyAndParse(sign(subscription()))?.licenseId,
      'synthetic-license',
    );
    for (final key in ['schemaVersion', 'issuer', 'audience', 'purpose']) {
      expect(
        service.verifyAndParse(sign(subscription()..remove(key))),
        isNull,
        reason: 'missing $key',
      );
    }
    for (final entry
        in {
          'schemaVersion': 2,
          'issuer': 'cave-shops',
          'audience': 'cave-pos',
          'purpose': 'registration',
        }.entries) {
      expect(
        service.verifyAndParse(sign(subscription()..[entry.key] = entry.value)),
        isNull,
        reason: entry.key,
      );
    }
    final legacy =
        subscription()
          ..remove('purpose')
          ..['issuer'] = 'cave-shops'
          ..['audience'] = 'cave-pos';
    expect(service.verifyAndParse(sign(legacy)), isNull);
    expect(service.verifyAndParse('${sign(subscription())}x'), isNull);
  });
  test('unconfigured runtime has no legacy or synthetic signing authority', () {
    final runtime = LicenseService();
    expect(runtime.verifyAndParse(sign(subscription())), isNull);
    expect(
      runtime.verifyRegistration(sign(registration()), installation),
      isNull,
    );
    expect(
      runtime.verifyRegistration(foreign['token'], foreign['installationId']),
      isNull,
    );
  });
  test(
    'rejected cache writes preserve local records and existing scoped proof',
    () async {
      final oldPaths = PathProviderPlatform.instance;
      final directory = await Directory.systemTemp.createTemp(
        'restaurants_license_isolation_',
      );
      PathProviderPlatform.instance = _Paths(directory.path);
      addTearDown(() async {
        await AppDatabase.instance.close();
        PathProviderPlatform.instance = oldPaths;
        await directory.delete(recursive: true);
      });
      await AppDatabase.instance.init();
      final prefs = PreferencesService();
      await prefs.setString('pos_installation_id', installation);
      await prefs.setString('synthetic-preserved-record', 'unchanged');
      final token = sign(subscription());
      final registered = sign(registration());
      expect(await service.cacheToken(token), true);
      expect(await service.cacheRegistration(registered), true);
      final before = await AppDatabase.instance.db.query(
        'app_settings',
        orderBy: 'key',
      );
      expect(
        await service.cacheToken(sign(subscription()..remove('purpose'))),
        false,
      );
      expect(await service.cacheRegistration(foreign['token']), false);
      expect(await LicenseService().cacheToken(token), false);
      expect(
        await AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
        before,
      );
      final expired = evaluateLicense(
        await service.getCachedLicense(),
        ClockHealth.ok(DateTime.utc(2026)),
      );
      expect(expired.state, LicenseState.expired);
      expect(effectiveLocalLimits(expired, registered: true)['products'], 0);
      expect(await prefs.getString('synthetic-preserved-record'), 'unchanged');
    },
  );
  test(
    'cold rejected proof and cached-proof reads never create an installation',
    () async {
      final oldPaths = PathProviderPlatform.instance;
      final directory = await Directory.systemTemp.createTemp(
        'restaurants_cold_registration_',
      );
      PathProviderPlatform.instance = _Paths(directory.path);
      addTearDown(() async {
        await AppDatabase.instance.close();
        PathProviderPlatform.instance = oldPaths;
        await directory.delete(recursive: true);
      });
      await AppDatabase.instance.init();
      final prefs = PreferencesService();
      await prefs.setString('synthetic-preserved-record', 'unchanged');
      final before = await AppDatabase.instance.db.query(
        'app_settings',
        orderBy: 'key',
      );
      expect(await service.cacheRegistration(foreign['token']), false);
      expect(await service.cacheRegistration(sign(registration())), false);
      expect(await LicenseService().cacheRegistration(foreign['token']), false);
      expect(await service.isRegistered(), false);
      expect(
        await AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
        before,
      );
      expect(await prefs.getString('pos_installation_id'), isNull);

      // A preexisting foreign cache is not permission to create identity either.
      await prefs.setString('pos_registration_token', foreign['token']);
      final cached = await AppDatabase.instance.db.query(
        'app_settings',
        orderBy: 'key',
      );
      expect(await service.isRegistered(), false);
      expect(
        await AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
        cached,
      );
      expect(await prefs.getString('pos_installation_id'), isNull);
    },
  );
  test('paid expiry keeps the registered baseline and existing records', () {
    final status = evaluateLicense(
      LicensePayload(
        licenseId: 'l',
        planId: 'p',
        planName: 'Growth',
        tier: 'common',
        limits: const {'products': 5000},
        expiresAt: DateTime.utc(2020),
        issuedAt: DateTime.utc(2019),
      ),
      ClockHealth.ok(DateTime.utc(2026)),
    );
    final limits = effectiveLocalLimits(status, registered: true);
    expect(limits['products'], 0);
    expect(limitAllowsCreation(limits['products'], 499), isTrue);
    expect(limitAllowsCreation(limits['products'], 500), isTrue);
    expect(limitAllowsCreation(limits['products'], 2000), isTrue);
  });
  test(
    'Free offline catalogs need no registration; existing employee allowances are preserved',
    () {
      final status = evaluateLicense(null, ClockHealth.ok(DateTime.utc(2026)));
      expect(effectiveLocalLimits(status, registered: false)['customers'], 0);
      expect(effectiveLocalLimits(status, registered: true)['customers'], 0);
      for (final registered in [false, true]) {
        final limits = effectiveLocalLimits(status, registered: registered);
        for (final resource in ['products', 'customers']) {
          expect(limits[resource], 0);
          for (final count in [0, 99, 100, 101, 100000]) {
            expect(limitAllowsCreation(limits[resource], count), isTrue);
          }
        }
      }
      expect(effectiveLocalLimits(status, registered: false)['cashiers'], 1);
      expect(effectiveLocalLimits(status, registered: true)['cashiers'], 3);
    },
  );
  test(
    'paid employee allowances apply only while the signed license is usable',
    () {
      final now = DateTime.utc(2026, 10, 13);
      LicenseStatus plan({
        int? employees = 10,
        int days = 30,
        bool configured = true,
      }) => evaluateLicense(
        LicensePayload(
          licenseId: 'paid',
          planId: 'growth',
          planName: 'Growth',
          tier: 'common',
          limits: {'products': 5000, if (configured) 'cashiers': employees},
          expiresAt: now.add(Duration(days: days)),
          issuedAt: now,
        ),
        ClockHealth.ok(now),
      );
      expect(effectiveLocalLimits(plan(), registered: true)['cashiers'], 10);
      expect(
        effectiveLocalLimits(plan(days: 1), registered: true)['cashiers'],
        10,
      );
      expect(
        effectiveLocalLimits(plan(days: -2), registered: true)['cashiers'],
        10,
      );
      expect(
        effectiveLocalLimits(plan(days: -8), registered: true)['cashiers'],
        3,
      );
      expect(
        effectiveLocalLimits(plan(days: -8), registered: false)['cashiers'],
        3,
      );
      expect(
        effectiveLocalLimits(
          plan(employees: null),
          registered: true,
        )['cashiers'],
        0,
      );
      expect(
        effectiveLocalLimits(plan(employees: 0), registered: true)['cashiers'],
        0,
      );
      expect(
        effectiveLocalLimits(plan(employees: 1), registered: true)['cashiers'],
        3,
      );
      expect(
        effectiveLocalLimits(
          plan(configured: false),
          registered: true,
        )['cashiers'],
        3,
      );
      expect(effectiveLocalLimits(plan(), registered: true)['products'], 0);
      final locked = LicenseStatus(
        state: LicenseState.clockVerifyRequired,
        license: plan().license,
        clock: ClockHealth.ok(now),
      );
      expect(effectiveLocalLimits(locked, registered: true)['cashiers'], 3);
    },
  );
}
