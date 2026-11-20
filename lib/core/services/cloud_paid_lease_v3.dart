import 'dart:convert';
import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';

const cloudFullOfflineCapability = 'full_offline';

bool supportsCloudPaidFeatures(List<Object?> features) =>
    features.isEmpty ||
    (features.length == 1 && features.single == cloudFullOfflineCapability);

Never paidContractError() =>
    throw const FormatException('Invalid signed Cloud paid delivery');
Map<String, Object?> paidMap(Object? value, String keys) {
  if (value is! Map ||
      value.keys.any((k) => k is! String) ||
      (value.keys.cast<String>().toList()..sort()).join(',') != keys) {
    paidContractError();
  }
  return Map<String, Object?>.from(value);
}

int paidInt(Object? value, [int minimum = 0]) {
  if (value is! int || value < minimum || value > 9007199254740991) {
    paidContractError();
  }
  return value;
}

String paidId(Object? value, {bool actor = false}) {
  if (value is! String ||
      !(actor
              ? RegExp(r'^[A-Za-z0-9:_-]{1,128}$')
              : RegExp(r'^[A-Za-z0-9_-]{1,80}$'))
          .hasMatch(value) ||
      {
        '__proto__',
        'prototype',
        'constructor',
        'toString',
        'valueOf',
        'hasOwnProperty',
      }.contains(value)) {
    paidContractError();
  }
  return value;
}

String paidDigest(Object? value) {
  if (value is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
    paidContractError();
  }
  return value;
}

String paidEncode(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');
List<int> paidDecode(Object? value, {int maximum = 16384, int? length}) {
  if (value is! String ||
      value.isEmpty ||
      value.length > maximum ||
      !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value)) {
    paidContractError();
  }
  final bytes = base64Url.decode(base64Url.normalize(value));
  if (paidEncode(bytes) != value ||
      (length != null && bytes.length != length)) {
    paidContractError();
  }
  return bytes;
}

Object? paidCanonical(Object? value) =>
    value is Map
        ? {
          for (final key in (value.keys.cast<String>().toList()..sort()))
            key: paidCanonical(value[key]),
        }
        : value is List
        ? value.map(paidCanonical).toList()
        : value;
String paidCanonicalJson(Object? value) => jsonEncode(paidCanonical(value));
String paidHash(String value) =>
    hash.sha256.convert(utf8.encode(value)).toString();

class CloudPaidScope {
  CloudPaidScope({
    required this.targetBinding,
    required this.organization,
    required this.product,
    required this.instance,
  }) {
    paidDigest(targetBinding);
    paidId(organization);
    paidId(instance);
    if (!{'pos', 'restaurants'}.contains(product)) paidContractError();
  }
  final String targetBinding, organization, product, instance;
  Map<String, Object?> toJson() => {
    'targetBinding': targetBinding,
    'organization': organization,
    'product': product,
    'instance': instance,
  };
  String get key => paidHash(paidCanonicalJson(toJson()));
  factory CloudPaidScope.parse(Object? value) {
    final p = paidMap(value, 'instance,organization,product,targetBinding');
    return CloudPaidScope(
      targetBinding: paidDigest(p['targetBinding']),
      organization: paidId(p['organization']),
      product: paidId(p['product']),
      instance: paidId(p['instance']),
    );
  }
  bool matches(Map<String, Object?> p) =>
      toJson().entries.every((e) => p[e.key] == e.value);
}

class CloudPaidPolicy {
  CloudPaidPolicy._(
    this.revision,
    this.maxLeaseMs,
    this.maxOfflineMs,
    this.refreshBeforeMs,
    this.challengeTtlMs,
    this.maxDevicesPerInstallation,
    this.consumerRoles,
  );
  final String revision;
  final int maxLeaseMs,
      maxOfflineMs,
      refreshBeforeMs,
      challengeTtlMs,
      maxDevicesPerInstallation;
  final Set<String> consumerRoles;
  factory CloudPaidPolicy.parse(Object? value) {
    final p = paidMap(
      value,
      'challengeTtlMs,consumerRoles,maxDevicesPerInstallation,maxLeaseMs,maxOfflineMs,refreshBeforeMs,revision',
    );
    final revision = paidId(p['revision']),
        lease = paidInt(p['maxLeaseMs'], 1),
        offline = paidInt(p['maxOfflineMs'], 1),
        refresh = paidInt(p['refreshBeforeMs']),
        ttl = paidInt(p['challengeTtlMs'], 1),
        devices = paidInt(p['maxDevicesPerInstallation'], 1);
    final roles = p['consumerRoles'];
    if (offline < lease ||
        refresh > lease ||
        ttl > 300000 ||
        devices > 16 ||
        roles is! List ||
        roles.isEmpty ||
        roles.length > 3 ||
        !roles.every((r) => {'owner', 'billing', 'viewer'}.contains(r)) ||
        roles.toSet().length != roles.length) {
      paidContractError();
    }
    return CloudPaidPolicy._(
      revision,
      lease,
      offline,
      refresh,
      ttl,
      devices,
      Set.unmodifiable(roles.cast<String>()),
    );
  }
}

