import 'package:cave_restaurants/core/accounts/identity_build_policy.dart';
import 'cloud_paid_authority.dart';
import 'cloud_typed_entitlement.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:uuid/uuid.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

/// A verified desktop POS license, decoded from a signed token issued by
/// getPosLicenseToken (see functions/posLicense/posLicenseFunctions.js).
class LicensePayload {
  const LicensePayload({
    required this.licenseId,
    required this.planId,
    required this.planName,
    required this.tier,
    required this.limits,
    required this.expiresAt,
    required this.issuedAt,
    this.shopId,
    this.entitlementVersion = 1,
    this.features = const [],
  });

  final String licenseId;

  /// The shop whose subscription this license came from. null only for
  /// tokens issued before licenses moved from accounts to shops.
  final int entitlementVersion;
  final String? shopId;

  /// The plan's features, e.g. DESKTOP_POS, DESKTOP_SYNC.
  final List<String> features;

  bool hasFeature(String key) => features.contains(key);
  final String planId;
  final String planName;
  final String tier;

  /// resourceType ('products'/'categories'/'brands'/'customers') -> limit.
  /// null means unlimited (matches EntitlementService.checkLimit's own
  /// 0/null/-1 = unlimited convention).
  final Map<String, int?> limits;
  final DateTime expiresAt;
  final DateTime issuedAt;
}

enum LicenseState {
  /// No license cached - the free tier applies.
  none,
  active,

  /// Active, but ends within [LicenseService.soonDays] days.
  expiringSoon,

  /// Ended, still inside the grace period (everything keeps working).
  inGrace,

  /// Ended and past grace: paid features stop; local Free limits apply.
  expired,

  /// The computer's date could not be trusted for too long without one
  /// online check. Paid features stop; local Free limits still apply.
  clockVerifyRequired,
}

class LicenseStatus {
  const LicenseStatus({
    required this.state,
    required this.license,
    required this.clock,
    this.daysLeft,
    this.graceDaysLeft,
  });

  final LicenseState state;
  final LicensePayload? license;
  final ClockHealth clock;

  /// Whole days until the subscription ends (active/expiringSoon only).
  final int? daysLeft;

  /// Whole days of grace left (inGrace only).
  final int? graceDaysLeft;

  bool get softLocked =>
      state == LicenseState.expired ||
      state == LicenseState.clockVerifyRequired;

  /// Clock looks wrong but the owner still has time to fix it with one
  /// online check.
  bool get clockWarning =>
      license != null &&
      clock.rollbackDetected &&
      state != LicenseState.clockVerifyRequired;

  bool get needsAttention =>
      clockWarning ||
      const {
        LicenseState.expiringSoon,
        LicenseState.inGrace,
        LicenseState.expired,
        LicenseState.clockVerifyRequired,
      }.contains(state);
}

/// Pure decision: what state is this license in, given a clock reading?
LicenseStatus evaluateLicense(
  LicensePayload? license,
  ClockHealth clock, {
  int graceDays = LicenseService.graceDays,
  int soonDays = LicenseService.soonDays,
}) {
  if (license == null) {
    return LicenseStatus(state: LicenseState.none, license: null, clock: clock);
  }
  if (clock.verifyRequired) {
    return LicenseStatus(
      state: LicenseState.clockVerifyRequired,
      license: license,
      clock: clock,
    );
  }

  final now = clock.effectiveNow;
  int wholeDays(Duration d) => (d.inMinutes / (60 * 24)).ceil();

  if (now.isBefore(license.expiresAt)) {
    final left = wholeDays(license.expiresAt.difference(now));
    return LicenseStatus(
      state: left <= soonDays ? LicenseState.expiringSoon : LicenseState.active,
      license: license,
      clock: clock,
      daysLeft: left,
    );
  }

  final graceEnd = license.expiresAt.add(Duration(days: graceDays));
  if (!now.isAfter(graceEnd)) {
    return LicenseStatus(
      state: LicenseState.inGrace,
      license: license,
      clock: clock,
      graceDaysLeft: wholeDays(graceEnd.difference(now)),
    );
  }
  return LicenseStatus(
    state: LicenseState.expired,
    license: license,
    clock: clock,
  );
}

/// Verifies explicitly scoped Restaurants proofs without network access.
/// This unconfigured build has no default signing authority. It must not trust
/// the inherited POS signing key or accept legacy unscoped POS proofs. Optional
/// native Cloud entitlements use their separate typed authority.
class LicenseService {
  /// The selected Cloud edition never inherits Shops registration/RSA authority,
  /// including when v3 paid delivery is disabled. Pure token verification and
  /// retained cached bytes remain available to explicit legacy tooling.
  static const cloudLane =
      IdentityBuildPolicy.cloudCustomer ||
      bool.fromEnvironment('CAVE_NATIVE_CLOUD_SETUP_ENABLED');

