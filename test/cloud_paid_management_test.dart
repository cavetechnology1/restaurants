import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_models.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management_journal.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management_models.dart';
import 'package:cave_restaurants/core/services/cloud_workspace_access.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

class _Broker implements CloudAccountsBroker {
  _Broker(this.target, this.product);
  final CloudBackendTarget target;
  final String product;
  @override
  Future<CloudAccountsGrant> connect() async => CloudAccountsGrant(
    token: 'fictional_grant',
    issuer: target.accountsOrigin,
    audience: target.publicOrigin,
    clientId: 'cave-$product-native',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
  @override
  Future<void> revoke(CloudAccountsGrant grant) async {}
}

class _NoCustody extends PaidFixtureStore {
  @override
  Future<CloudPaidDeviceRecord?> read(CloudPaidScope scope) async {
    calls++;
    throw UnsupportedError('lost key has no local custody');
  }
}

class _Server implements CloudPaidDirectoryGateway {
  _Server(this.target, this.product);
  final String target, product;
  @override
  String? sessionGeneration = 'current';
  final calls = <Map<String, Object?>>[],
      receipts = <String, Map<String, Object?>>{};
  bool loseReply = false, reject = false;
  int revokes = 0;
  final device = paidEncode(List.filled(32, 4));
  @override
  Future<Map<String, Object?>> directoryCommand(
    String product,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent() || product != this.product) throw StateError('stale');
    calls.add({...command});
    return {
      'schema': 1,
      'targetBinding': target,
      'availability': 'indexed',
      'coverage': 'known_registered_installations_only',
      'organization': 'org',
      'product': product,
      'installations': [
        {
          'instance': 'existing',
          'state': 'bound',
          'revision': 1,
          'createdAt': 10000,
          'activeDeviceCount': 1,
        },
      ],
      'revision': 1,
      'next': null,
    };
  }

  @override
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    validatePaidCommand(command);
    if (!isCurrent()) throw StateError('stale');
    calls.add({...command});
    if (command['action'] == 'license.devices') {
      return {
        'schema': 1,
        'targetBinding': target,
        ...scope.toQuery(),
        'revision': 1,
        'coverage': 'active_registered_devices_only',
        'devices': [
          {
            'device': device,
            'deviceRevision': 1,
            'createdAt': 10000,
            'createdBy': scope.actor,
            'revision': 1,
            'issuance': 'oldLease',
            'expiresAt': 20000,
            'offlineUntil': 30000,
          },
        ],
      };
    }
    if (command['action'] == 'license.resolve') {
      final intent = Map<String, Object?>.from(command['intent'] as Map),
          response = receipts[intent['request']];
      return {
        'schema': 1,
        'targetBinding': target,
        'request': intent['request'],
        'device': device,
        'intentDigest': paidHash(
          paidCanonicalJson({
            'actor': scope.actor,
            'targetBinding': target,
            ...scope.toQuery(),
            'intent': intent,
          }),
        ),
        'status': response == null ? 'closed_without_commit' : 'committed',
        'response': response,
        'closedAt': response == null ? 10000 : null,
      };
    }
    if (command['action'] == 'license.revoke') {
      if (reject) throw StateError('known uncommitted rejection');
      final request = command['request'] as String;
      final response = receipts.putIfAbsent(request, () {
        revokes++;
        return {
          'schema': 1,
          'targetBinding': target,
          'device': device,
          'deviceRevision': 2,
          'registration': 'revoked',
          'revision': 2,
          'replayed': false,
        };
      });
      if (loseReply) {
        loseReply = false;
        throw StateError('lost committed response');
      }
      return response;
    }
    throw StateError('unexpected command');
  }
}

