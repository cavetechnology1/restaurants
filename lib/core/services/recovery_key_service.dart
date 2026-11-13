import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';

import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

/// Why a self-service password reset failed, or that it succeeded - kept
/// distinct from a plain bool so the UI can say something more useful than
/// "invalid" (e.g. "this code was already used" vs "this code is for a
/// different device").
enum SupportUnlockOutcome {
  success,
  invalidToken,
  wrongDevice,
  expired,
  alreadyUsed,
  noOwnerAccount,
}

class RecoveryKeyService {
  static const String recoveryKeySetting = 'owner_recovery_key';

  // Public half of the RSA-2048 key pair generated for POS support-unlock
  // token signing (private key lives only in Firebase Secret Manager as
  // POS_UNLOCK_PRIVATE_KEY - see functions/posUnlock/posUnlockFunctions.js).
  // Deliberately a *separate* key pair from LicenseService's - a license-
  // signing compromise must never also unlock every shop's till, or vice
  // versa. Safe to embed: this can only ever verify signatures, never
  // create them.
  static const _supportUnlockPublicKeyPem = '''-----BEGIN PUBLIC KEY-----
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAxbQEECKgJ7C2JjCMkfhy
eug8xxbwg63zBcoqhxe+mIwP6OC4goUi5OjnS0KZS7hsHJrOaDvzd8DsybFIrt2Y
hoT0vdpfiigSWzyauiE+S78RIOybZ89Z9RYybCx8g9KvqUwD0N/2GYgyOncT//vd
hoCXc/92arIXHeTGQOV4GbqIlWkm7eLex7moydGswun58yGNWWNc+QyDgtKgmSrG
Jf9HsyrlSKnwrZdqpKcnQG6z0zkYusfcq5a4M4QQQns+kAJ3UV7EYCFxY/EuNRtt
/vqfpmCEy1D/iiNeBgHzCbJFy33IfKMtpsFk+c1P5vtCJV9lkZOfzXcnVMCrfNQt
gQIDAQAB
-----END PUBLIC KEY-----''';

  static const _kUsedTokenPrefix = 'support_unlock_used_';

  RecoveryKeyService({String? supportUnlockPublicKeyPemOverride})
    : _supportUnlockPublicKeyPemActive =
          supportUnlockPublicKeyPemOverride ?? _supportUnlockPublicKeyPem;

  /// Test-only override point (see test/recovery_key_service_test.dart) -
  /// the constructor above is the only way to set it, so production code
  /// always verifies against the real embedded key.
  final String _supportUnlockPublicKeyPemActive;

  static const String _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  final Random _random = Random.secure();

  String _generateCode() {
    String segment(int length) {
      final buffer = StringBuffer();
      for (var i = 0; i < length; i++) {
        buffer.write(_alphabet[_random.nextInt(_alphabet.length)]);
      }
      return buffer.toString();
    }

    return 'CAVE-${segment(4)}-${segment(4)}-${segment(4)}';
  }

  String _normalize(String input) {
    return input.toUpperCase().replaceAll('-', '').replaceAll(' ', '').trim();
  }

  Future<String> ensureRecoveryKey(PreferencesService prefs) async {
    final existing = await prefs.getString(recoveryKeySetting);
    if (existing != null && existing.trim().isNotEmpty) {
      return existing.trim();
    }
    final generated = _generateCode();
    await prefs.setString(recoveryKeySetting, generated);
    return generated;
  }

  Future<String> regenerateRecoveryKey(PreferencesService prefs) async {
    final generated = _generateCode();
    await prefs.setString(recoveryKeySetting, generated);
    return generated;
  }

  Future<String?> resetOwnerPasswordWithRecoveryKey({
    required PreferencesService prefs,
    required AuthService auth,
    required String providedKey,
    required String newPassword,
  }) async {
    final currentKey = await ensureRecoveryKey(prefs);
    if (_normalize(providedKey) != _normalize(currentKey)) {
      return null;
    }

    final ownerId = await auth.firstActiveOwnerId();
    if (ownerId == null) return null;

    await auth.configureLocalSignIn(
      ownerId: ownerId,
      mode: 'password',
      password: newPassword,
    );
    await auth.logAction(
      ownerId,
      'owner_password_recovered',
      'Owner password reset using offline recovery key',
    );

    final nextKey = await regenerateRecoveryKey(prefs);
    return nextKey;
  }

