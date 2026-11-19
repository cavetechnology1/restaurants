import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_authority.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management_models.dart';

const boot = '01234567-89ab-cdef-0123-456789abcdef';

class PaidFixtureStore
    implements CloudPaidDeviceStore, CloudPaidResolvableDeviceStore {
  CloudPaidDeviceRecord? record;
  String? selected;
  var sample = CloudPaidClockSample(boot: boot, continuousMs: 100);
  int calls = 0;
  bool failCas = false;
  bool failPause = false;
  Future<void> Function()? beforeCas;
  Future<void> Function()? beforeClock;
  @override
  Future<CloudPaidDeviceRecord> prepare(CloudPaidScope scope) async {
    calls++;
    if (record == null) throw StateError('fixture explicitly seeds native key');
    return record!;
  }

  @override
  Future<CloudPaidDeviceRecord?> read(CloudPaidScope scope) async {
    calls++;
    return record?.scope.key == scope.key ? record : null;
  }

  @override
  Future<CloudPaidDeviceRecord?> readActive(
    String targetBinding,
    String product,
  ) async {
    calls++;
    return selected == record?.scope.key ? record : null;
  }

  @override
  Future<CloudPaidClockSample> clock() async {
    calls++;
    if (beforeClock != null) await beforeClock!();
    return sample;
  }

  @override
  Future<String> sign(CloudPaidScope scope, List<int> message) async =>
      paidEncode([0x30, 6, 2, 1, 1, 2, 1, 1]);
  @override
  Future<bool> compareAndSwap(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> next, {
    required bool select,
  }) async {
    calls++;
    if (beforeCas != null) await beforeCas!();
    if (failCas ||
        record?.version != expected.version ||
        record?.epoch != expected.epoch) {
      return false;
    }
    record = CloudPaidDeviceRecord(
      scope: expected.scope,
      version: expected.version + 1,
      epoch: expected.epoch + 1,
      attempt: expected.attempt,
      receipt: expected.receipt,
      publicKey: expected.publicKey,
      state: Map.unmodifiable(next),
    );
    if (select) selected = expected.scope.key;
    return true;
  }

  @override
  Future<CloudPaidDeviceRecord> prepareOperation(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> intent,
  ) async {
    calls++;
    if (record?.version != expected.version ||
        record?.epoch != expected.epoch) {
      throw StateError('CAS conflict');
    }
    if (record?.attempt != null &&
        paidCanonicalJson(record!.attempt) != paidCanonicalJson(intent)) {
      throw StateError('immutable pending intent');
    }
    if (record?.receipt != null &&
        paidCanonicalJson(record!.receipt!['intent']) ==
            paidCanonicalJson(intent)) {
      return record!;
    }
    record = CloudPaidDeviceRecord(
      scope: expected.scope,
      version: expected.version + 1,
      epoch: expected.epoch + 1,
      publicKey: expected.publicKey,
      state: expected.state,
      attempt: Map.unmodifiable(intent),
      receipt: expected.receipt,
    );
    return record!;
  }

  @override
  Future<bool> finishOperation(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> intent,
    Map<String, Object?> response,
  ) async {
    calls++;
    if (record?.version != expected.version ||
        record?.epoch != expected.epoch ||
        paidCanonicalJson(record?.attempt) != paidCanonicalJson(intent)) {
      return false;
    }
    record = CloudPaidDeviceRecord(
      scope: expected.scope,
      version: expected.version + 1,
      epoch: expected.epoch + 1,
      publicKey: expected.publicKey,
      state: expected.state,
      receipt: Map.unmodifiable({
        'intent': Map.unmodifiable(intent),
        'response': Map.unmodifiable(response),
      }),
    );
    return true;
  }

  @override
  Future<bool> finishResolution(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> intent,
    Map<String, Object?> raw,
  ) async {
    calls++;
    if (record?.version != expected.version ||
        record?.epoch != expected.epoch ||
        paidCanonicalJson(record?.attempt) != paidCanonicalJson(intent)) {
      return false;
    }
    final wire = {...intent}..remove('actor');
    final resolution = CloudPaidResolution.parse(
      raw,
      scope: expected.scope,
      actor: intent['actor'] as String,
      intent: wire,
    );
    record = CloudPaidDeviceRecord(
      scope: expected.scope,
      version: expected.version + 1,
      epoch: expected.epoch + 1,
      publicKey: expected.publicKey,
      state: expected.state,
      receipt: Map.unmodifiable({
        'intent': Map.unmodifiable(intent),
        'response': resolution.response,
        'resolution': resolution.toJson(),
      }),
    );
    return true;
  }

  @override
  Future<void> pause(String targetBinding, String product) async {
    calls++;
    if (failPause) {
      throw UnsupportedError('fictional unavailable native custody');
    }
    selected = null;
    final prior = record;
    if (prior != null) {
      record = CloudPaidDeviceRecord(
        scope: prior.scope,
        version: prior.version + 1,
        epoch: prior.epoch + 1,
        publicKey: prior.publicKey,
        state: prior.state == null ? null : {...prior.state!, 'paused': true},
        attempt: prior.attempt,
        receipt: prior.receipt,
      );
    }
  }
}

