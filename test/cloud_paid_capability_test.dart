import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_runtime.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

class _ProbeStore extends PaidFixtureStore {
  int reads = 0;
  Object? failure;
  Completer<CloudPaidDeviceRecord?>? waiting;
  @override
  Future<CloudPaidDeviceRecord?> readActive(
    String target,
    String product,
  ) async {
    reads++;
    if (failure != null) throw failure!;
    return waiting == null ? null : await waiting!.future;
  }
}

void main() {
  late Fixture f;
  late _ProbeStore store;
  late CloudPaidRuntime runtime;
  setUp(() async {
    f = Fixture();
    await f.init();
    store = _ProbeStore();
    final target = CloudBackendTarget(
      project: 'fictional-cloud',
      database: '(default)',
      namespace: 'cloud_tenant_sets/capability_fixture',
      publicOrigin: 'https://cloud.example.test',
      accountsOrigin: 'https://accounts.example.test',
      accountsAudience: 'https://receiver.example.test',
    );
    final trust = CloudPaidTrust.parse({
      'schema': 1,
      'enabled': true,
      'targetBinding': target.binding,
      'issuer': f.trust.issuer,
      'activeKeyId': 'fixture',
      'keys': [
        {
          'keyId': 'fixture',
          'algorithm': 'Ed25519',
          'publicKey': paidEncode((await f.key.extractPublicKey()).bytes),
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
    runtime = CloudPaidRuntime.configured(
      profile: CloudNativeProfile.qualifiedRelease(
        target: target,
        targetBinding: target.binding,
        qualificationSha256: 'b' * 64,
      ),
      trust: trust,
      store: store,
      product: 'restaurants',
      supportTimeout: const Duration(milliseconds: 10),
    );
  });
  tearDown(() => runtime.dispose());
  test(
    'disabled support is zero native IO, including after disposal',
    () async {
      final disabled = CloudPaidRuntime.disabled();
      expect(await disabled.support(), CloudPaidCapability.disabled);
      disabled.dispose();
      expect(await disabled.support(), CloudPaidCapability.disabled);
      expect(store.reads, 0);
    },
  );
  test(
    'admitted null read remains unqualified and performs no custody mutation or clock',
    () async {
      expect(await runtime.support(), CloudPaidCapability.unqualified);
      expect(store.reads, 1);
      expect(store.calls, 0);
      expect(store.record, isNull);
    },
  );
  test(
    'unsupported custody cannot be masked by locally paused authority',
    () async {
      store.failure = UnsupportedError('not supported');
      await runtime.authority.pause();
      expect(await runtime.support(), CloudPaidCapability.unsupported);
      expect(store.reads, 1);
      expect(store.record, isNull);
    },
  );
  test(
    'native IO/signing failure stays unavailable rather than qualified',
    () async {
      store.failure = StateError('required signing profile unavailable');
      expect(await runtime.support(), CloudPaidCapability.unavailable);
      expect(store.reads, 1);
      expect(store.calls, 0);
    },
  );
  test(
    'timed out support retains actual-work admission until native read settles',
    () async {
      store.waiting = Completer<CloudPaidDeviceRecord?>();
      expect(await runtime.support(), CloudPaidCapability.unavailable);
      expect(await runtime.support(), CloudPaidCapability.unavailable);
      expect(
        store.reads,
        1,
        reason: 'timeout must not create unbounded native work',
      );
      store.waiting!.complete(null);
      await Future<void>.delayed(Duration.zero);
      store.waiting = null;
      expect(await runtime.support(), CloudPaidCapability.unqualified);
      expect(store.reads, 2);
      expect(store.calls, 0);
      runtime.dispose();
      expect(await runtime.support(), CloudPaidCapability.unavailable);
      expect(store.reads, 2);
    },
  );
}