  /// The local catalog works without an account, shop link or activation.
  /// Existing employee allowances are retained until partner policy is settled.
  static const Map<String, int?> freeTierLimits = {
    'products': 0,
    'customers': 0,
    'cashiers': 1,
    'categories': 0,
    'brands': 0,
  };
  static const Map<String, int?> registeredFreeLimits = {
    'products': 0,
    'customers': 0,
    'cashiers': 3,
    'categories': 0,
    'brands': 0,
  };
  static const _kRegistrationToken = 'pos_registration_token';
  static const _kInstallationId = 'pos_installation_id';

  static const _kCachedToken = 'pos_license_cached_token';
  static const graceDays = 7;
  static const soonDays = 14;

  LicenseService({
    TrustedClock? clock,
    String? verificationKey,
    CloudTypedEntitlement? cloudEntitlement,
    CloudEmployeeAllowance? paidAllowance,
  }) : _paidAllowance = paidAllowance,
       _cloudEntitlement = cloudEntitlement,
       _clock = clock ?? TrustedClock.instance,
       _verificationKey = verificationKey;

  final String? _verificationKey;
  final CloudTypedEntitlement? _cloudEntitlement;
  final CloudEmployeeAllowance? _paidAllowance;

  final TrustedClock _clock;
  final _prefs = PreferencesService();

  /// Verifies a raw token's signature and parses it. Never throws -
  /// returns null for anything malformed, tampered, or unparseable, so a
  /// corrupted cache entry degrades to "no license" (free tier) rather
  /// than crashing.
  LicensePayload? verifyAndParse(String token) {
    try {
      final key = _verificationKey;
      if (key == null || key.isEmpty) return null;
      final parts = token.split('.');
      if (parts.length != 2) return null;
      final payloadB64 = parts[0];
      final signatureB64 = parts[1];

      final publicKey = CryptoUtils.rsaPublicKeyFromPem(key);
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
      final payload = jsonDecode(payloadJson) as Map<String, dynamic>;
      if (payload['purpose'] != 'subscription' ||
          payload['issuer'] != 'restaurants-unconfigured' ||
          payload['audience'] != 'cave-restaurants' ||
          payload['schemaVersion'] != 1) {
        return null;
      }
      final rawLimits = payload['limits'] as Map<String, dynamic>? ?? {};

      return LicensePayload(
        licenseId: payload['licenseId'] as String,
        planId: payload['planId'] as String,
        planName: payload['planName'] as String? ?? '',
        tier: payload['tier'] as String? ?? 'common',
        limits: rawLimits.map((k, v) => MapEntry(k, v as int?)),
        expiresAt: DateTime.parse(payload['expiresAt'] as String),
        issuedAt: DateTime.parse(payload['issuedAt'] as String),
        shopId: payload['shopId'] as String?,
        entitlementVersion: payload['entitlementVersion'] as int? ?? 1,
        features: [
          for (final f in payload['features'] as List? ?? const []) '$f',
        ],
      );
    } catch (e) {
      return null;
    }
  }

  /// Caches [token] locally, but only if it actually verifies - never
  /// stores something that wouldn't later parse back out.
  Future<bool> cacheToken(String token) async {
    if (verifyAndParse(token) == null) return false;
    await _prefs.setString(_kCachedToken, token);
    return true;
  }

  Future<void> clearCachedLicense() async {
    await _prefs.setString(_kCachedToken, '');
  }

  Future<LicensePayload?> getCachedLicense() async {
    if (cloudLane) return null;
    final token = await _prefs.getString(_kCachedToken);
    if (token == null || token.isEmpty) return null;
    return verifyAndParse(token);
  }

  /// The license's state judged against the trusted clock, not the raw OS
  /// date (see [TrustedClock]).
  Future<LicenseStatus> status() async {
    if (cloudLane) {
      // No legacy cache/TrustedClock IO. This empty presentation value cannot
      // grant a Cloud allowance; v3 has its own verified native clock/status.
      return evaluateLicense(null, ClockHealth.ok(DateTime.now()));
    }
    final license = await getCachedLicense();
    final clock = await _clock.observe();
    return evaluateLicense(license, clock);
  }

  /// A permanent activation is stored separately from a paid shop license.
  Future<String> installationId() async {
    final existing = await _prefs.getString(_kInstallationId);
    if (existing != null && existing.isNotEmpty) return existing;
    final id = const Uuid().v4();
    await _prefs.setString(_kInstallationId, id);
    return id;
  }

