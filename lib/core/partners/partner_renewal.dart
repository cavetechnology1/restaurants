import 'dart:convert';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:uuid/uuid.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

/// Duration selection is a request, never local authority to extend a license.
enum PartnerRenewalPeriod { monthly, yearly }

/// Reuse this immutable request on network retry, not a new request ID.
/// These identifiers are claims: the authenticated backend must authorize them.
class PartnerRenewalRequest {
  PartnerRenewalRequest({
    required this.code,
    required this.partnerId,
    required this.customerReference,
    required this.installationId,
    required this.referralId,
    required this.period,
  }) : requestId = const Uuid().v4() {
    for (final value in [
      code,
      partnerId,
      customerReference,
      installationId,
      referralId,
    ]) {
      if (value.trim().isEmpty || value.length > 512) {
        throw ArgumentError('Renewal identifiers must be nonempty and bounded');
      }
    }
  }

  final String code;
  final String partnerId;

  /// Partner customer/system reference, NOT a Cave Account or login proof.
  /// The backend binds this reference to the installation for this partner.
  final String customerReference;
  final String installationId;
  final String referralId;
  final PartnerRenewalPeriod period;
  final String requestId;

  Map<String, Object> toJson() => {
    'code': code,
    'partnerId': partnerId,
    'customerReference': customerReference,
    'installationId': installationId,
    'referralId': referralId,
    'period': period.name,
    'requestId': requestId,
  };

  // Do not include the redeemable code or account identifiers in logs.
  @override
  String toString() => 'PartnerRenewalRequest(redacted)';
}

/// Implement only against the approved authenticated HTTPS redemption service.
/// It must atomically consume the code and return the same result on a retry.
/// No production implementation is configured by this foundation.
abstract interface class PartnerRenewalTransport {
  Future<String> redeem(PartnerRenewalRequest request);
}

class PartnerRenewalGrant {
  const PartnerRenewalGrant._(
    this.signedToken,
    this.issuedAt,
    this.expiresAt,
    this.grantId,
  );
  final String signedToken;
  final String grantId;
  final DateTime issuedAt;
  final DateTime expiresAt;

  // This grant is deliberately not a LicensePayload and cannot enable existing
  // paid features. An approved entitlement adapter is a separate integration.
  @override
  String toString() => 'PartnerRenewalGrant(redacted)';
}

class PartnerRenewalRejected implements Exception {
  const PartnerRenewalRejected();
  @override
  String toString() => 'Partner renewal could not be verified';
}

/// Verifies an online response with a trusted provisioned public key, not a key
/// supplied by the response. No embedded signing secret, local code decoder or
/// duration arithmetic can authorize access.
class PartnerRenewalVerifier {
  const PartnerRenewalVerifier({required this.publicKeyPem});
  final String publicKeyPem;

  PartnerRenewalGrant verify(
    String token,
    PartnerRenewalRequest request,
    DateTime trustedNow,
  ) {
    try {
      if (token.length > 32768) throw const PartnerRenewalRejected();
      final parts = token.split('.');
      if (parts.length != 2 ||
          !CryptoUtils.rsaVerify(
            CryptoUtils.rsaPublicKeyFromPem(publicKeyPem),
            Uint8List.fromList(utf8.encode(parts[0])),
            base64Url.decode(base64Url.normalize(parts[1])),
            algorithm: 'SHA-256/RSA',
          )) {
        throw const PartnerRenewalRejected();
      }
      final claims =
          jsonDecode(
                utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))),
              )
              as Map<String, dynamic>;
      final expected = {
        'schemaVersion': 1,
        'issuer': 'restaurants-unconfigured',
        'audience': 'cave-restaurants',
        'purpose': 'partner-renewal',
        'requestId': request.requestId,
        'partnerId': request.partnerId,
        'customerReference': request.customerReference,
        'installationId': request.installationId,
        'referralId': request.referralId,
        'period': request.period.name,
      };
      if (expected.entries.any((e) => claims[e.key] != e.value)) {
        throw const PartnerRenewalRejected();
      }
      final grantId = claims['grantId'] as String;
      final issuedAt = DateTime.parse(claims['issuedAt'] as String);
      final expiresAt = DateTime.parse(claims['expiresAt'] as String);
      if (grantId.isEmpty ||
          grantId.length > 512 ||
          !issuedAt.isUtc ||
          !expiresAt.isUtc ||
          issuedAt.isAfter(trustedNow) ||
          !expiresAt.isAfter(trustedNow) ||
          !expiresAt.isAfter(issuedAt)) {
        throw const PartnerRenewalRejected();
      }
      return PartnerRenewalGrant._(token, issuedAt, expiresAt, grantId);
    } catch (_) {
      throw const PartnerRenewalRejected();
    }
  }
}

/// Online-only redemption. Failure never mutates or revokes the existing license,
/// free sales, local records or history. Caller supplies the trusted clock reading
/// after the request, not the unvalidated OS clock.
class PartnerRenewalClient {
  const PartnerRenewalClient({
    required this.transport,
    required this.verifier,
    required this.clockHealth,
  });
  final PartnerRenewalTransport transport;
  final PartnerRenewalVerifier verifier;
  final Future<ClockHealth> Function() clockHealth;

  Future<PartnerRenewalGrant> redeem(PartnerRenewalRequest request) async {
    final token = await transport.redeem(request);
    final health = await clockHealth();
    if (health.verifyRequired || health.tampered) {
      throw const PartnerRenewalRejected();
    }
    return verifier.verify(token, request, health.effectiveNow);
  }
}