  /// Verifies a support-issued token's RSA-SHA256 signature and decodes its
  /// payload. Never throws - anything malformed/tampered just fails to
  /// verify, same stance as LicenseService.verifyAndParse.
  Map<String, dynamic>? _verifyAndParseToken(String token) {
    try {
      final parts = token.trim().split('.');
      if (parts.length != 2) return null;
      final payloadB64 = parts[0];
      final signatureB64 = parts[1];

      final publicKey = CryptoUtils.rsaPublicKeyFromPem(
        _supportUnlockPublicKeyPemActive,
      );
      final signedData = Uint8List.fromList(utf8.encode(payloadB64));
      final signature = base64Url.decode(base64Url.normalize(signatureB64));
      final valid = CryptoUtils.rsaVerify(
        publicKey,
        signedData,
        signature,
        algorithm: 'SHA-256/RSA',
      );
      if (!valid) return null;

      final payloadJson = utf8.decode(
        base64Url.decode(base64Url.normalize(payloadB64)),
      );
      return jsonDecode(payloadJson) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Last-resort recovery when the owner has lost BOTH their local password
  /// and their offline recovery key (resetOwnerPasswordWithRecoveryKey's
  /// self-service path - always try that first). `token` is a short-lived,
  /// single-use, install-bound token a Cave super admin issued via
  /// generateSupportUnlockToken after the owner read their Install ID off
  /// this same screen and relayed it out of band - see
  /// functions/posUnlock/posUnlockFunctions.js's doc comment for the full
  /// flow. Works fully offline once the token is in hand: the signature is
  /// verified locally, and the expiry check uses TrustedClock's
  /// tamper-resistant clock rather than the raw (possibly wrong) OS date.
  Future<SupportUnlockOutcome> resetOwnerPasswordWithSupportToken({
    required PreferencesService prefs,
    required AuthService auth,
    required TrustedClock clock,
    required String token,
    required String newPassword,
  }) async {
    final payload = _verifyAndParseToken(token);
    if (payload == null) return SupportUnlockOutcome.invalidToken;

    final installId = payload['installId'] as String?;
    final jti = payload['jti'] as String?;
    final expiresAtRaw = payload['expiresAt'] as String?;
    if (installId == null ||
        jti == null ||
        jti.isEmpty ||
        expiresAtRaw == null) {
      return SupportUnlockOutcome.invalidToken;
    }

    final myInstallId = await clock.installId();
    if (installId != myInstallId) return SupportUnlockOutcome.wrongDevice;

    final expiresAt = DateTime.tryParse(expiresAtRaw);
    if (expiresAt == null) return SupportUnlockOutcome.invalidToken;
    final health = await clock.observe();
    if (health.effectiveNow.isAfter(expiresAt)) {
      return SupportUnlockOutcome.expired;
    }

    final usedKey = '$_kUsedTokenPrefix$jti';
    if ((await prefs.getBool(usedKey)) == true) {
      return SupportUnlockOutcome.alreadyUsed;
    }

    final ownerId = await auth.firstActiveOwnerId();
    if (ownerId == null) return SupportUnlockOutcome.noOwnerAccount;

    await auth.configureLocalSignIn(
      ownerId: ownerId,
      mode: 'password',
      password: newPassword,
    );
    // Marked used before anything else can fail this call out from under
    // it - a token must never be redeemable twice even if a later step
    // (logging, key rotation) somehow throws.
    await prefs.setBool(usedKey, true);
    await auth.logAction(
      ownerId,
      'owner_password_recovered_support',
      'Owner password reset using a Cave-support unlock token (jti=$jti)',
    );
    // Matches the self-service path's end state: a fresh, never-shared
    // recovery key ready for next time, rather than leaving the old
    // (already-forgotten) one in place.
    await regenerateRecoveryKey(prefs);
    return SupportUnlockOutcome.success;
  }
}
