import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';

/// Trusted scoped anti-rollback record. Missing storage must NOT create this.
class CloudLicenseState {
  CloudLicenseState({
    required this.scope,
    required this.version,
    required this.highestRevision,
    required this.payloadDigest,
    required this.lastSeenAt,
    required this.revoked,
  });
  final String scope;
  final int version, lastSeenAt;
  final int? highestRevision;
  final String? payloadDigest;
  final bool revoked;
}

/// Must supply authenticated, atomic, anti-rollback storage, separate from a
/// product SQLite transaction. No production implementation is supplied here.
abstract interface class CloudLicenseStateStore {
  Future<CloudLicenseState?> load(String scope);
  Future<bool> compareAndSwap(
    String scope,
    CloudLicenseState expected,
    CloudLicenseState next,
  );
}

class CloudFiniteQuantity {
  const CloudFiniteQuantity(this.value);
  final int value;
  bool allows(int count) => count >= 0 && count < value;
}

/// Source-only, injected v2 verifier/decision adapter. Never an issuer/cache.
/// No production key, time policy, state reset, network or default app mount.
class CloudTypedEntitlement {
  CloudTypedEntitlement({
    required List<int> publicKey,
    required this.keyId,
    required this.issuer,
    required Map<String, String> expected,
    required this.maxLeaseMs,
    this.maxGraceMs = 0,
    required Set<String> knownFeatures,
    required Set<String> knownQuantities,
    required this.state,
    required this.readEnvelope,
    required this.now,
    required this.isCurrent,
  }) : _publicKey = List<int>.unmodifiable(publicKey),
       _expected = Map<String, String>.unmodifiable(expected),
       _features = Set<String>.unmodifiable(knownFeatures),
       _quantities = Set<String>.unmodifiable(knownQuantities) {
    if (_publicKey.length != 32 ||
        _publicKey.any((b) => b < 0 || b > 255) ||
        !_id(keyId) ||
        !_id(issuer) ||
        !_integer(maxLeaseMs) ||
        maxLeaseMs == 0 ||
        !_integer(maxGraceMs) ||
        !_shape(_expected, 'device,instance,organization,product') ||
        !_expected.values.every(_id) ||
        !{'pos', 'restaurants'}.contains(_expected['product']) ||
        _features.length > 100 ||
        _quantities.length > 100 ||
        !_features.every(_id) ||
        !_quantities.every(_id) ||
        _features.intersection(_quantities).isNotEmpty) {
      throw ArgumentError('Invalid trusted license configuration');
    }
  }
  final List<int> _publicKey;
  final String keyId, issuer;
  final Map<String, String> _expected;
  final int maxLeaseMs, maxGraceMs;
  final Set<String> _features, _quantities;
  final CloudLicenseStateStore state;
  final Future<Object?> Function() readEnvelope;
  final int Function() now;
  final bool Function() isCurrent;
  bool _busy = false;
  int _pending = 0;
  int _observedAt = 0;
  int _observeNow() {
    final stamp = now();
    if (!_integer(stamp) || stamp < _observedAt) {
      throw const FormatException('Clock rollback');
    }
    _observedAt = stamp;
    return stamp;
  }

  Future<T> _bounded<T>(Future<T> Function() operation) {
    _pending++;
    return Future<T>.sync(
      operation,
    ).whenComplete(() => _pending--).timeout(_timeout);
  }

  String get scope => jsonEncode([
    issuer,
    _expected['organization'],
    _expected['product'],
    _expected['instance'],
    _expected['device'],
  ]);
  static const _timeout = Duration(seconds: 3);
  static bool _integer(Object? v) =>
      v is int && v >= 0 && v <= 9007199254740991;
  static bool _id(String v) =>
      RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(v) &&
      !{
        '__proto__',
        'prototype',
        'constructor',
        'toString',
        'valueOf',
        'hasOwnProperty',
      }.contains(v);
  static bool _shape(Map v, String keys) =>
      (v.keys.toList()..sort()).join(',') == keys;
  static List<int> _decode(Object? v, int max) {
    if (v is! String ||
        v.isEmpty ||
        v.length > max ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(v)) {
      throw const FormatException();
    }
    final bytes = base64Url.decode(base64Url.normalize(v));
    if (base64Url.encode(bytes).replaceAll('=', '') != v) {
      throw const FormatException();
    }
    return bytes;
  }

  bool _validState(CloudLicenseState s) =>
      s.scope == scope &&
      _integer(s.version) &&
      s.version < 9007199254740991 &&
      _integer(s.lastSeenAt) &&
      ((s.highestRevision == null && s.payloadDigest == null) ||
          (_integer(s.highestRevision) &&
              s.payloadDigest != null &&
              RegExp(r'^[a-f0-9]{64}$').hasMatch(s.payloadDigest!)));