  Map<String, dynamic>? verifyRegistration(String token, String installation) {
    try {
      final key = _verificationKey;
      if (key == null || key.isEmpty) return null;
      final parts = token.split('.');
      if (parts.length != 2) return null;
      if (!CryptoUtils.rsaVerify(
        CryptoUtils.rsaPublicKeyFromPem(key),
        Uint8List.fromList(utf8.encode(parts[0])),
        base64Url.decode(base64Url.normalize(parts[1])),
        algorithm: 'SHA-256/RSA',
      )) {
        return null;
      }
      final data =
          jsonDecode(
                utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))),
              )
              as Map<String, dynamic>;
      if (data['schemaVersion'] != 1 ||
          data['issuer'] != 'restaurants-unconfigured' ||
          data['audience'] != 'cave-restaurants' ||
          data['purpose'] != 'registration' ||
          data['installationId'] != installation ||
          data['edition'] != 'registeredFree' ||
          data['accountId'] is! String ||
          (data['accountId'] as String).isEmpty ||
          data.containsKey('expiresAt')) {
        return null;
      }
      return data;
    } catch (_) {
      return null;
    }
  }

  Future<bool> cacheRegistration(String token) async {
    // Issuance prepares an installation ID explicitly. Untrusted proof must not
    // create one (or change any stored state) while being rejected.
    final installation = await _prefs.getString(_kInstallationId);
    if (installation == null ||
        installation.isEmpty ||
        verifyRegistration(token, installation) == null) {
      return false;
    }
    await _prefs.setString(_kRegistrationToken, token);
    return true;
  }

  Future<bool> isRegistered() async {
    if (cloudLane) return false;
    final token = await _prefs.getString(_kRegistrationToken);
    final installation = await _prefs.getString(_kInstallationId);
    return token != null &&
        installation != null &&
        installation.isNotEmpty &&
        verifyRegistration(token, installation) != null;
  }

  /// Expired paid features fall back to Free; selling is never limited.
  Future<Map<String, int?>> localLimits() async {
    // Typed Cloud quantities never enter legacy sentinel-based display limits.
    if (cloudLane || _cloudEntitlement != null || _paidAllowance != null) {
      return Map.unmodifiable(freeTierLimits);
    }
    final current = await status();
    return effectiveLocalLimits(current, registered: await isRegistered());
  }

  /// Prepare outside the product SQLite transaction. Legacy behavior is retained;
  /// the optional Cloud lane performs a fresh typed decision per invocation and
  /// must use a separate trusted state store, never this transaction's database.
  Future<Future<bool> Function(int)> prepareCreationCheck(
    String resource,
  ) async {
    final paid = _paidAllowance;
    if (paid != null) {
      return (count) async {
        if (count < 0 ||
            count > 9007199254740991 ||
            !freeTierLimits.containsKey(resource)) {
          return false;
        }
        if ({
              'products',
              'customers',
              'categories',
              'brands',
            }.contains(resource) ||
            (resource == 'cashiers' && count < 1)) {
          return true;
        }
        return resource == 'cashiers' &&
            await paid.allowsEmployeeAddition(count);
      };
    }
    final cloud = _cloudEntitlement;
    if (cloud == null) {
      final limit = (await localLimits())[resource];
      return (count) async => count >= 0 && limitAllowsCreation(limit, count);
    }
    return (count) async {
      if (count < 0 ||
          count > 9007199254740991 ||
          !freeTierLimits.containsKey(resource)) {
        return false;
      }
      // Free baseline is independent: no token/state/auth/network read required.
      if ({
            'products',
            'customers',
            'categories',
            'brands',
          }.contains(resource) ||
          (resource == 'cashiers' && count < 1)) {
        return true;
      }
      return cloud.allowsQuantity(resource, count);
    };
  }

  /// One paid Cloud feature decision at the caller's service action boundary.
  /// The caller must supply an explicitly reviewed Cloud capability mapping.
  /// This never falls back to legacy tokens, free features or UI availability,
  /// and the result must not be cached as a long-lived authorization.
  Future<bool> canUseCloudPaidFeature(String capability) async {
    final cloud = _cloudEntitlement;
    if (cloud == null) return false;
    return cloud.hasFeature(capability);
  }

  Future<bool> canCreateLocally(
    String resourceType,
    int currentLocalCount,
  ) async => (await prepareCreationCheck(resourceType))(currentLocalCount);
}

bool limitAllowsCreation(int? limit, int count) =>
    limit == null || limit == 0 || limit == -1 || count < limit;

Map<String, int?> effectiveLocalLimits(
  LicenseStatus status, {
  required bool registered,
}) {
  if (LicenseService.cloudLane) {
    return Map.unmodifiable(LicenseService.freeTierLimits);
  }
  // A signed paid token also proves a previous registered purchase.
  final baseline =
      registered || status.license != null
          ? LicenseService.registeredFreeLimits
          : LicenseService.freeTierLimits;
  final limits = {...baseline};
  final license = status.license;
  // Products/customers remain unlimited without registration. Additional
  // employees require a usable signed plan with an explicit allowance.
  if (license != null &&
      !status.softLocked &&
      license.limits.containsKey('cashiers')) {
    final paid = license.limits['cashiers'];
    final free = baseline['cashiers']!;
    limits['cashiers'] =
        paid == null || paid <= 0 ? 0 : (paid > free ? paid : free);
  }
  return limits;
}
