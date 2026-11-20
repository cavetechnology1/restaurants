// Explicit source/SDK/emulator pairing. Test P256 custody is ephemeral memory;
// this test does NOT qualify production macOS Keychain or real providers.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_models.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_workspace_access.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management_journal.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management_models.dart';
import 'package:cave_restaurants/core/services/cloud_paid_authority.dart';
import 'package:cave_restaurants/core/services/cloud_paid_delivery.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';
import 'fixtures/cloud_paid_native_fixture.dart' show PaidFixtureStore, boot;

class _LoopbackHttp extends HttpOverrides {}

class _Sessions implements CloudSessionProvider {
  _Sessions(this.token);
  final String token;
  @override
  String? currentSessionKey = 'paid-pairing-owner';
  @override
  Future<CloudSessionLease> lease() async => CloudSessionLease(
    token: token,
    issuer: 'https://accounts.cave.technology',
    audience: 'https://cloud.cave.technology',
    clientId: 'cave-restaurants-native',
    sessionKey: currentSessionKey!,
    expiresAt: DateTime.utc(2027),
  );
}

class _AccountsBroker implements CloudAccountsBroker {
  _AccountsBroker(this.token);
  final String token;
  @override
  Future<CloudAccountsGrant> connect() async => CloudAccountsGrant(
    token: token,
    issuer: 'https://accounts.cave.technology',
    audience: 'https://cloud.cave.technology',
    clientId: 'cave-restaurants-native',
    expiresAt: DateTime.utc(2027),
  );
  @override
  Future<void> revoke(CloudAccountsGrant grant) async {}
}

class _EphemeralDevice extends PaidFixtureStore {
  _EphemeralDevice() {
    final pair = CryptoUtils.generateEcKeyPair(curve: 'prime256v1');
    _private = pair.privateKey as ECPrivateKey;
    final public = pair.publicKey as ECPublicKey;
    key = CloudPaidDevicePublicKey({
      'crv': 'P-256',
      'kty': 'EC',
      'x': paidEncode(_coordinate(public.Q!.x!.toBigInteger()!)),
      'y': paidEncode(_coordinate(public.Q!.y!.toBigInteger()!)),
    });
  }
  late final ECPrivateKey _private;
  late final CloudPaidDevicePublicKey key;
  static List<int> _coordinate(BigInt n) {
    final hex = n.toRadixString(16).padLeft(64, '0');
    return [
      for (var i = 0; i < 64; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];
  }

  @override
  Future<CloudPaidDeviceRecord> prepare(CloudPaidScope scope) async {
    calls++;
    record ??= CloudPaidDeviceRecord(
      scope: scope,
      version: 0,
      publicKey: key,
      state: null,
    );
    if (record!.scope.key != scope.key) {
      throw StateError('test fixture never resets a used key');
    }
    return record!;
  }

  @override
  Future<String> sign(CloudPaidScope scope, List<int> message) async {
    if (record?.scope.key != scope.key ||
        !utf8.decode(message).startsWith('CaveCloudDeviceProof/v1\u0000')) {
      throw StateError('wrong test proof scope');
    }
    final signature = CryptoUtils.ecSign(
      _private,
      Uint8List.fromList(message),
      algorithmName: 'SHA-256/DET-ECDSA',
    );
    return paidEncode(
      base64.decode(CryptoUtils.ecSignatureToBase64(signature)),
    );
  }
}

class _Server {
  _Server(this.process) {
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          try {
            final v = Map<String, Object?>.from(jsonDecode(line) as Map);
            if (v['type'] == 'ready') {
              ready.complete(v);
              return;
            }
            final waiter = pending.remove(v['id']);
            if (v.containsKey('error')) {
              waiter?.completeError(StateError(v['error'] as String));
            } else {
              waiter?.complete(Map<String, Object?>.from(v['result'] as Map));
            }
          } catch (e) {
            if (!ready.isCompleted) ready.completeError(e);
          }
        });
    process.stderr.transform(utf8.decoder).listen((value) {
      if (diagnostics.length < 16000) diagnostics.write(value);
    });
    process.exitCode.then((code) {
      if (!ready.isCompleted) {
        ready.completeError(
          StateError('Owned paid pairing server exited $code: $diagnostics'),
        );
      }
      for (final waiter in pending.values) {
        if (!waiter.isCompleted) {
          waiter.completeError(StateError('Owned server exited $code'));
        }
      }
      pending.clear();
    });
  }
  final Process process;
  final ready = Completer<Map<String, Object?>>(),
      pending = <int, Completer<Map<String, Object?>>>{},
      diagnostics = StringBuffer();
  int next = 0;
  bool closed = false;
  Future<Map<String, Object?>> control(
    String op, [
    Map<String, Object?> args = const {},
  ]) async {
    final id = ++next, c = Completer<Map<String, Object?>>();
    pending[id] = c;
    process.stdin.writeln(jsonEncode({'id': id, 'op': op, ...args}));
    await process.stdin.flush();
    return c.future.timeout(const Duration(seconds: 20));
  }

  Future<Map<String, Object?>> close() async {
    if (closed) return {};
    closed = true;
    try {
      final result = await control('shutdown');
      await process.stdin.close();
      expect(await process.exitCode.timeout(const Duration(seconds: 10)), 0);
      return result;
    } finally {
      process.kill();
    }
  }
}