  /// Every paid decision obtains and commits a fresh trusted state snapshot.
  /// No reusable paid result escapes; unknown capabilities deny without IO.
  Future<bool> allowsQuantity(String capability, int count) async {
    if (!_quantities.contains(capability) || count < 0 || !_integer(count)) {
      return false;
    }
    final p = await _verified();
    if (p == null || !_stillValid(p)) return false;
    final raw = (p['limits'] as Map)[capability];
    return raw is Map && CloudFiniteQuantity(raw['value'] as int).allows(count);
  }

  Future<bool> hasFeature(String capability) async {
    if (!_features.contains(capability)) return false;
    final p = await _verified();
    return p != null &&
        _stillValid(p) &&
        (p['features'] as List).contains(capability);
  }

  bool _stillValid(Map<String, dynamic> p) {
    try {
      final stamp = _observeNow();
      return isCurrent() &&
          _integer(stamp) &&
          stamp >= p['_verifiedAt'] &&
          stamp < p['offlineUntil'];
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> _verified() async {
    if (_busy || _pending != 0) return null;
    _busy = true;
    try {
      if (!isCurrent()) return null;
      final started = _observeNow();
      if (!_integer(started)) return null;
      final envelope = await _bounded(readEnvelope);
      if (envelope is! Map<String, dynamic> ||
          !_shape(envelope, 'algorithm,keyId,payload,signature') ||
          envelope['algorithm'] != 'Ed25519' ||
          envelope['keyId'] != keyId) {
        return null;
      }
      final encoded = envelope['payload'];
      final bytes = _decode(encoded, 16384),
          signature = _decode(envelope['signature'], 86);
      if (signature.length != 64) return null;
      final valid = await _bounded(
        () => Ed25519().verify(
          utf8.encode('CaveCloudOfflineLicense/v2\u0000$keyId\u0000$encoded'),
          signature: Signature(
            signature,
            publicKey: SimplePublicKey(_publicKey, type: KeyPairType.ed25519),
          ),
        ),
      );
      if (!valid) return null;
      final p = jsonDecode(utf8.decode(bytes, allowMalformed: false));
      if (p is! Map<String, dynamic> ||
          !_shape(
            p,
            'device,expiresAt,features,instance,issuedAt,issuer,limits,offlineUntil,organization,product,revision,schema',
          ) ||
          p['schema'] != 2 ||
          p['schema'] is! int ||
          p['issuer'] != issuer ||
          !_expected.entries.every((e) => p[e.key] == e.value) ||
          ![
            'revision',
            'issuedAt',
            'expiresAt',
            'offlineUntil',
          ].every((k) => _integer(p[k])) ||
          p['expiresAt'] <= p['issuedAt'] ||
          p['offlineUntil'] < p['expiresAt'] ||
          p['expiresAt'] - p['issuedAt'] > maxLeaseMs ||
          p['offlineUntil'] - p['expiresAt'] > maxGraceMs ||
          p['features'] is! List ||
          (p['features'] as List).length > 100 ||
          !(p['features'] as List).every(
            (f) => f is String && _features.contains(f),
          ) ||
          (p['features'] as List).toSet().length !=
              (p['features'] as List).length ||
          p['limits'] is! Map<String, dynamic> ||
          (p['limits'] as Map).length > 100) {
        return null;
      }
      for (final e in (p['limits'] as Map<String, dynamic>).entries) {
        final q = e.value;
        if (!_quantities.contains(e.key) ||
            q is! Map<String, dynamic> ||
            !_shape(q, 'kind,value') ||
            q['kind'] != 'finite' ||
            !_integer(q['value'])) {
          return null;
        }
      }
      final record = await _bounded(() => state.load(scope));
      if (record == null || !_validState(record) || record.revoked) return null;
      final stamp = _observeNow(),
          digest =
              hash.sha256.convert(utf8.encode(encoded as String)).toString();
      if (!_integer(stamp) ||
          stamp < started ||
          stamp < record.lastSeenAt ||
          stamp < p['issuedAt'] ||
          (record.highestRevision != null &&
              (p['revision'] < record.highestRevision ||
                  (p['revision'] == record.highestRevision &&
                      digest != record.payloadDigest)))) {
        return null;
      }
      final next = CloudLicenseState(
        scope: scope,
        version: record.version + 1,
        highestRevision: p['revision'] as int,
        payloadDigest: digest,
        lastSeenAt: stamp,
        revoked: record.revoked,
      );
      if (!isCurrent()) return null;
      if (!await _bounded(() => state.compareAndSwap(scope, record, next))) {
        return null;
      }
      final after = _observeNow();
      if (!isCurrent() ||
          !_integer(after) ||
          after < stamp ||
          after >= p['offlineUntil']) {
        return null;
      }
      return {...p, '_verifiedAt': after};
    } catch (_) {
      return null;
    } finally {
      _busy = false;
    }
  }
}