void main() {
  const product = 'restaurants';
  final target = CloudBackendTarget(
    project: 'fictional-cloud',
    database: '(default)',
    namespace: 'cloud_tenant_sets/management_fixture',
    publicOrigin: 'https://cloud.example.test',
    accountsOrigin: 'https://accounts.example.test',
    accountsAudience: 'https://receiver.example.test',
  );
  late Directory directory;
  late CloudWorkspaceAccess access;
  late CloudPaidManagement manager;
  late _Server server;
  late _NoCustody custody;
  late FileCloudPaidManagementJournal journal;
  late String state, role;
  late List<String> actions;
  var failPause = false;
  CloudCommercialScope scope({
    String actor = 'accounts:owner',
    String instance = 'existing',
  }) => CloudCommercialScope(
    actor: actor,
    role: role,
    organization: 'org',
    product: product,
    instance: instance,
    targetBinding: target.binding,
  );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'fictional-paid-management-',
    );
    role = 'owner';
    state = 'bound';
    actions = [];
    failPause = false;
    server = _Server(target.binding, product);
    custody = _NoCustody();
    journal = FileCloudPaidManagementJournal(
      File('${directory.path}/management.json'),
      targetBinding: target.binding,
      actor: 'accounts:owner',
      product: product,
    );
    access = CloudWorkspaceAccess(
      product: product,
      profile: CloudNativeProfile.qualifiedRelease(
        target: target,
        targetBinding: target.binding,
        qualificationSha256: 'b' * 64,
      ),
      broker: _Broker(target, product),
      prepareIntent:
          (_) async => throw StateError('MUST preserve original bind intent'),
      pausePaidAuthority: () async {
        if (failPause) throw StateError('native pause unavailable');
      },
      commercialIntents:
          (_) async => FileCloudCommercialIntentStore(
            File('${directory.path}/original-commercial.json'),
            targetBinding: target.binding,
          ),
      httpClient: MockClient((request) async {
        final c = jsonDecode(request.body) as Map;
        actions.add(c['action'] as String);
        final body =
            c['action'] == 'workspace.organizations'
                ? {
                  'availability': 'indexed',
                  'coverage': 'known_memberships_only',
                  'organizations': [
                    {
                      'organization': 'org',
                      'name': 'Fictional organization',
                      'role': role,
                    },
                  ],
                  'revision': 1,
                  'next': null,
                }
                : {
                  'actor': 'accounts:owner',
                  'organization': 'org',
                  'product': product,
                  'instance': c['instance'],
                  'role': role,
                  'state': state,
                  'revision': state == 'unbound' ? null : 1,
                };
        return http.Response(
          jsonEncode(body),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
            'x-cave-cloud-target': target.binding,
          },
        );
      }),
    );
    manager = CloudPaidManagement(
      targetBinding: target.binding,
      product: product,
      access: access,
      gateway: server,
      store: custody,
      journal: (_) async => journal,
    );
    expect(await access.connect(), isTrue);
    await access.discover();
  });
  tearDown(() async {
    access.dispose();
    await directory.delete(recursive: true);
  });
  test(
    'directory before selection is read-only, scoped and never creates local device custody',
    () async {
      final page = await manager.installations('org', isCurrent: () => true);
      expect(page!.installations.single.instance, 'existing');
      expect(access.commercial, isNull);
      expect(server.calls.single, {
        'action': 'workspace.installations',
        'organization': 'org',
        'revision': null,
        'offset': 0,
      });
      expect(custody.calls, 0);
      expect(await journal.file.exists(), isFalse);
      role = 'viewer';
      await access.discover();
      expect(await manager.installations('org', isCurrent: () => true), isNull);
      expect(server.calls.length, 1);
    },
  );
  test(
    'explicit reopening preserves bind/enrollment intent and installs only a fresh canonical commercial scope',
    () async {
      expect(
        await manager.openExisting(
          'org',
          'existing',
          acknowledged: false,
          isCurrent: () => true,
        ),
        isFalse,
      );
      expect(
        await manager.openExisting(
          'org',
          'existing',
          acknowledged: true,
          isCurrent: () => true,
        ),
        isTrue,
      );
      expect(actions, [
        'workspace.organizations',
        'installation.context',
        'installation.context',
      ]);
      expect(access.plans, isNull);
      expect(access.boundInstance, 'existing');
      expect(access.boundActor, 'accounts:owner');
      expect(access.commercial!.scope.instance, 'existing');
      expect(custody.calls, 0);
      expect((await journal.read(scope())).selection, {
        'organization': 'org',
        'instance': 'existing',
      });
      expect(
        await File('${directory.path}/original-commercial.json').exists(),
        isFalse,
      );
    },
  );
  test(
    'revoked/unbound context and native pause failure cannot change selected scope',
    () async {
      for (final value in ['unbound', 'revoked']) {
        state = value;
        expect(
          await manager.openExisting(
            'org',
            'existing',
            acknowledged: true,
            isCurrent: () => true,
          ),
          isFalse,
        );
      }
      state = 'bound';
      failPause = true;
      expect(
        await manager.openExisting(
          'org',
          'existing',
          acknowledged: true,
          isCurrent: () => true,
        ),
        isFalse,
      );
      expect(access.commercial, isNull);
      expect((await journal.read(scope())).selection, isNull);
      expect(access.paidPausePersistenceFailed, isTrue);
    },
  );
  test('navigation CAS cannot overwrite another current selection', () async {
    final old = await journal.read(scope());
    expect(
      await journal.select(scope(instance: 'other'), old.revision),
      isTrue,
    );
    expect(await journal.select(scope(), old.revision), isFalse);
    expect((await journal.read(scope())).selection!['instance'], 'other');
  });
  test(
    'lost other device listing and exact revoke do not require or create a local key',
    () async {
      final devices = await manager.devices(scope(), isCurrent: () => true);
      expect(devices!.devices.single.device, server.device);
      expect((await manager.localDevice(scope())).unavailable, isTrue);
      final before = custody.calls;
      expect(
        await manager.revoke(
          scope(),
          request: 'revoke1',
          device: server.device,
          expectedRevision: 1,
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNotNull,
      );
      expect(server.revokes, 1);
      expect(custody.calls, before);
      final stored = await journal.file.readAsString();
      expect(stored, contains('revoke1'));
      expect(stored, isNot(contains('fictional_grant')));
      expect((await manager.inspect(scope())).pendingIntent, isNull);
    },
  );
  test(
    'lost revoke reply survives journal restart and resolves exact committed response once',
    () async {
      server.loseReply = true;
      expect(
        await manager.revoke(
          scope(),
          request: 'revoke1',
          device: server.device,
          expectedRevision: 1,
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      journal = FileCloudPaidManagementJournal(
        journal.file,
        targetBinding: target.binding,
        actor: 'accounts:owner',
        product: product,
      );
      expect(
        (await manager.inspect(scope())).pendingIntent!['request'],
        'revoke1',
      );
      final resolution = await manager.resolveSaved(
        scope(),
        acknowledged: true,
        isCurrent: () => true,
      );
      expect(resolution!.status, CloudPaidResolutionStatus.committed);
      expect(server.revokes, 1);
      expect((await manager.inspect(scope())).pendingIntent, isNull);
      expect(
        (await manager.inspect(scope())).receipt!['resolution'],
        resolution.toJson(),
      );
    },
  );
  test(
    'canonical closed revoke receipt is durable, foreign-scope resolve cannot clear saved operation',
    () async {
      server.reject = true;
      await manager.revoke(
        scope(),
        request: 'closed1',
        device: server.device,
        expectedRevision: 1,
        acknowledged: true,
        isCurrent: () => true,
      );
      final calls = server.calls.length;
      expect(
        (await manager.inspect(scope(instance: 'other'))).heldForAnotherScope,
        isTrue,
      );
      expect(
        await manager.resolveSaved(
          scope(instance: 'other'),
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(server.calls.length, calls);
      final resolved = await manager.resolveSaved(
        scope(),
        acknowledged: true,
        isCurrent: () => true,
      );
      expect(resolved!.status, CloudPaidResolutionStatus.closedWithoutCommit);
      expect((await manager.inspect(scope())).pendingIntent, isNull);
      expect(
        await manager.revoke(
          scope(),
          request: 'closed1',
          device: server.device,
          expectedRevision: 1,
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(server.revokes, 0);
    },
  );
  test(
    'surviving partial journal or mismatched target fails closed without replacement',
    () async {
      await File(
        '${journal.file.path}.pending',
      ).writeAsString('retained-uncertain');
      expect((await manager.inspect(scope())).unavailable, isTrue);
      final before = server.calls.length;
      expect(
        await manager.revoke(
          scope(),
          request: 'new1',
          device: server.device,
          expectedRevision: 1,
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(server.calls.length, before);
      expect(
        await File('${journal.file.path}.pending').readAsString(),
        'retained-uncertain',
      );
      final wrong = FileCloudPaidManagementJournal(
        journal.file,
        targetBinding: 'f' * 64,
        actor: 'accounts:owner',
        product: product,
      );
      await expectLater(wrong.read(scope()), throwsFormatException);
    },
  );
  test(
    'malformed saved receipt and incoherent closure hold without rewriting retained file',
    () async {
      await manager.revoke(
        scope(),
        request: 'revoke1',
        device: server.device,
        expectedRevision: 1,
        acknowledged: true,
        isCurrent: () => true,
      );
      final original = await journal.file.readAsString();
      for (final corrupt in [
        'wrong_device',
        'missing_result',
        'closure_mismatch',
      ]) {
        final p = jsonDecode(original) as Map<String, dynamic>,
            receipt = p['receipt'] as Map<String, dynamic>;
        if (corrupt == 'wrong_device') {
          (receipt['response'] as Map)['device'] = paidEncode(
            List.filled(32, 9),
          );
        }
        if (corrupt == 'missing_result') receipt['response'] = null;
        if (corrupt == 'closure_mismatch') {
          final intent = receipt['intent'];
          receipt['resolution'] = {
            'schema': 1,
            'targetBinding': target.binding,
            'request': 'revoke1',
            'device': server.device,
            'intentDigest': paidHash(
              paidCanonicalJson({
                'actor': scope().actor,
                'targetBinding': target.binding,
                ...scope().toQuery(),
                'intent': intent,
              }),
            ),
            'status': 'closed_without_commit',
            'response': null,
            'closedAt': 10000,
          };
        }
        final damaged = jsonEncode(p);
        await journal.file.writeAsString(damaged, flush: true);
        expect((await manager.inspect(scope())).unavailable, isTrue);
        expect(await journal.file.readAsString(), damaged);
      }
      await journal.file.writeAsString(original, flush: true);
      final replay = jsonDecode(original) as Map<String, dynamic>;
      ((replay['receipt'] as Map)['response'] as Map)['replayed'] = true;
      await journal.file.writeAsString(jsonEncode(replay), flush: true);
      expect(
        (await manager.inspect(scope())).unavailable,
        isFalse,
        reason: 'a valid exact direct replay response is retained unchanged',
      );
      expect(
        ((await manager.inspect(scope())).receipt!['response']
            as Map)['replayed'],
        isTrue,
      );
      expect((await manager.inspect(scope(instance: 'other'))).receipt, isNull);
    },
  );
}