void main() {
  final fullOffline =
      Platform.environment['CAVE_TEST_PAID_FULL_OFFLINE'] == '1';
  final cloud = Platform.environment['CAVE_CLOUD_SOURCE'],
      configured =
          cloud?.startsWith('/') == true &&
          Platform.environment['CLOUD_TEST_ADMIN_SDK']?.startsWith('/') ==
              true &&
          Platform.environment['CLOUD_TEST_FIRESTORE_HOST'] == '127.0.0.1:8799';
  test(
    'actual qualified Cloud management pairs with Dart closure, existing-installation replacement, paid-period issue and signed delivery',
    () async {
      final process = await Process.start('node', [
            '--experimental-strip-types',
            'tool/cloud_paid_pairing_server.mjs',
            cloud!,
            'restaurants',
          ], workingDirectory: Directory.current.path),
          server = _Server(process);
      addTearDown(server.close);
      final ready = await server.ready.future.timeout(
        const Duration(seconds: 30),
      );
      expect(ready['fixtureOnly'], true);
      expect(ready['qualifiedNativeExport'], true);
      expect(
        ready['sourceWorktreeClean'] == true ||
            Platform.environment['CAVE_CLOUD_PAID_PAIRING_ALLOW_DIRTY'] == '1',
        true,
      );
      expect(ready['sourceCommit'], matches(RegExp(r'^[a-f0-9]{40}$')));
      expect(ready['sourceDigest'], matches(RegExp(r'^[a-f0-9]{64}$')));
      final target = ready['target'] as Map,
          port = ready['port'] as int,
          tokens = ready['tokens'] as Map,
          trust = CloudPaidTrust.parse(ready['trust']),
          rawScope = ready['scope'] as Map;
      final scope = CloudCommercialScope(
        actor: 'owner',
        role: 'owner',
        organization: rawScope['organization'] as String,
        product: 'restaurants',
        instance: rawScope['instance'] as String,
        targetBinding: ready['targetBinding'] as String,
      );
      var now = DateTime.fromMillisecondsSinceEpoch(
        ready['now'] as int,
        isUtc: true,
      );
      final network = IOClient(
        HttpOverrides.runWithHttpOverrides(() => HttpClient(), _LoopbackHttp()),
      );
      addTearDown(network.close);
      final bridge = MockClient((request) async {
        expect(request.url.origin, target['publicOrigin']);
        expect(request.url.path, '/native/restaurants/v1/commands');
        expect(request.headers['x-cave-cloud-target'], trust.targetBinding);
        expect(request.headers.containsKey('cookie'), false);
        expect(request.headers.containsKey('origin'), false);
        final local =
            http.Request(
                request.method,
                Uri.http('127.0.0.1:$port', request.url.path),
              )
              ..followRedirects = false
              ..maxRedirects = 0
              ..headers.addAll(request.headers)
              ..bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await network.send(local));
      });
      addTearDown(bridge.close);
      final store = _EphemeralDevice(),
          authority = CloudPaidAuthority(
            trust: trust,
            store: store,
            product: 'restaurants',
          ),
          sessions = _Sessions(tokens['owner'] as String);
      final gateway = HttpCloudPaidGateway(
        origin: Uri.parse(target['publicOrigin'] as String),
        accountsOrigin: target['accountsOrigin'] as String,
        clientId: 'cave-restaurants-native',
        targetBinding: trust.targetBinding,
        sessions: sessions,
        client: bridge,
        now: () => now,
      );
      var delivery = CloudPaidDelivery(
        trust: trust,
        store: store,
        authority: authority,
        gateway: gateway,
      );
      // Actual raw export must reject target mismatch before any database work.
      final before = await server.control('stats');
      for (final header in [null, '0' * 64]) {
        final response = await network.post(
          Uri.http('127.0.0.1:$port', '/native/restaurants/v1/commands'),
          headers: {
            'authorization': 'Bearer ${tokens['owner']}',
            'content-type': 'application/json',
            if (header != null) 'x-cave-cloud-target': header,
          },
          body: jsonEncode({
            'action': 'license.status',
            ...scope.toQuery(),
            'device': store.key.device,
          }),
        );
        expect(response.statusCode, 403);
        expect(response.headers['x-cave-cloud-target'], trust.targetBinding);
      }
      expect(
        (await server.control('stats'))['databaseTransactions'],
        before['databaseTransactions'],
      );
      expect(await authority.allowsEmployeeAddition(0), true);
      expect(store.calls, 0);
      expect(
        await delivery.enroll(
          scope,
          request: 'dart_enroll',
          isCurrent: () => true,
        ),
        isNotNull,
      );
      expect(
        (await delivery.status(scope, isCurrent: () => true))!.registration,
        CloudPaidDeviceRegistration.registered,
      );
      // A prior client may have retained an uncommitted impossible CAS request.
      // Only the same canonical request's authenticated terminal closure may end it.
      final unresolved = {
        'actor': scope.actor,
        'operation': 'license.issue',
        'request': 'dart_closed',
        'device': store.key.device,
        'order': ready['order'],
        'expectedRevision': 9,
      };
      await store.prepareOperation(store.record!, unresolved);
      final closed = await delivery.resolveSaved(
        scope,
        acknowledged: true,
        isCurrent: () => true,
      );
      expect(closed!.status, CloudPaidResolutionStatus.closedWithoutCommit);
      expect(store.record!.attempt, isNull);
      expect(store.record!.receipt!['resolution'], closed.toJson());
      final eligible = await delivery.eligibility(
        scope,
        order: ready['order'] as String,
        isCurrent: () => true,
      );
      expect(eligible!.decision, CloudPaidEligibilityDecision.issue);
      expect(eligible.revision, 0);
      final first = await delivery.issue(
        scope,
        request: 'dart_issue',
        order: ready['order'] as String,
        expectedRevision: 0,
        isCurrent: () => true,
      );
      expect(first?['issuance'], 'dart_issue');
      expect(first?['revision'], 1);
      expect(await authority.allowsEmployeeAddition(1), false);
      expect(
        await delivery.deliver(
          scope,
          issuance: 'dart_issue',
          isCurrent: () => true,
        ),
        true,
      );
      expect(await authority.allowsEmployeeAddition(2), true);
      expect(await authority.allowsFullOffline(), fullOffline);
      expect(await authority.allowsEmployeeAddition(3), false);
      expect((await authority.inspect()).effectiveTotal, 3);
      // The restaurants product is a real bound installation in the same fixture.
      // Its canonical device/stream lookup cannot borrow this product's key.
      final otherResponse = await network.post(
        Uri.http('127.0.0.1:$port', '/native/pos/v1/commands'),
        headers: {
          'authorization': 'Bearer ${tokens['owner']}',
          'content-type': 'application/json',
          'x-cave-cloud-target': trust.targetBinding,
        },
        body: jsonEncode({
          'action': 'license.status',
          'organization': scope.organization,
          'product': 'pos',
          'instance': 'pos_paid_install',
          'device': store.key.device,
        }),
      );
      expect(otherResponse.statusCode, 200);
      final otherStatus = jsonDecode(otherResponse.body) as Map;
      expect(otherStatus['registration'], 'absent');
      expect(otherStatus['revision'], 0);
      expect(otherStatus['issuance'], isNull);
      final wrongRoute = await network.post(
        Uri.http('127.0.0.1:$port', '/native/restaurants/v1/commands'),
        headers: {
          'authorization': 'Bearer ${tokens['owner']}',
          'content-type': 'application/json',
          'x-cave-cloud-target': trust.targetBinding,
        },
        body: jsonEncode({
          'action': 'license.status',
          'organization': scope.organization,
          'product': 'pos',
          'instance': 'pos_paid_install',
          'device': store.key.device,
        }),
      );
      expect(wrongRoute.statusCode, isNot(200));

      // Same purchased coverage can refresh only through its retained series. A
      // lost committed reply must replay the original request and revision exactly.
      now = now.add(const Duration(milliseconds: 800));
      await server.control('advance', {'now': now.millisecondsSinceEpoch});
      store.sample = CloudPaidClockSample(boot: boot, continuousMs: 900);
      await server.control('lose', {'action': 'license.refresh'});
      expect(
        await delivery.issue(
          scope,
          request: 'dart_refresh',
          order: ready['order'] as String,
          expectedRevision: 1,
          refresh: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(delivery.unknown, true);
      final held = paidCanonicalJson(store.record!.attempt);
      delivery = CloudPaidDelivery(
        trust: trust,
        store: store,
        authority: authority,
        gateway: gateway,
      );
      expect(
        paidCanonicalJson((await delivery.inspect(scope)).pendingIntent),
        held,
      );
      final resumed = await delivery.resume(scope, isCurrent: () => true);
      expect(resumed?['issuance'], 'dart_refresh');
      expect(resumed?['revision'], 2);
      expect(
        await delivery.deliver(
          scope,
          issuance: 'dart_refresh',
          isCurrent: () => true,
        ),
        true,
      );
      final refreshed = await server.control('stats');
      expect(refreshed['issuances'], 2);
      expect(refreshed['providerCalls'], before['providerCalls']);
      // A new boot pauses additions until a new proof-bound signed online anchor.
      store.sample = CloudPaidClockSample(
        boot: '11234567-89ab-cdef-0123-456789abcdef',
        continuousMs: 5,
      );
      expect(await authority.allowsEmployeeAddition(1), false);
      expect(await authority.allowsEmployeeAddition(0), true);
      expect(await authority.allowsFullOffline(), isFalse);
      expect(
        await delivery.deliver(
          scope,
          issuance: 'dart_refresh',
          isCurrent: () => true,
        ),
        true,
      );
      expect(await authority.allowsEmployeeAddition(1), true);
      final foreign = CloudCommercialScope(
        actor: scope.actor,
        role: 'owner',
        organization: scope.organization,
        product: 'pos',
        instance: 'pos_paid_install',
        targetBinding: scope.targetBinding,
      );
      await expectLater(
        gateway.command(foreign, {
          'action': 'license.status',
          'device': store.key.device,
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      // A genuinely different physical client explicitly reopens the SAME
      // logical installation. No new binding, subscription or invoice is made.
      final replacementStore = _EphemeralDevice(),
          replacementAuthority = CloudPaidAuthority(
            trust: trust,
            store: replacementStore,
            product: 'restaurants',
          );
      addTearDown(replacementAuthority.close);
      final directory = await Directory.systemTemp.createTemp(
        'fictional-paid-management-pair-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final backend = CloudBackendTarget(
        project: target['project'] as String,
        database: target['database'] as String,
        namespace: target['namespace'] as String,
        publicOrigin: target['publicOrigin'] as String,
        accountsOrigin: target['accountsOrigin'] as String,
        accountsAudience: target['accountsAudience'] as String,
      );
      final access = CloudWorkspaceAccess(
        product: 'restaurants',
        profile: CloudNativeProfile.qualifiedRelease(
          target: backend,
          targetBinding: trust.targetBinding,
          qualificationSha256: 'b' * 64,
        ),
        broker: _AccountsBroker(tokens['owner'] as String),
        httpClient: bridge,
        pausePaidAuthority: replacementAuthority.pause,
        prepareIntent:
            (_) async =>
                throw StateError(
                  'replacement MUST NOT prepare a new logical installation',
                ),
        commercialIntents:
            (_) async => FileCloudCommercialIntentStore(
              File('${directory.path}/commercial.json'),
              targetBinding: trust.targetBinding,
            ),
        now: () => now,
      );
      addTearDown(access.dispose);
      expect(await access.connect(), true);
      await access.discover();
      expect(access.availability, 'indexed');
      final manager = CloudPaidManagement(
        targetBinding: trust.targetBinding,
        product: 'restaurants',
        access: access,
        gateway: gateway,
        store: replacementStore,
        journal:
            (s) async => FileCloudPaidManagementJournal(
              File('${directory.path}/management.json'),
              targetBinding: trust.targetBinding,
              actor: s.actor,
              product: 'restaurants',
            ),
      );
      final known = await manager.installations(
        scope.organization,
        isCurrent: () => true,
      );
      expect(
        known!.installations.map((r) => r.instance),
        contains(scope.instance),
      );
      expect(
        await manager.openExisting(
          scope.organization,
          scope.instance,
          acknowledged: true,
          isCurrent: () => true,
        ),
        true,
      );
      expect(access.plans, isNull);
      expect(access.commercial!.scope.instance, scope.instance);
      expect(
        replacementStore.record,
        isNull,
        reason: 'navigation does not implicitly create a device key',
      );
      final devices = await manager.devices(scope, isCurrent: () => true),
          lost = devices!.devices.single;
      expect(lost.device, store.key.device);
      expect((await manager.localDevice(scope)).device, isNull);
      await server.control('lose', {'action': 'license.revoke'});
      expect(
        await manager.revoke(
          scope,
          request: 'dart_lost_other',
          device: lost.device,
          expectedRevision: lost.deviceRevision,
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(
        (await manager.inspect(scope)).pendingIntent!['request'],
        'dart_lost_other',
      );
      final resolved = await manager.resolveSaved(
        scope,
        acknowledged: true,
        isCurrent: () => true,
      );
      expect(resolved!.status, CloudPaidResolutionStatus.committed);
      expect((await manager.inspect(scope)).pendingIntent, isNull);
      expect(
        (await manager.devices(scope, isCurrent: () => true))!.devices,
        isEmpty,
      );
      // Revoked devices may prove possession only to receive a signed newer denial.
      expect(
        (await delivery.status(scope, isCurrent: () => true))!.registration,
        CloudPaidDeviceRegistration.revoked,
      );
      expect(
        await delivery.deliver(
          scope,
          issuance: 'dart_refresh',
          isCurrent: () => true,
        ),
        true,
      );
      expect(await authority.allowsEmployeeAddition(1), false);
      expect(await authority.allowsEmployeeAddition(0), true);
      expect(await authority.allowsFullOffline(), isFalse);
      final replacement = CloudPaidDelivery(
        trust: trust,
        store: replacementStore,
        authority: replacementAuthority,
        gateway: gateway,
      );
      expect(
        await replacement.enroll(
          scope,
          request: 'dart_replacement_enroll',
          isCurrent: () => true,
        ),
        isNotNull,
      );
      final replaceEligibility = await replacement.eligibility(
        scope,
        order: ready['order'] as String,
        isCurrent: () => true,
      );
      expect(replaceEligibility!.decision, CloudPaidEligibilityDecision.issue);
      expect(replaceEligibility.revision, 0);
      expect(
        await replacement.issue(
          scope,
          request: 'dart_replacement_issue',
          order: ready['order'] as String,
          expectedRevision: 0,
          isCurrent: () => true,
        ),
        isNotNull,
      );
      expect(
        await replacement.deliver(
          scope,
          issuance: 'dart_replacement_issue',
          isCurrent: () => true,
        ),
        true,
      );
      expect(await replacementAuthority.allowsEmployeeAddition(2), true);
      expect(await replacementAuthority.allowsFullOffline(), fullOffline);
      final replaced = await server.control('stats');
      expect(replaced['providerCalls'], before['providerCalls']);
      expect(replaced['purchases'], 1);
      expect(replaced['purchaseHashes'], before['purchaseHashes']);
      // A later paid period is ISSUE at the retained head revision, not refresh.
      final renewal = await server.control('renew');
      now = DateTime.fromMillisecondsSinceEpoch(
        renewal['now'] as int,
        isUtc: true,
      );
      final renewalEligibility = await replacement.eligibility(
        scope,
        order: renewal['order'] as String,
        isCurrent: () => true,
      );
      expect(renewalEligibility!.decision, CloudPaidEligibilityDecision.issue);
      expect(renewalEligibility.revision, 1);
      expect(renewalEligibility.issuance, 'dart_replacement_issue');
      expect(
        await replacement.issue(
          scope,
          request: 'dart_renewal_issue',
          order: renewal['order'] as String,
          expectedRevision: 1,
          isCurrent: () => true,
        ),
        isNotNull,
      );
      expect(
        await replacement.deliver(
          scope,
          issuance: 'dart_renewal_issue',
          isCurrent: () => true,
        ),
        true,
      );
      expect(await replacementAuthority.allowsEmployeeAddition(2), true);
      expect(await replacementAuthority.allowsFullOffline(), fullOffline);
      await server.control('revokeAccount');
      expect(await delivery.status(scope, isCurrent: () => true), isNull);
      final after = await server.control('stats');
      expect(after['issuances'], 4);
      expect(after['purchases'], 2);
      expect(
        (after['purchaseHashes'] as Map)[ready['order']],
        (before['purchaseHashes'] as Map)[ready['order']],
      );
      expect(
        after['providerCalls'],
        greaterThan(before['providerCalls'] as int),
      );
      final verified = await server.close();
      expect(verified['sourceDigest'], ready['sourceDigest']);
      expect(verified['sourceCommit'], ready['sourceCommit']);
      debugPrint(
        'PAID_V3_MANAGEMENT_PAIRING product=restaurants Cloud=${ready['sourceCommit']} digest=${ready['sourceDigest']} clean=${ready['sourceWorktreeClean']} SDK13.10.0 local8799 ephemeralP256_only fullOffline=$fullOffline',
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip:
        configured
            ? false
            : 'Requires explicit CAVE_CLOUD_SOURCE, SDK13.10.0 and local8799; no live fallback',
  );
}
