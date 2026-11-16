import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_typed_entitlement.dart';
import 'package:cave_restaurants/core/services/cloud_device_state.dart';

class Backend implements CloudDeviceStateBackend {
  CloudDeviceStateReceipt? value;
  int calls = 0;
  bool loseReply = false;
  CloudDeviceStateReceipt? replyOverride;
  Completer<void>? gate;
  @override
  Future<CloudDeviceStateReceipt?> read(
    String incarnation,
    String scope,
  ) async {
    calls++;
    await gate?.future;
    return value;
  }

  @override
  Future<CloudDeviceStateReceipt?> compareAndSwap(
    String incarnation,
    String scope,
    CloudLicenseState expected,
    CloudLicenseState next,
  ) async {
    calls++;
    await gate?.future;
    final actual = value?.state;
    if (value?.incarnation != incarnation ||
        actual == null ||
        actual.scope != scope ||
        actual.scope != expected.scope ||
        actual.version != expected.version ||
        actual.highestRevision != expected.highestRevision ||
        actual.payloadDigest != expected.payloadDigest ||
        actual.lastSeenAt != expected.lastSeenAt ||
        actual.revoked != expected.revoked) {
      return null;
    }
    value = CloudDeviceStateReceipt(incarnation: incarnation, state: next);
    if (loseReply) throw StateError('reply lost after commit');
    return replyOverride ?? value;
  }
}

void main() {
  const scope = '["issuer","org","pos","installation","device"]';
  const incarnation = 'trusted-test-device-epoch';
  CloudLicenseState record({
    int version = 0,
    int? revision,
    int time = 100,
    bool revoked = false,
    String? digest,
  }) => CloudLicenseState(
    scope: scope,
    version: version,
    highestRevision: revision,
    payloadDigest: digest,
    lastSeenAt: time,
    revoked: revoked,
  );
  late Backend backend;
  late DeviceScopedCloudLicenseStateStore store;
  late bool current;
  setUp(() {
    current = true;
    backend =
        Backend()
          ..value = CloudDeviceStateReceipt(
            incarnation: incarnation,
            state: record(),
          );
    store = DeviceScopedCloudLicenseStateStore(
      scope: scope,
      incarnation: incarnation,
      isCurrent: () => current,
      backend: backend,
    );
  });
  test('missing platform and missing record do not provision', () async {
    final absent = DeviceScopedCloudLicenseStateStore(
      scope: scope,
      incarnation: incarnation,
      isCurrent: () => true,
    );
    expect(await absent.load(scope), null);
    expect(
      await absent.compareAndSwap(scope, record(), record(version: 1)),
      false,
    );
    backend.value = null;
    expect(await store.load(scope), null);
    expect(backend.value, null);
  });
  test('foreign scope or old incarnation and malformed record deny', () async {
    expect(await store.load('foreign'), null);
    expect(backend.calls, 0);
    backend.value = CloudDeviceStateReceipt(
      incarnation: 'previous-device-epoch',
      state: record(),
    );
    expect(await store.load(scope), null);
    backend.value = CloudDeviceStateReceipt(
      incarnation: incarnation,
      state: record(revision: 1),
    );
    expect(await store.load(scope), null);
  });
  test(
    'exact durable CAS and new adapter read preserve monotonic state',
    () async {
      final old = (await store.load(scope))!;
      final next = record(version: 1, revision: 1, digest: 'a' * 64, time: 200);
      expect(await store.compareAndSwap(scope, old, next), true);
      final restarted = DeviceScopedCloudLicenseStateStore(
        scope: scope,
        incarnation: incarnation,
        isCurrent: () => true,
        backend: backend,
      );
      expect((await restarted.load(scope))!.payloadDigest, 'a' * 64);
      expect(
        await store.compareAndSwap(
          scope,
          next,
          record(version: 2, revision: 1, digest: 'b' * 64, time: 200),
        ),
        false,
      );
      expect(
        await store.compareAndSwap(
          scope,
          next,
          record(version: 2, revision: 0, digest: 'a' * 64, time: 200),
        ),
        false,
      );
      expect(
        await store.compareAndSwap(
          scope,
          next,
          record(version: 2, revision: 2, digest: 'a' * 64, time: 199),
        ),
        false,
      );
    },
  );
  test(
    'observed revocation and rollback cannot be cleared by backend receipt',
    () async {
      final revoked = record(version: 2, revoked: true, time: 200);
      backend.value = CloudDeviceStateReceipt(
        incarnation: incarnation,
        state: revoked,
      );
      expect((await store.load(scope))!.revoked, true);
      backend.value = CloudDeviceStateReceipt(
        incarnation: incarnation,
        state: record(version: 3, time: 200),
      );
      expect(await store.load(scope), null);
      backend.value = CloudDeviceStateReceipt(
        incarnation: incarnation,
        state: record(),
      );
      expect(await store.load(scope), null);
    },
  );
  for (final kind in ['incarnation', 'scope', 'unexpected']) {
    test('CAS rejects $kind receipt', () async {
      final old = (await store.load(scope))!;
      final returned = CloudLicenseState(
        scope: kind == 'scope' ? 'foreign' : scope,
        version: kind == 'unexpected' ? 2 : 1,
        highestRevision: null,
        payloadDigest: null,
        lastSeenAt: 200,
        revoked: false,
      );
      backend.replyOverride = CloudDeviceStateReceipt(
        incarnation:
            kind == 'incarnation' ? 'foreign-incarnation' : incarnation,
        state: returned,
      );
      expect(
        await store.compareAndSwap(scope, old, record(version: 1, time: 200)),
        false,
      );
    });
  }
  test('context invalidation during CAS denies committed result', () async {
    final old = (await store.load(scope))!;
    backend.gate = Completer<void>();
    final waiting = store.compareAndSwap(
      scope,
      old,
      record(version: 1, time: 200),
    );
    await Future<void>.delayed(Duration.zero);
    current = false;
    backend.gate!.complete();
    expect(await waiting, false);
    expect(backend.value!.state.version, 1);
  });
  test('backend compares full expected record not merely version', () async {
    expect(
      await backend.compareAndSwap(
        incarnation,
        scope,
        record(time: 101),
        record(version: 1, time: 200),
      ),
      null,
    );
    expect(backend.value!.state.version, 0);
  });
  test('ambiguous commit denies but retry reads persisted state', () async {
    final old = (await store.load(scope))!;
    backend.loseReply = true;
    expect(
      await store.compareAndSwap(scope, old, record(version: 1, time: 200)),
      false,
    );
    expect((await store.load(scope))!.version, 1);
  });
  test(
    'pending work is retained and context change suppresses result',
    () async {
      backend.gate = Completer<void>();
      final waiting = store.load(scope);
      await Future<void>.delayed(Duration.zero);
      expect(await store.load(scope), null);
      expect(backend.calls, 1);
      current = false;
      backend.gate!.complete();
      expect(await waiting, null);
    },
  );
}