/// Only constructed from caller-owned reviewed public configuration. Never read
/// this from a Cloud response or the product database/backup.
class CloudPaidTrust {
  CloudPaidTrust._(
    this.targetBinding,
    this.issuer,
    this.activeKeyId,
    this.keys,
    this.revoked,
    this.policy,
  );
  final String targetBinding, issuer, activeKeyId;
  final Map<String, List<int>> keys;
  final Set<String> revoked;
  final CloudPaidPolicy policy;
  factory CloudPaidTrust.parse(Object? value) {
    final p = paidMap(
      value,
      'activeKeyId,enabled,issuer,keys,policy,schema,targetBinding',
    );
    if (p['schema'] is! int ||
        p['schema'] != 1 ||
        p['enabled'] != true ||
        p['keys'] is! List ||
        (p['keys'] as List).isEmpty ||
        (p['keys'] as List).length > 8) {
      paidContractError();
    }
    final keys = <String, List<int>>{}, revoked = <String>{};
    for (final raw in p['keys'] as List) {
      final k = paidMap(raw, 'algorithm,keyId,publicKey,state'),
          id = paidId(k['keyId']);
      if (k['algorithm'] != 'Ed25519' ||
          !{'active', 'revoked'}.contains(k['state']) ||
          keys.containsKey(id)) {
        paidContractError();
      }
      keys[id] = List.unmodifiable(
        paidDecode(k['publicKey'], maximum: 43, length: 32),
      );
      if (k['state'] == 'revoked') revoked.add(id);
    }
    final active = paidId(p['activeKeyId']);
    if (!keys.containsKey(active) || revoked.contains(active)) {
      paidContractError();
    }
    return CloudPaidTrust._(
      paidDigest(p['targetBinding']),
      paidId(p['issuer']),
      active,
      Map.unmodifiable(keys),
      Set.unmodifiable(revoked),
      CloudPaidPolicy.parse(p['policy']),
    );
  }
  Future<Map<String, Object?>> verify(Object? value, String domain) async {
    final e = paidMap(value, 'algorithm,keyId,payload,signature'),
        key = paidId(e['keyId']);
    final public = keys[key];
    if (e['algorithm'] != 'Ed25519' ||
        public == null ||
        revoked.contains(key)) {
      paidContractError();
    }
    final bytes = paidDecode(e['payload']),
        signature = paidDecode(e['signature'], maximum: 86, length: 64),
        encoded = e['payload'] as String;
    if (!await Ed25519().verify(
      utf8.encode('$domain\u0000$key\u0000$encoded'),
      signature: Signature(
        signature,
        publicKey: SimplePublicKey(public, type: KeyPairType.ed25519),
      ),
    )) {
      paidContractError();
    }
    final decoded = utf8.decode(bytes, allowMalformed: false),
        p = jsonDecode(decoded);
    if (p is! Map<String, dynamic> || jsonEncode(p) != decoded) {
      paidContractError();
    }
    return Map<String, Object?>.unmodifiable(p);
  }

  Future<CloudPaidLeaseV3> lease(
    Object? envelope,
    CloudPaidScope scope,
    String device,
  ) async {
    final p = await verify(envelope, 'CaveCloudOfflineLicense/v3');
    paidMap(
      p,
      'device,expiresAt,features,instance,issuedAt,issuer,limits,offlineUntil,organization,policyRevision,product,revision,schema,targetBinding',
    );
    if (p.keys.join(',') !=
            'schema,targetBinding,issuer,policyRevision,organization,product,instance,device,revision,issuedAt,expiresAt,offlineUntil,features,limits' ||
        p['schema'] is! int ||
        p['schema'] != 3 ||
        p['issuer'] != issuer ||
        p['policyRevision'] != policy.revision ||
        p['targetBinding'] != targetBinding ||
        !scope.matches(p) ||
        p['device'] != device) {
      paidContractError();
    }
    final features = p['features'];
    if (features is! List || !supportsCloudPaidFeatures(features)) {
      paidContractError();
    }
    paidDecode(device, maximum: 43, length: 32);
    final issued = paidInt(p['issuedAt']),
        expires = paidInt(p['expiresAt']),
        offline = paidInt(p['offlineUntil']);
    if (issued >= expires ||
        expires > offline ||
        expires - issued > policy.maxLeaseMs ||
        offline - issued > policy.maxOfflineMs) {
      paidContractError();
    }
    final limits = paidMap(p['limits'], 'cashiers'),
        cashiers = paidMap(limits['cashiers'], 'kind,value');
    if (cashiers['kind'] != 'finite') paidContractError();
    return CloudPaidLeaseV3._(
      paidInt(p['revision'], 1),
      issued,
      expires,
      offline,
      paidInt(cashiers['value']),
      features.isNotEmpty,
      paidHash((envelope as Map)['payload'] as String),
    );
  }