class Fixture {
  late SimpleKeyPair key;
  late CloudPaidTrust trust;
  Fixture({CloudPaidScope? scope})
    : scope =
          scope ??
          CloudPaidScope(
            targetBinding: 'a' * 64,
            organization: 'org',
            product: 'restaurants',
            instance: 'installation',
          );
  final CloudPaidScope scope;
  final public = CloudPaidDevicePublicKey({
    'crv': 'P-256',
    'kty': 'EC',
    'x': paidEncode(List.filled(32, 1)),
    'y': paidEncode(List.filled(32, 2)),
  });
  final store = PaidFixtureStore();
  late CloudPaidAuthority authority;
  Future<void> init() async {
    key = await Ed25519().newKeyPairFromSeed(List.generate(32, (i) => i));
    trust = CloudPaidTrust.parse({
      'schema': 1,
      'enabled': true,
      'targetBinding': scope.targetBinding,
      'issuer': 'cave-cloud',
      'activeKeyId': 'fixture',
      'keys': [
        {
          'keyId': 'fixture',
          'algorithm': 'Ed25519',
          'publicKey': paidEncode((await key.extractPublicKey()).bytes),
          'state': 'active',
        },
      ],
      'policy': {
        'revision': 'fixture-policy-v1',
        'maxLeaseMs': 10000,
        'maxOfflineMs': 20000,
        'refreshBeforeMs': 1000,
        'challengeTtlMs': 1000,
        'maxDevicesPerInstallation': 2,
        'consumerRoles': ['owner', 'billing'],
      },
    });
    store.record = CloudPaidDeviceRecord(
      scope: scope,
      version: 0,
      publicKey: public,
      state: null,
    );
    authority = CloudPaidAuthority(
      trust: trust,
      store: store,
      product: 'restaurants',
    );
  }

  Map<String, Object?> payload({
    int revision = 1,
    int cashiers = 2,
    int issuedAt = 10000,
    int expiresAt = 20000,
    int offlineUntil = 30000,
  }) => {
    'schema': 3,
    'targetBinding': scope.targetBinding,
    'issuer': trust.issuer,
    'policyRevision': 'fixture-policy-v1',
    'organization': scope.organization,
    'product': scope.product,
    'instance': scope.instance,
    'device': public.device,
    'revision': revision,
    'issuedAt': issuedAt,
    'expiresAt': expiresAt,
    'offlineUntil': offlineUntil,
    'features': [],
    'limits': {
      'cashiers': {'kind': 'finite', 'value': cashiers},
    },
  };
  Future<Map<String, Object?>> signed(
    Map<String, Object?> payload, {
    String domain = 'CaveCloudOfflineLicense/v3',
    String keyId = 'fixture',
  }) async {
    final encoded = paidEncode(utf8.encode(jsonEncode(payload))),
        bytes = utf8.encode('$domain\u0000$keyId\u0000$encoded');
    final signature = await Ed25519().sign(bytes, keyPair: key);
    return {
      'algorithm': 'Ed25519',
      'keyId': keyId,
      'payload': encoded,
      'signature': paidEncode(signature.bytes),
    };
  }

  CloudPaidChallenge challenge({
    String issuance = 'issuance',
    String? nonce,
    CloudPaidScope? useScope,
  }) {
    final s = useScope ?? scope,
        token = nonce ?? paidEncode(List.filled(32, 3)),
        intent = <String, Object?>{
          'operation': 'license.deliver',
          'device': public.device,
          'issuance': issuance,
        };
    final body = {
      'schema': 1,
      ...s.toJson(),
      'actor': 'accounts:owner',
      'device': public.device,
      'challenge': token,
      'issuedAt': 10000,
      'expiresAt': 11000,
      'intentDigest': paidHash(paidCanonicalJson(intent)),
    };
    return CloudPaidChallenge.parse(
      {
        'schema': 1,
        'targetBinding': s.targetBinding,
        'challenge': token,
        'issuedAt': 10000,
        'expiresAt': 11000,
        'device': public.device,
        'message': paidEncode(
          utf8.encode(
            'CaveCloudDeviceProof/v1\u0000${paidCanonicalJson(body)}',
          ),
        ),
      },
      trust: trust,
      scope: s,
      actor: 'accounts:owner',
      device: public.device,
      expectedNonce: token,
      intent: intent,
    );
  }

  Future<Map<String, Object?>> delivery({
    int revision = 1,
    int cashiers = 2,
    String? nonce,
    int observedAt = 10010,
    String issuance = 'issuance',
    bool revoked = false,
    Map<String, Object?>? leasePayload,
  }) async {
    final lease = await signed(
      leasePayload ?? payload(revision: revision, cashiers: cashiers),
    );
    final anchor = {
      'schema': 1,
      'targetBinding': scope.targetBinding,
      'issuer': trust.issuer,
      'policyRevision': 'fixture-policy-v1',
      'organization': scope.organization,
      'product': scope.product,
      'instance': scope.instance,
      'device': public.device,
      'issuance': issuance,
      'revision': revision,
      'payloadDigest': paidHash(lease['payload'] as String),
      'nonce': nonce ?? paidEncode(List.filled(32, 3)),
      'observedAt': observedAt,
      'status': revoked ? 'revoked' : 'active',
    };
    return {
      'schema': 1,
      'targetBinding': scope.targetBinding,
      'issuance': issuance,
      'envelope': revoked ? null : lease,
      'timeAnchor': await signed(anchor, domain: 'CaveCloudOfflineAnchor/v1'),
    };
  }

  Future<bool> accept(
    Map<String, Object?> delivery, {
    CloudPaidChallenge? proof,
    CloudPaidClockSample? started,
    bool Function()? isCurrent,
  }) => authority.acceptDelivery(
    scope: scope,
    challenge: proof ?? challenge(),
    started: started ?? store.sample,
    delivery: delivery,
    isCurrent: isCurrent ?? () => true,
  );
}
