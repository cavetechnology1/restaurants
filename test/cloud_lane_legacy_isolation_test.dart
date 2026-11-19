import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/accounts/identity_build_policy.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_paid_runtime.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  // Ephemeral fixture authority for the retained Restaurants legacy-domain
  // parser. Copied POS registration is intentionally foreign and stays denied.
  final pair = CryptoUtils.generateRSAKeyPair();
  const installation = 'fictional-restaurants-cloud-lane';
  final body = base64Url.encode(
    utf8.encode(
      jsonEncode({
        'schemaVersion': 1,
        'issuer': 'restaurants-unconfigured',
        'audience': 'cave-restaurants',
        'purpose': 'registration',
        'accountId': 'owner',
        'installationId': installation,
        'edition': 'registeredFree',
      }),
    ),
  );
  final signed = <String, String>{
    'publicKey': CryptoUtils.encodeRSAPublicKeyToPem(
      pair.publicKey as RSAPublicKey,
    ),
    'installationId': installation,
    'token':
        '$body.${base64Url.encode(CryptoUtils.rsaSign(pair.privateKey as RSAPrivateKey, Uint8List.fromList(utf8.encode(body)), algorithmName: 'SHA-256/RSA'))}',
  };
  late Directory directory;
  late ProviderContainer container;
  late LicenseService legacy;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'fictional-cloud-license-lane-',
    );
    PathProviderPlatform.instance = _Paths(directory.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    final prefs = PreferencesService();
    await prefs.setString(
      'pos_installation_id',
      signed['installationId'] as String,
    );
    legacy = LicenseService(verificationKey: signed['publicKey'] as String);
    expect(await legacy.cacheRegistration(signed['token'] as String), isTrue);
    await prefs.setString(
      'pos_license_cached_token',
      'retained-opaque-paid-cache-bytes',
    );
    container = ProviderContainer();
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
    await AppDatabase.instance.close();
    await directory.delete(recursive: true);
  });
  Future<List<Map<String, Object?>>> retained([
    String table = 'app_settings',
  ]) => AppDatabase.instance.db.rawQuery(
    "SELECT key,value FROM $table WHERE key IN ('pos_installation_id','pos_registration_token','pos_license_cached_token') ORDER BY key",
  );
  test(
    'selected edition preserves valid signed legacy-domain fixture verification and exact cache bytes without transferring its authority',
    () async {
      if (IdentityBuildPolicy.cloudCustomer) {
        IdentityBuildPolicy.verifyEntrypoint();
      }
      final before = await retained();
      expect(
        legacy.verifyRegistration(
          signed['token'] as String,
          signed['installationId'] as String,
        )?['accountId'],
        'owner',
      );
      expect(
        await legacy.isRegistered(),
        LicenseService.cloudLane ? isFalse : isTrue,
      );
      expect(
        (await legacy.localLimits())['cashiers'],
        LicenseService.cloudLane ? 1 : 3,
      );
      expect(await retained(), before);
      expect(container.read(cloudPaidRuntimeProvider).store, isNull);
      expect(
        await container.read(cloudPaidRuntimeProvider).support(),
        CloudPaidCapability.disabled,
      );
    },
  );
  test(
    'actual shared provider and AuthService paid-OFF lane cannot read legacy cache or clock to add an employee',
    () async {
      final before = await retained(), db = AppDatabase.instance.db;
      if (LicenseService.cloudLane) {
        // The real SQLite view is a read canary: any old license/registration or
        // trusted-clock preference lookup fails. Existing bytes are not deleted.
        await db.execute(
          'ALTER TABLE app_settings RENAME TO fixture_retained_settings',
        );
        await db.execute(
          "CREATE VIEW app_settings AS SELECT key,CASE WHEN key LIKE 'pos_license_%' OR key IN ('pos_registration_token','pos_installation_id') OR key LIKE 'tc_%' THEN json_extract('not-json', '\u0024') ELSE value END AS value FROM fixture_retained_settings",
        );
        await expectLater(
          db.query(
            'app_settings',
            where: 'key = ?',
            whereArgs: ['pos_registration_token'],
          ),
          throwsA(isA<Exception>()),
        );
      }
      try {
        final license = container.read(localLicenseServiceProvider);
        expect(
          identical(license, container.read(localLicenseServiceProvider)),
          isTrue,
        );
        if (LicenseService.cloudLane) {
          expect(await license.getCachedLicense(), isNull);
          expect(await license.isRegistered(), isFalse);
          expect((await license.status()).state, LicenseState.none);
          expect(
            (await container.read(localCapacityProvider.future))['cashiers'],
            1,
          );
          expect(await container.read(posLicenseProvider.future), isNull);
        }
        final auth = container.read(authServiceProvider);
        await auth.createUser(
          username: 'one_free_employee',
          displayName: 'Free Employee',
          role: 'cashier',
          password: 'password',
        );
        await expectLater(
          auth.createUser(
            username: 'blocked_extra',
            displayName: 'Extra',
            role: 'owner',
            password: 'password',
          ),
          throwsStateError,
        );
        expect((await auth.listUsers()).where((u) => u.isActive).length, 2);
        expect(
          await retained(
            LicenseService.cloudLane
                ? 'fixture_retained_settings'
                : 'app_settings',
          ),
          before,
        );
        expect(container.read(cloudPaidRuntimeProvider).store, isNull);
      } finally {
        if (LicenseService.cloudLane) {
          await db.execute('DROP VIEW app_settings');
          await db.execute(
            'ALTER TABLE fixture_retained_settings RENAME TO app_settings',
          );
        }
      }
    },
  );
  test(
    'legacy typed status cannot expand Cloud edition but old explicit mode semantics are retained',
    () {
      final now = DateTime.utc(2026, 11, 19),
          status = evaluateLicense(
            LicensePayload(
              licenseId: 'old',
              planId: 'old',
              planName: 'Historical verified-domain result',
              tier: 'common',
              limits: const {'cashiers': 10},
              expiresAt: now.add(const Duration(days: 30)),
              issuedAt: now,
            ),
            ClockHealth.ok(now),
          );
      expect(
        effectiveLocalLimits(status, registered: true)['cashiers'],
        LicenseService.cloudLane ? 1 : 10,
      );
      expect(
        effectiveLocalLimits(
          evaluateLicense(null, ClockHealth.ok(now)),
          registered: true,
        )['cashiers'],
        LicenseService.cloudLane ? 1 : 3,
      );
    },
  );
}