  Future<CloudPaidAnchorV1> anchor(
    Object? envelope,
    CloudPaidScope scope,
    String device,
  ) async {
    final p = await verify(envelope, 'CaveCloudOfflineAnchor/v1');
    paidMap(
      p,
      'device,instance,issuance,issuer,nonce,observedAt,organization,payloadDigest,policyRevision,product,revision,schema,status,targetBinding',
    );
    if (p.keys.join(',') !=
            'schema,targetBinding,issuer,policyRevision,organization,product,instance,device,issuance,revision,payloadDigest,nonce,observedAt,status' ||
        p['schema'] is! int ||
        p['schema'] != 1 ||
        p['issuer'] != issuer ||
        p['policyRevision'] != policy.revision ||
        p['targetBinding'] != targetBinding ||
        !scope.matches(p) ||
        p['device'] != device ||
        !{'active', 'revoked'}.contains(p['status'])) {
      paidContractError();
    }
    paidDecode(device, maximum: 43, length: 32);
    paidDecode(p['nonce'], maximum: 43, length: 32);
    return CloudPaidAnchorV1._(
      paidId(p['issuance']),
      paidInt(p['revision'], 1),
      paidDigest(p['payloadDigest']),
      p['nonce'] as String,
      paidInt(p['observedAt']),
      p['status'] == 'revoked',
    );
  }
}

class CloudPaidLeaseV3 {
  const CloudPaidLeaseV3._(
    this.revision,
    this.issuedAt,
    this.expiresAt,
    this.offlineUntil,
    this.cashiers,
    this.fullOffline,
    this.payloadDigest,
  );
  final int revision, issuedAt, expiresAt, offlineUntil, cashiers;
  final bool fullOffline;
  final String payloadDigest;
}

class CloudPaidAnchorV1 {
  const CloudPaidAnchorV1._(
    this.issuance,
    this.revision,
    this.payloadDigest,
    this.nonce,
    this.observedAt,
    this.revoked,
  );
  final String issuance, payloadDigest, nonce;
  final int revision, observedAt;
  final bool revoked;
}

class CloudPaidDevicePublicKey {
  CloudPaidDevicePublicKey(Object? value) {
    final p = paidMap(value, 'crv,kty,x,y');
    if (p['crv'] != 'P-256' || p['kty'] != 'EC') paidContractError();
    paidDecode(p['x'], maximum: 43, length: 32);
    paidDecode(p['y'], maximum: 43, length: 32);
    jwk = Map.unmodifiable({
      'crv': 'P-256',
      'kty': 'EC',
      'x': p['x'],
      'y': p['y'],
    });
  }
  late final Map<String, Object?> jwk;
  String get device =>
      paidEncode(hash.sha256.convert(utf8.encode(jsonEncode(jwk))).bytes);
}

/// Exact proof-message binding is checked before the native private key sees it.
class CloudPaidChallenge {
  CloudPaidChallenge._(
    this.challenge,
    this.message,
    this.issuedAt,
    this.expiresAt,
    this.scopeKey,
    this.device,
    this.intent,
  );
  final String challenge, scopeKey, device;
  final Map<String, Object?> intent;
  final List<int> message;
  final int issuedAt, expiresAt;
  factory CloudPaidChallenge.parse(
    Object? value, {
    required CloudPaidTrust trust,
    required CloudPaidScope scope,
    required String actor,
    required String device,
    required String expectedNonce,
    required Map<String, Object?> intent,
  }) {
    final p = paidMap(
      value,
      'challenge,device,expiresAt,issuedAt,message,schema,targetBinding',
    );
    final issued = paidInt(p['issuedAt']), expires = paidInt(p['expiresAt']);
    paidId(actor, actor: true);
    paidDecode(device, maximum: 43, length: 32);
    paidDecode(p['challenge'], maximum: 43, length: 32);
    paidDecode(expectedNonce, maximum: 43, length: 32);
    if (p['schema'] is! int ||
        p['schema'] != 1 ||
        p['targetBinding'] != trust.targetBinding ||
        p['targetBinding'] != scope.targetBinding ||
        p['device'] != device ||
        p['challenge'] != expectedNonce ||
        expires <= issued ||
        expires - issued > trust.policy.challengeTtlMs) {
      paidContractError();
    }
    final expected =
        'CaveCloudDeviceProof/v1\u0000${paidCanonicalJson({'schema': 1, ...scope.toJson(), 'actor': actor, 'device': device, 'challenge': p['challenge'], 'issuedAt': issued, 'expiresAt': expires, 'intentDigest': paidHash(paidCanonicalJson(intent))})}';
    final message = paidDecode(p['message'], maximum: 4096);
    if (utf8.decode(message, allowMalformed: false) != expected) {
      paidContractError();
    }
    return CloudPaidChallenge._(
      p['challenge'] as String,
      List.unmodifiable(message),
      issued,
      expires,
      scope.key,
      device,
      Map.unmodifiable(intent),
    );
  }
}
