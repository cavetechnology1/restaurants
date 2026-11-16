import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_typed_entitlement.dart';
import 'package:cave_restaurants/core/services/license_service.dart';

class MemoryState implements CloudLicenseStateStore {
  CloudLicenseState? value;
  int reads = 0, writes = 0;
  Future<void> Function()? beforeCommit;
  bool lostReply = false;
  @override
  Future<CloudLicenseState?> load(String scope) async {
    reads++;
    return value;
  }

  @override
  Future<bool> compareAndSwap(
    String scope,
    CloudLicenseState expected,
    CloudLicenseState next,
  ) async {
    writes++;
    await beforeCommit?.call();
    if (value == null ||
        value!.version != expected.version ||
        value!.scope != scope ||
        value!.revoked) {
      return false;
    }
    value = next;
    if (lostReply) throw StateError('ambiguous committed reply');
    return true;
  }
}

class TestPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final product =
      (jsonDecode(
                File(
                  'tool/cloud_native_status_fixture.json',
                ).readAsStringSync(),
              )
              as Map)['binding']['product']
          as String;
  late SimpleKeyPair key;
  late List<int> publicKey;
  late Map<String, dynamic> payload, envelope;
  late MemoryState state;
  late CloudTypedEntitlement adapter;
  late int clock, reads;
  late bool current;
  String b64(List<int> b) => base64Url.encode(b).replaceAll('=', '');
  Future<void> sign({String domain = 'v2'}) async {
    final encoded = b64(utf8.encode(jsonEncode(payload)));
    final signature = await Ed25519().sign(
      utf8.encode(
        'CaveCloudOfflineLicense/$domain\u0000fixture-key\u0000$encoded',
      ),
      keyPair: key,
    );
    envelope = {
      'algorithm': 'Ed25519',
      'keyId': 'fixture-key',
      'payload': encoded,
      'signature': b64(signature.bytes),
    };
  }

  CloudTypedEntitlement make() => CloudTypedEntitlement(
    publicKey: publicKey,
    keyId: 'fixture-key',
    issuer: 'fixture-cloud',
    expected: {
      'organization': 'org',
      'product': product,
      'instance': 'register',
      'device': 'device',
    },
    maxLeaseMs: 1000,
    knownFeatures: {'test-feature'},
    knownQuantities: {'cashiers', 'products'},
    state: state,
    readEnvelope: () async {
      reads++;
      return envelope;
    },
    now: () => clock,
    isCurrent: () => current,
  );
  test(
    'Node ephemeral Ed25519 fixture verifies in Dart without issuer authority',
    () async {
      final f =
          jsonDecode(
                File(
                  'test/fixtures/cloud-offline-v2-node.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final d = Map<String, dynamic>.from(f['decoded'] as Map),
          memory = MemoryState();
      final v = CloudTypedEntitlement(
        publicKey: base64Url.decode(
          base64Url.normalize(f['publicKeyRawBase64Url'] as String),
        ),
        keyId: f['envelope']['keyId'],
        issuer: d['issuer'],
        expected: {
          for (final k in ['organization', 'product', 'instance', 'device'])
            k: d[k] as String,
        },
        maxLeaseMs: 3000,
        maxGraceMs: 1000,
        knownFeatures: {'reports'},
        knownQuantities: {'cashiers', 'products'},
        state: memory,
        readEnvelope: () async => Map<String, dynamic>.from(f['envelope']),
        now: () => 2000,
        isCurrent: () => true,
      );
      memory.value = CloudLicenseState(
        scope: v.scope,
        version: 0,
        highestRevision: null,
        payloadDigest: null,
        lastSeenAt: 1000,
        revoked: false,
      );
      expect(await v.allowsQuantity('cashiers', 1), true);
      expect(await v.allowsQuantity('products', 0), false);
      expect(await v.hasFeature('reports'), true);
      expect(memory.value!.highestRevision, 7);
    },
  );
  setUp(() async {
    key = await Ed25519().newKeyPair();
    publicKey = (await key.extractPublicKey()).bytes;
    clock = 200;
    reads = 0;
    current = true;
    state = MemoryState();
    payload = {
      'schema': 2,
      'issuer': 'fixture-cloud',
      'organization': 'org',
      'product': product,
      'instance': 'register',
      'device': 'device',
      'revision': 1,
      'issuedAt': 100,
      'expiresAt': 1000,
      'offlineUntil': 1000,
      'features': ['test-feature'],
      'limits': {
        'cashiers': {'kind': 'finite', 'value': 2},
        'products': {'kind': 'finite', 'value': 0},
      },
    };
    await sign();
    adapter = make();
    // Explicit trusted test provisioning. The adapter itself never creates state.
    state.value = CloudLicenseState(
      scope: adapter.scope,
      version: 0,
      highestRevision: null,
      payloadDigest: null,
      lastSeenAt: 100,
      revoked: false,
    );
  });
  test(
    'signed finite zero is zero; every paid check commits fresh state',
    () async {
      expect(await adapter.allowsQuantity('cashiers', 1), true);
      expect(await adapter.allowsQuantity('cashiers', 2), false);
      expect(await adapter.allowsQuantity('products', 0), false);
      expect(await adapter.hasFeature('test-feature'), true);
      expect(state.writes, 4);
      final before = reads;
      expect(await adapter.allowsQuantity('unknown', 0), false);
      expect(await adapter.allowsQuantity('cashiers', -1), false);
      expect(await adapter.hasFeature('unknown'), false);
      expect(reads, before);
    },
  );
  test('paid feature service seam is explicit and freshly verified', () async {
    expect(
      await LicenseService().canUseCloudPaidFeature('test-feature'),
      false,
    );
    expect(reads, 0);
    final service = LicenseService(cloudEntitlement: adapter);
    expect(await service.canUseCloudPaidFeature('unknown'), false);
    expect(reads, 0);
    expect(await service.canUseCloudPaidFeature('test-feature'), true);
    expect(state.writes, 1);
    expect(await service.canUseCloudPaidFeature('test-feature'), true);
    expect(state.writes, 2);
    current = false;
    expect(await service.canUseCloudPaidFeature('test-feature'), false);
    expect(await service.canCreateLocally('cashiers', 0), true);
  });
  test(
    'LicenseService bypasses sentinel conversion and free path does no IO',
    () async {
      final service = LicenseService(cloudEntitlement: adapter);
      expect(await service.canCreateLocally('products', 999999), true);
      expect(await service.canCreateLocally('customers', 999999), true);
      expect(await service.canCreateLocally('cashiers', 0), true);
      expect(reads, 0);
      expect(state.reads, 0);
      payload['limits']['cashiers']['value'] = 0;
      await sign();
      expect(await service.canCreateLocally('cashiers', 1), false);
      expect(await service.canCreateLocally('unknown', 0), false);
      expect(await service.canCreateLocally('cashiers', -1), false);
      expect((await service.localLimits())['cashiers'], 1);
    },
  );
  for (final denial in ['expired', 'revoked', 'unavailable', 'disconnected']) {
    test(
      'paid $denial leaves synthetic sale, dues and rate snapshot unchanged',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'synthetic_license_records_',
        );
        final previous = PathProviderPlatform.instance;
        PathProviderPlatform.instance = TestPaths(root.path);
        try {
          await AppDatabase.instance.init();
          await PreferencesService().ensureTable();
          final owner = await AuthService().completeFirstRunSetup(
            displayName: 'Synthetic owner',
            username: 'owner',
            password: '',
            signInMode: 'open',
          );
          final db = AppDatabase.instance.db;
          final customer = await db.insert('customers', {
            'name': 'Synthetic debtor',
            'total_spent': 100,
            'total_orders': 1,
          });
          // Existing persisted-record fixture, not a sale workflow or real payment.
          await db.insert('orders', {
            'receipt_number': 'SYNTHETIC-HISTORICAL',
            'customer_id': customer,
            'user_id': owner.id,
            'subtotal': 100,
            'total_amount': 100,
            'paid_amount': 25,
            'due_amount': 75,
            'currency_code': 'LBP',
            'exchange_rate': 89500.0,
            'payment_method': 'due',
            'status': 'completed',
          });
          final orders = await db.query('orders');
          final customers = await db.query('customers');
          final service = LicenseService(cloudEntitlement: adapter);
          expect(await service.canUseCloudPaidFeature('test-feature'), true);
          if (denial == 'expired') clock = 1000;
          if (denial == 'disconnected') current = false;
          if (denial == 'unavailable') state.value = null;
          if (denial == 'revoked') {
            final old = state.value!;
            state.value = CloudLicenseState(
              scope: old.scope,
              version: old.version + 1,
              highestRevision: old.highestRevision,
              payloadDigest: old.payloadDigest,
              lastSeenAt: clock,
              revoked: true,
            );
          }
          expect(await service.canUseCloudPaidFeature('test-feature'), false);
          expect(await service.canCreateLocally('cashiers', 1), false);
          expect(await service.canCreateLocally('products', 100000), true);
          expect(await service.canCreateLocally('customers', 100000), true);
          expect(await service.localLimits(), LicenseService.freeTierLimits);
          expect(await db.query('orders'), orders);
          expect(await db.query('customers'), customers);
          await AppDatabase.instance.close();
          await AppDatabase.instance.init();
          expect(await AppDatabase.instance.db.query('orders'), orders);
          expect(await AppDatabase.instance.db.query('customers'), customers);
        } finally {
          await AppDatabase.instance.close();
          PathProviderPlatform.instance = previous;
          await root.delete(recursive: true);
        }
      },
    );
  }
  test(
    'actual AuthService preserves free first employee and typed paid capacity',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'synthetic_v2_capacity_',
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = TestPaths(root.path);
      try {
        await AppDatabase.instance.init();
        await PreferencesService().ensureTable();
        final auth = AuthService(
          license: LicenseService(cloudEntitlement: adapter),
        );
        await auth.completeFirstRunSetup(
          displayName: 'Synthetic owner',
          username: 'owner',
          password: '',
          signInMode: 'open',
        );
        await auth.createUser(
          username: 'first',
          displayName: 'First',
          role: 'cashier',
          password: '',
        );
        expect(
          reads,
          0,
          reason: 'No account, license or state required for free baseline',
        );
        payload['limits']['cashiers']['value'] = 0;
        await sign();
        await expectLater(
          auth.createUser(
            username: 'second',
            displayName: 'Second',
            role: 'cashier',
            password: '',
          ),
          throwsStateError,
        );
        payload['limits']['cashiers']['value'] = 2;
        payload['revision'] = 2;
        await sign();
        await auth.createUser(
          username: 'second',
          displayName: 'Second',
          role: 'cashier',
          password: '',
        );
        await expectLater(
          auth.createUser(
            username: 'third',
            displayName: 'Third',
            role: 'cashier',
            password: '',
          ),
          throwsStateError,
        );
        final previousState = state.value!;
        state.value = CloudLicenseState(
          scope: previousState.scope,
          version: previousState.version + 1,
          highestRevision: previousState.highestRevision,
          payloadDigest: previousState.payloadDigest,
          lastSeenAt: clock,
          revoked: true,
        );
        await expectLater(
          auth.createUser(
            username: 'third',
            displayName: 'Third',
            role: 'cashier',
            password: '',
          ),
          throwsStateError,
        );
        expect(
          (await AppDatabase.instance.db.query('users')).length,
          3,
          reason: 'Revocation does not delete existing users',
        );
      } finally {
        await AppDatabase.instance.close();
        PathProviderPlatform.instance = previous;
        await root.delete(recursive: true);
      }
    },
  );
  test(
    'same revision different signed payload and lower revision deny',
    () async {
      expect(await adapter.hasFeature('test-feature'), true);
      payload['limits']['cashiers']['value'] = 8;
      await sign();
      expect(await adapter.allowsQuantity('cashiers', 3), false);
      payload['revision'] = 0;
      await sign();
      expect(await adapter.hasFeature('test-feature'), false);
      expect(state.writes, 1);
    },
  );
  test('missing foreign corrupt or revoked state never auto resets', () async {
    final initial = state.value!;
    for (final record in <CloudLicenseState?>[
      null,
      CloudLicenseState(
        scope: 'foreign',
        version: 0,
        highestRevision: null,
        payloadDigest: null,
        lastSeenAt: 100,
        revoked: false,
      ),
      CloudLicenseState(
        scope: initial.scope,
        version: -1,
        highestRevision: null,
        payloadDigest: null,
        lastSeenAt: 100,
        revoked: false,
      ),
      CloudLicenseState(
        scope: initial.scope,
        version: 0,
        highestRevision: 1,
        payloadDigest: null,
        lastSeenAt: 100,
        revoked: false,
      ),
      CloudLicenseState(
        scope: initial.scope,
        version: 0,
        highestRevision: null,
        payloadDigest: null,
        lastSeenAt: 100,
        revoked: true,
      ),
    ]) {
      state.value = record;
      expect(await adapter.hasFeature('test-feature'), false);
    }
    expect(state.writes, 0);
  });
  test('expiry rollback stale scope and revoke during CAS deny', () async {
    final initial = state.value!;
    for (final mode in ['expiry', 'rollback', 'scope', 'revoked']) {
      state.value = initial;
      clock = 200;
      current = true;
      state.beforeCommit = () async {
        if (mode == 'expiry') clock = 1000;
        if (mode == 'rollback') clock = 199;
        if (mode == 'scope') current = false;
        if (mode == 'revoked') {
          state.value = CloudLicenseState(
            scope: initial.scope,
            version: 1,
            highestRevision: null,
            payloadDigest: null,
            lastSeenAt: 200,
            revoked: true,
          );
        }
      };
      expect(await adapter.hasFeature('test-feature'), false);
    }
  });
  test(
    'ambiguous CAS reply denies paid; subsequent retry uses stored digest',
    () async {
      state.lostReply = true;
      expect(await adapter.hasFeature('test-feature'), false);
      expect(state.value!.highestRevision, 1);
      state.lostReply = false;
      expect(await adapter.hasFeature('test-feature'), true);
      expect(state.value!.version, 2);
    },
  );
  test(
    'expired newer signed revision advances floor without granting rights',
    () async {
      expect(await adapter.hasFeature('test-feature'), true);
      final old = Map<String, dynamic>.of(envelope);
      payload['revision'] = 2;
      payload['expiresAt'] = 150;
      payload['offlineUntil'] = 150;
      await sign();
      expect(await adapter.hasFeature('test-feature'), false);
      expect(state.value!.highestRevision, 2);
      envelope = old;
      expect(await adapter.hasFeature('test-feature'), false);
    },
  );
  test(
    'timeout denies rights and retains slot until late CAS settles',
    () async {
      final gate = Completer<void>();
      state.beforeCommit = () => gate.future;
      expect(await adapter.hasFeature('test-feature'), false);
      final before = reads;
      expect(await adapter.hasFeature('test-feature'), false);
      expect(reads, before);
      gate.complete();
      await Future<void>.delayed(Duration.zero);
      state.beforeCommit = null;
      expect(state.value!.highestRevision, 1);
      expect(await adapter.hasFeature('test-feature'), true);
    },
  );
  test(
    'post-CAS observed clock high-water survives denial and later rollback',
    () async {
      state.beforeCommit = () async {
        clock = 1000;
      };
      expect(await adapter.hasFeature('test-feature'), false);
      state.beforeCommit = null;
      clock = 200;
      expect(await adapter.hasFeature('test-feature'), false);
    },
  );
  test('successful post-CAS later clock cannot roll back', () async {
    state.beforeCommit = () async {
      clock = 500;
    };
    expect(await adapter.hasFeature('test-feature'), true);
    state.beforeCommit = null;
    clock = 200;
    expect(await adapter.hasFeature('test-feature'), false);
  });
  test('competing verification CAS cannot overwrite higher revision', () async {
    final gate = Completer<void>(), entered = Completer<void>();
    state.beforeCommit = () async {
      if (!entered.isCompleted) {
        entered.complete();
        await gate.future;
      }
    };
    final low = adapter.hasFeature('test-feature');
    await entered.future;
    payload['revision'] = 2;
    await sign();
    final high = make();
    expect(await high.hasFeature('test-feature'), true);
    gate.complete();
    expect(await low, false);
    expect(state.value!.highestRevision, 2);
  });
  test(
    'v1 unknown key bad signature foreign scope malformed limits deny',
    () async {
      final original = jsonDecode(jsonEncode(payload)) as Map<String, dynamic>;
      for (final mode in [
        'v1',
        'key',
        'signature',
        'scope',
        'unknown',
        'null',
        'negative',
        'unlimited',
        'float',
        'extra',
      ]) {
        payload = jsonDecode(jsonEncode(original));
        if (mode == 'v1') payload['schema'] = 1;
        if (mode == 'scope') payload['organization'] = 'other';
        if (mode == 'unknown') {
          payload['limits']['unknown'] = {'kind': 'finite', 'value': 2};
        }
        if (mode == 'null') payload['limits']['cashiers'] = null;
        if (mode == 'negative') payload['limits']['cashiers']['value'] = -1;
        if (mode == 'unlimited') {
          payload['limits']['cashiers'] = {'kind': 'unlimited'};
        }
        if (mode == 'float') payload['limits']['cashiers']['value'] = 2.0;
        if (mode == 'extra') payload['extra'] = true;
        await sign(domain: mode == 'v1' ? 'v1' : 'v2');
        if (mode == 'key') envelope['keyId'] = 'other';
        if (mode == 'signature') {
          envelope['signature'] = b64(List.filled(64, 0));
        }
        expect(await adapter.hasFeature('test-feature'), false, reason: mode);
      }
      expect(state.writes, 0);
    },
  );
}
