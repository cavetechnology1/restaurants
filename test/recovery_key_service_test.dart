// The support-unlock path (last resort when an owner has lost both their
// local password and their offline recovery key) against a real temp
// database and a throwaway test key pair - never the real production key,
// generated fresh in setUpAll so this test never depends on or exposes any
// real secret.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/recovery_key_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  late RSAPrivateKey testPrivateKey;
  late String testPublicKeyPem;

  setUpAll(() {
    final pair = CryptoUtils.generateRSAKeyPair();
    testPrivateKey = pair.privateKey as RSAPrivateKey;
    testPublicKeyPem = CryptoUtils.encodeRSAPublicKeyToPem(
      pair.publicKey as RSAPublicKey,
    );
  });

  String signToken(Map<String, dynamic> payload, {RSAPrivateKey? withKey}) {
    final payloadB64 = base64Url
        .encode(utf8.encode(jsonEncode(payload)))
        .replaceAll('=', '');
    final signature = CryptoUtils.rsaSign(
      withKey ?? testPrivateKey,
      Uint8List.fromList(utf8.encode(payloadB64)),
      algorithmName: 'SHA-256/RSA',
    );
    final sigB64 = base64Url.encode(signature).replaceAll('=', '');
    return '$payloadB64.$sigB64';
  }

  late Directory tempDir;
  late RecoveryKeyService recovery;
  late AuthService auth;
  late PreferencesService prefs;
  late TrustedClock clock;
  late DateTime now;
  late String installId;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_support_unlock_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    prefs = PreferencesService();
    await prefs.ensureTable();

    now = DateTime.utc(2026, 1, 1, 12);
    clock = TrustedClock(clock: () => now, latestEvidence: () async => null);
    installId = await clock.installId();

    recovery = RecoveryKeyService(
      supportUnlockPublicKeyPemOverride: testPublicKeyPem,
    );
    auth = AuthService();
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test(
    'verified recovery replaces forgotten PIN access with the new owner password',
    () async {
      final ownerId = (await auth.mainOwner())!.id;
      await auth.configureLocalSignIn(
        ownerId: ownerId,
        mode: 'pin',
        pin: '1234',
      );
      final key = await recovery.ensureRecoveryKey(prefs);
      final changed = await recovery.resetOwnerPasswordWithRecoveryKey(
        prefs: prefs,
        auth: auth,
        providedKey: key,
        newPassword: 'new-owner-password',
      );
      expect(changed, isNotNull);
      expect(await auth.localSignInMode(), 'password');
      expect(await prefs.getBool('auth_bypass_enabled'), false);
      expect(
        (await auth.loginById(ownerId, 'new-owner-password'))?.id,
        ownerId,
      );
    },
  );

  Map<String, dynamic> validPayload({String? jti}) => {
    'installId': installId,
    'issuedAt': now.toIso8601String(),
    'expiresAt': now.add(const Duration(hours: 2)).toIso8601String(),
    'jti': jti ?? 'jti-1',
  };

  test(
    'a correctly signed token for this device unlocks and lets the owner sign in',
    () async {
      final token = signToken(validPayload());
      final result = await recovery.resetOwnerPasswordWithSupportToken(
        prefs: prefs,
        auth: auth,
        clock: clock,
        token: token,
        newPassword: 'brand-new-password-1',
      );
      expect(result, SupportUnlockOutcome.success);
      expect(await auth.login('admin', 'brand-new-password-1'), isNotNull);
    },
  );

  test('a token cannot be redeemed twice', () async {
    final token = signToken(validPayload());
    final first = await recovery.resetOwnerPasswordWithSupportToken(
      prefs: prefs,
      auth: auth,
      clock: clock,
      token: token,
      newPassword: 'first-password-1',
    );
    expect(first, SupportUnlockOutcome.success);

    final second = await recovery.resetOwnerPasswordWithSupportToken(
      prefs: prefs,
      auth: auth,
      clock: clock,
      token: token,
      newPassword: 'second-password-1',
    );
    expect(second, SupportUnlockOutcome.alreadyUsed);
    // The first reset's password must still be the one that works.
    expect(await auth.login('admin', 'first-password-1'), isNotNull);
  });

  test('a token issued for a different device is refused', () async {
    final token = signToken({
      ...validPayload(),
      'installId': 'some-other-devices-id',
    });
    final result = await recovery.resetOwnerPasswordWithSupportToken(
      prefs: prefs,
      auth: auth,
      clock: clock,
      token: token,
      newPassword: 'new-password-1',
    );
    expect(result, SupportUnlockOutcome.wrongDevice);
  });

  test(
    'an expired token is refused, even though its signature is valid',
    () async {
      final token = signToken({
        ...validPayload(),
        'expiresAt': now.subtract(const Duration(minutes: 1)).toIso8601String(),
      });
      final result = await recovery.resetOwnerPasswordWithSupportToken(
        prefs: prefs,
        auth: auth,
        clock: clock,
        token: token,
        newPassword: 'new-password-1',
      );
      expect(result, SupportUnlockOutcome.expired);
    },
  );

  test(
    'expiry is judged by the trusted clock, not a rolled-back OS date',
    () async {
      // The device's clock was rolled back after the token was issued (the
      // exact scenario TrustedClock exists for) - the token should still read
      // as expired because effectiveNow never goes backwards.
      now = now.add(const Duration(hours: 5));
      await clock.observe(); // records the high-water mark at +5h
      now = now.subtract(const Duration(hours: 4)); // rolled back to +1h

      final token = signToken({
        ...validPayload(),
        // "Issued" back at the original time, expiring 2h after that -
        // i.e. before the high-water mark the rollback can't erase.
        'expiresAt': now.subtract(const Duration(hours: 3)).toIso8601String(),
      });
      final result = await recovery.resetOwnerPasswordWithSupportToken(
        prefs: prefs,
        auth: auth,
        clock: clock,
        token: token,
        newPassword: 'new-password-1',
      );
      expect(result, SupportUnlockOutcome.expired);
    },
  );

  test('a token signed with the wrong private key is rejected', () async {
    final otherPair = CryptoUtils.generateRSAKeyPair();
    final token = signToken(
      validPayload(),
      withKey: otherPair.privateKey as RSAPrivateKey,
    );
    final result = await recovery.resetOwnerPasswordWithSupportToken(
      prefs: prefs,
      auth: auth,
      clock: clock,
      token: token,
      newPassword: 'new-password-1',
    );
    expect(result, SupportUnlockOutcome.invalidToken);
  });

  test(
    'a tampered payload (signature no longer matches) is rejected',
    () async {
      final token = signToken(validPayload());
      final parts = token.split('.');
      final tamperedPayload = base64Url
          .encode(
            utf8.encode(jsonEncode({...validPayload(), 'jti': 'jti-swapped'})),
          )
          .replaceAll('=', '');
      final tampered = '$tamperedPayload.${parts[1]}';

      final result = await recovery.resetOwnerPasswordWithSupportToken(
        prefs: prefs,
        auth: auth,
        clock: clock,
        token: tampered,
        newPassword: 'new-password-1',
      );
      expect(result, SupportUnlockOutcome.invalidToken);
    },
  );

  test('garbage input is rejected without throwing', () async {
    for (final bad in ['', 'not-a-token', 'a.b.c', 'a.b']) {
      final result = await recovery.resetOwnerPasswordWithSupportToken(
        prefs: prefs,
        auth: auth,
        clock: clock,
        token: bad,
        newPassword: 'new-password-1',
      );
      expect(result, SupportUnlockOutcome.invalidToken, reason: bad);
    }
  });

  test('a successful unlock rotates the recovery key too', () async {
    final oldKey = await recovery.ensureRecoveryKey(prefs);
    final token = signToken(validPayload());
    await recovery.resetOwnerPasswordWithSupportToken(
      prefs: prefs,
      auth: auth,
      clock: clock,
      token: token,
      newPassword: 'new-password-1',
    );
    final newKey = await prefs.getString(RecoveryKeyService.recoveryKeySetting);
    expect(newKey, isNot(oldKey));
  });
}
