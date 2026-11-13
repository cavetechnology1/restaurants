import 'dart:convert';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/partners/partner_renewal.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

class _Transport implements PartnerRenewalTransport {
  _Transport(this.response);
  final Future<String> Function(PartnerRenewalRequest) response;
  @override
  Future<String> redeem(PartnerRenewalRequest request) => response(request);
}

void main() {
  late RSAPrivateKey privateKey;
  late PartnerRenewalVerifier verifier;
  final now = DateTime.utc(2026, 11, 13);
  setUpAll(() {
    final pair = CryptoUtils.generateRSAKeyPair();
    privateKey = pair.privateKey as RSAPrivateKey;
    verifier = PartnerRenewalVerifier(
      publicKeyPem: CryptoUtils.encodeRSAPublicKeyToPem(
        pair.publicKey as RSAPublicKey,
      ),
    );
  });
  PartnerRenewalRequest request({
    PartnerRenewalPeriod period = PartnerRenewalPeriod.monthly,
  }) => PartnerRenewalRequest(
    code: 'synthetic-code',
    partnerId: 'partner',
    customerReference: 'customer',
    installationId: 'installation',
    referralId: 'referral',
    period: period,
  );
  Map<String, dynamic> claims(PartnerRenewalRequest r) => {
    ...r.toJson()..remove('code'),
    'schemaVersion': 1,
    'issuer': 'restaurants-unconfigured',
    'audience': 'cave-restaurants',
    'purpose': 'partner-renewal',
    'grantId': 'grant',
    'issuedAt': now.toIso8601String(),
    'expiresAt': now.add(const Duration(days: 30)).toIso8601String(),
  };
  String sign(Map<String, dynamic> data) {
    final body = base64Url
        .encode(utf8.encode(jsonEncode(data)))
        .replaceAll('=', '');
    final signature = CryptoUtils.rsaSign(
      privateKey,
      Uint8List.fromList(utf8.encode(body)),
      algorithmName: 'SHA-256/RSA',
    );
    return '$body.${base64Url.encode(signature).replaceAll('=', '')}';
  }

  test('monthly/yearly requests accept only signed backend dates', () {
    for (final period in PartnerRenewalPeriod.values) {
      final r = request(period: period);
      final grant = verifier.verify(sign(claims(r)), r, now);
      expect(grant.expiresAt, now.add(const Duration(days: 30)));
      expect(grant.toString(), isNot(contains('grant')));
      expect(r.toString(), isNot(contains('synthetic-code')));
    }
  });
  test('every scope, purpose and replay binding fails closed', () {
    final r = request();
    for (final key in [
      'schemaVersion',
      'issuer',
      'audience',
      'purpose',
      'requestId',
      'partnerId',
      'customerReference',
      'installationId',
      'referralId',
      'period',
    ]) {
      expect(
        () => verifier.verify(sign({...claims(r), key: 'wrong'}), r, now),
        throwsA(isA<PartnerRenewalRejected>()),
        reason: key,
      );
    }
    expect(
      () => verifier.verify(sign(claims(r)), request(), now),
      throwsA(isA<PartnerRenewalRejected>()),
    );
  });
  test('tampering, malformed tokens and untrusted signing keys rejected', () {
    final r = request();
    for (final token in ['', 'a.b', '${sign(claims(r))}x', 'x' * 32769]) {
      expect(
        () => verifier.verify(token, r, now),
        throwsA(isA<PartnerRenewalRejected>()),
      );
    }
    const other = PartnerRenewalVerifier(publicKeyPem: 'invalid key');
    expect(
      () => other.verify(sign(claims(r)), r, now),
      throwsA(isA<PartnerRenewalRejected>()),
    );
  });
  test('expired, future-issued and ambiguous dates rejected', () {
    final r = request();
    for (final change in [
      {'expiresAt': now.toIso8601String()},
      {'issuedAt': now.add(const Duration(seconds: 1)).toIso8601String()},
      {'issuedAt': '2026-11-13T00:00:00'},
      {'expiresAt': 'not-a-date'},
      {'grantId': ''},
    ]) {
      expect(
        () => verifier.verify(sign({...claims(r), ...change}), r, now),
        throwsA(isA<PartnerRenewalRejected>()),
      );
    }
  });
  test('retry preserves idempotency key and never locally activates', () async {
    final r = request();
    final seen = <String>[];
    final client = PartnerRenewalClient(
      verifier: verifier,
      clockHealth: () async => ClockHealth.ok(now),
      transport: _Transport((input) async {
        seen.add(input.requestId);
        if (seen.length == 1) throw StateError('offline');
        return sign(claims(input));
      }),
    );
    await expectLater(client.redeem(r), throwsStateError);
    expect((await client.redeem(r)).grantId, 'grant');
    expect(seen, [r.requestId, r.requestId]);
  });
  test('untrusted clock cannot authorize a renewal', () async {
    final r = request();
    final client = PartnerRenewalClient(
      verifier: verifier,
      clockHealth:
          () async => ClockHealth(
            effectiveNow: now,
            rollbackDetected: true,
            tampered: true,
            rollbackRuntime: const Duration(days: 30),
          ),
      transport: _Transport((input) async => sign(claims(input))),
    );
    await expectLater(client.redeem(r), throwsA(isA<PartnerRenewalRejected>()));
  });
  test('no/expired paid license cannot cap the free local catalog', () {
    final expired = LicensePayload(
      licenseId: 'old',
      planId: 'paid',
      planName: 'paid',
      tier: 'common',
      limits: const {'products': 1, 'customers': 1},
      expiresAt: DateTime.utc(2020),
      issuedAt: DateTime.utc(2019),
    );
    for (final license in [null, expired]) {
      final limits = effectiveLocalLimits(
        evaluateLicense(license, ClockHealth.ok(now)),
        registered: false,
      );
      expect(limitAllowsCreation(limits['products'], 100000), isTrue);
      expect(limitAllowsCreation(limits['customers'], 100000), isTrue);
    }
  });
  test('empty or oversized input rejected before transport', () {
    expect(
      () => PartnerRenewalRequest(
        code: '',
        partnerId: 'p',
        customerReference: 'c',
        installationId: 'i',
        referralId: 'r',
        period: PartnerRenewalPeriod.monthly,
      ),
      throwsArgumentError,
    );
  });
}
