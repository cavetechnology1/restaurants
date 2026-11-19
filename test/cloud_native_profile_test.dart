import 'package:cave_restaurants/core/services/cloud_workspace_access.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cave_restaurants/core/services/cloud_commercial_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_models.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_enrollment_attempt_store.dart';
import 'package:cave_restaurants/core/services/cloud_installation_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_native_accounts_broker.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_native_runtime.dart';
import 'package:cave_restaurants/core/services/cloud_plan_http_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_plan_journey.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

CloudBackendTarget target([String namespace = 'qualification']) =>
    CloudBackendTarget(
      project: 'demo-cave-cloud',
      database: '(default)',
      namespace: 'cloud_tenant_sets/$namespace',
      publicOrigin: 'https://cloud.fixture.test',
      accountsOrigin: 'https://accounts.fixture.test',
      accountsAudience: 'https://cloud.audience.test',
    );
CloudNativeProfile profile(CloudBackendTarget value, [String evidence = 'a']) =>
    CloudNativeProfile.qualifiedRelease(
      target: value,
      targetBinding: value.binding,
      qualificationSha256: evidence * 64,
    );
CloudCommercialScope scope(String? binding) => CloudCommercialScope(
  actor: 'fixture-actor',
  role: 'owner',
  organization: 'org',
  product: 'restaurants',
  instance: 'instance',
  targetBinding: binding,
);
CloudProductBinding binding(String? targetBinding) => CloudProductBinding(
  organization: 'org',
  product: 'restaurants',
  instance: 'instance',
  subscription: 'sub',
  targetBinding: targetBinding,
);
Map<String, Object?> profileJson(CloudBackendTarget value) => {
  'schema': 1,
  'mode': 'qualified-release',
  'target': value.toJson(),
  'targetBinding': value.binding,
  'qualificationSha256': 'a' * 64,
};

class Sessions implements CloudSessionProvider {
  @override
  String? get currentSessionKey => 'fixture-generation';
  @override
  Future<CloudSessionLease> lease() async => CloudSessionLease(
    token: 'fictional-bearer-never-persist',
    issuer: target().accountsOrigin,
    audience: target().accountsAudience,
    clientId: 'cave-restaurants-native',
    sessionKey: currentSessionKey!,
    expiresAt: DateTime.utc(2030),
  );
}

class GrantBroker implements CloudAccountsBroker {
  GrantBroker(this.grant);
  final CloudAccountsGrant grant;
  int revoked = 0;
  @override
  Future<CloudAccountsGrant> connect() async => grant;
  @override
  Future<void> revoke(CloudAccountsGrant grant) async {
    revoked++;
  }
}

class Client extends http.BaseClient {
  Client(this.body, this.header);
  final Object body;
  final String? header;
  int sends = 0, bodyReads = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends++;
    expect(request.url.origin, target().publicOrigin);
    expect(request.followRedirects, false);
    expect(request.headers['x-cave-cloud-target'], target().binding);
    final encoded = utf8.encode(jsonEncode(body));
    late StreamController<List<int>> stream;
    stream = StreamController<List<int>>(
      onListen: () {
        bodyReads++;
        stream.add(encoded);
        unawaited(stream.close());
      },
    );
    return http.StreamedResponse(
      stream.stream,
      200,
      headers: {
        'content-type': 'application/json',
        'cache-control': 'no-store',
        if (header != null) 'x-cave-cloud-target': header!,
      },
    );
  }
}

void main() {
  final now = DateTime.utc(2026, 11, 19);
  test(
    'Cloud helper golden target uses the exact same canonical bytes and digest',
    () {
      final value = CloudBackendTarget(
        project: 'cave-cloud-34d0f',
        database: '(default)',
        namespace:
            'cloud_tenant_sets/commercial_qualification_20261119_0123456789abcdef',
        publicOrigin: 'https://cloud.cave.technology',
        accountsOrigin: 'https://accounts.cave.technology',
        accountsAudience: 'https://api-lxyx45ck5a-uc.a.run.app',
      );
      expect(
        value.binding,
        '13db106e627281a573b0eeecd145dc113e0ee69ea91a6072d58b1033830954e7',
      );
      expect(
        jsonEncode(value.toJson()),
        '{"accountsAudience":"https://api-lxyx45ck5a-uc.a.run.app","accountsOrigin":"https://accounts.cave.technology","database":"(default)","namespace":"cloud_tenant_sets/commercial_qualification_20261119_0123456789abcdef","project":"cave-cloud-34d0f","protocol":"cave-cloud-commercial-v1","publicOrigin":"https://cloud.cave.technology","schema":1}',
      );
    },
  );
  test(
    'closed modes default inert; qualified release never enables beta/offline/web/mobile',
    () {
      expect(CloudNativeProfile.compiled.mode, CloudNativeMode.disabled);
      expect(CloudNativeSetupPolicy.enabled, false);
      bool allowed({
        CloudNativeProfile? config,
        bool release = true,
        String purpose = 'cloud-customer',
        bool beta = false,
        bool web = false,
        bool desktop = true,
        String digest = '',
      }) => CloudNativeSetupPolicy.allowed(
        requested: true,
        release: release,
        web: web,
        desktop: desktop,
        profile: config ?? profile(target()),
        purpose: purpose,
        isolatedBeta: beta,
        cloudAcceptanceDigest: digest,
      );
      expect(allowed(digest: 'b' * 64), true);
      expect(allowed(), false);
      expect(
        allowed(config: const CloudNativeProfile.disabled(), digest: 'b' * 64),
        false,
      );
      expect(
        allowed(
          config: const CloudNativeProfile.development(),
          digest: 'b' * 64,
        ),
        false,
      );
      expect(
        allowed(config: const CloudNativeProfile.development(), release: false),
        true,
      );
      for (final purpose in [
        'isolated-beta',
        'offline-customer',
        'customer',
        'validation',
      ]) {
        expect(allowed(purpose: purpose, digest: 'b' * 64), false);
      }
      expect(allowed(beta: true, digest: 'b' * 64), false);
      expect(allowed(web: true, digest: 'b' * 64), false);
      expect(allowed(desktop: false, digest: 'b' * 64), false);
      final client = Client({}, null);
      var directories = 0;
      expect(
        () => CloudNativeRuntime(
          product: 'restaurants',
          profile: const CloudNativeProfile.disabled(),
          httpClient: client,
          supportDirectory: () async {
            directories++;
            throw StateError('No IO');
          },
        ),
        throwsStateError,
      );
      expect(client.sends, 0);
      expect(directories, 0);
    },
  );
  test(
    'qualified composition accepts native public-origin audience and rejects the managed Accounts receiver audience',
    () async {
      final value = CloudBackendTarget(
        project: 'cave-cloud-34d0f',
        database: '(default)',
        namespace:
            'cloud_tenant_sets/commercial_qualification_20261119_0123456789abcdef',
        publicOrigin: 'https://cloud.cave.technology',
        accountsOrigin: 'https://accounts.cave.technology',
        accountsAudience: 'https://api-lxyx45ck5a-uc.a.run.app',
      );
      final config = profile(value);
      for (final audience in [value.publicOrigin, value.accountsAudience]) {
        final broker = GrantBroker(
          CloudAccountsGrant(
            token: 'fixture-grant',
            issuer: value.accountsOrigin,
            audience: audience,
            clientId: 'cave-restaurants-native',
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
          ),
        );
        final access = CloudWorkspaceAccess(
          product: 'restaurants',
          profile: config,
          broker: broker,
          httpClient: Client({}, null),
          prepareIntent: (_) async => throw StateError('No installation IO'),
        );
        expect(access.sessions.audience, value.publicOrigin);
        expect(access.gateway.accountsAudience, value.publicOrigin);
        expect(access.gateway.origin.toString(), value.publicOrigin);
        expect(await access.connect(), audience == value.publicOrigin);
        expect(broker.revoked, audience == value.publicOrigin ? 0 : 1);
        access.dispose();
      }
      final runtime = CloudNativeRuntime(
        product: 'restaurants',
        profile: config,
        httpClient: Client({}, null),
      );
      expect(
        (runtime.access.sessions.broker as NativeCloudAccountsBroker)
            .cloudAudience,
        value.publicOrigin,
      );
      expect(
        (runtime.access.sessions.broker as NativeCloudAccountsBroker)
            .issuerOrigin
            .toString(),
        value.accountsOrigin,
      );
      runtime.dispose();
    },
  );
  test(
    'exact profile refuses unknown modes/fields, wrong target digest and noncanonical origins',
    () {
      final original = profileJson(target());
      final parsed = CloudNativeProfile.configuration(
        'qualified-release',
        jsonEncode(original),
      );
      expect(parsed.targetBinding, target().binding);
      for (final mode in [
        '',
        'production',
        'Qualified-release',
        'disabled',
        'development',
      ]) {
        expect(
          () => CloudNativeProfile.configuration(mode, jsonEncode(original)),
          throwsFormatException,
        );
      }
      for (final key in original.keys) {
        expect(
          () => CloudNativeProfile.configuration(
            'qualified-release',
            jsonEncode({...original}..remove(key)),
          ),
          throwsFormatException,
        );
      }
      for (final value in [
        {...original, 'unexpected': true},
        {...original, 'schema': 1.0},
        {...original, 'targetBinding': '0' * 64},
        {...original, 'qualificationSha256': 'not-evidence'},
        {
          ...original,
          'target': {...target().toJson(), 'namespace': 'qualification'},
        },
        {
          ...original,
          'target': {
            ...target().toJson(),
            'accountsOrigin': 'https://accounts.fixture.test/',
          },
        },
        {
          ...original,
          'target': {
            ...target().toJson(),
            'publicOrigin': 'http://cloud.fixture.test',
          },
        },
        {
          ...original,
          'target': {...target().toJson(), 'protocol': 'unknown'},
        },
      ]) {
        expect(
          () => CloudNativeProfile.configuration(
            'qualified-release',
            jsonEncode(value),
          ),
          throwsFormatException,
        );
      }
    },
  );
  for (final channel in ['catalog', 'context', 'commercial', 'status']) {
    for (final header in [null, '0' * 64, target().binding]) {
      test(
        '$channel requires exact target before any response body use: ${header == target().binding
            ? 'match'
            : header == null
            ? 'missing'
            : 'foreign'}',
        () async {
          final body = switch (channel) {
            'catalog' => <String, Object?>{
              'availability': 'not_published',
              'product': 'restaurants',
              'revision': null,
              'plans': [],
            },
            'context' => <String, Object?>{
              'actor': 'fixture-actor',
              'instance': 'instance',
              'organization': 'org',
              'product': 'restaurants',
              'revision': 1,
              'role': 'owner',
              'state': 'bound',
            },
            'commercial' => <String, Object?>{
              'availability': 'not_indexed',
              'coverage': 'known_orders_only',
              'orders': [],
              'revision': null,
              'next': null,
            },
            _ => <String, Object?>{
              'schemaVersion': 1,
              'product': 'restaurants',
              'organization': 'org',
              'instance': 'instance',
              'revision': 0,
              'offlineCore': true,
              'features': [],
              'reason': 'pending',
              'evaluatedAt': now.millisecondsSinceEpoch,
              'paidUntil': null,
              'proof': 'unsigned-online-snapshot',
            },
          };
          final client = Client(body, header), sessions = Sessions();
          final gateway = HttpCloudPlanGateway(
            origin: Uri.parse(target().publicOrigin),
            accountsAudience: target().accountsAudience,
            trustedAccountsIssuer: target().accountsOrigin,
            expectedTargetBinding: target().binding,
            accountsClientId: 'cave-restaurants-native',
            sessions: sessions,
            httpClient: client,
            now: () => now,
          );
          Future<Object?> run() async {
            if (channel == 'catalog') {
              final journey = CloudPlanJourney(
                binding: binding(target().binding),
                gateway: gateway,
              );
              await journey.load();
              if (journey.failed) throw const CloudStatusUnavailable();
              return journey.catalog;
            }
            return switch (channel) {
              'context' => gateway.installationContext(
                product: 'restaurants',
                organization: 'org',
                instance: 'instance',
                isCurrent: () => true,
              ),
              'commercial' => HttpCloudCommercialGateway(
                origin: Uri.parse(target().publicOrigin),
                accountsAudience: target().accountsAudience,
                trustedAccountsIssuer: target().accountsOrigin,
                expectedTargetBinding: target().binding,
                accountsClientId: 'cave-restaurants-native',
                sessions: sessions,
                httpClient: client,
                now: () => now,
              ).command(scope(target().binding), {
                'action': 'payment.list',
                'offset': 0,
                'revision': null,
              }, isCurrent: () => true),
              _ => HttpCloudStatusTransport(
                origin: Uri.parse(target().publicOrigin),
                accountsAudience: target().accountsAudience,
                trustedAccountsIssuer: target().accountsOrigin,
                expectedTargetBinding: target().binding,
                accountsClientId: 'cave-restaurants-native',
                sessions: sessions,
                httpClient: client,
                now: () => now,
              ).read(binding(target().binding)),
            };
          }

          if (header == target().binding) {
            await run();
            expect(client.bodyReads, 1);
          } else {
            await expectLater(run(), throwsA(isA<CloudStatusUnavailable>()));
            expect(client.bodyReads, 0);
          }
          expect(client.sends, 1);
        },
      );
    }
  }
  test('development transport keeps target headers optional', () async {
    var sends = 0;
    final client = MockClient((request) async {
      sends++;
      expect(request.headers.containsKey('x-cave-cloud-target'), false);
      return http.Response(
        jsonEncode({
          'availability': 'not_indexed',
          'coverage': 'known_orders_only',
          'orders': [],
          'revision': null,
          'next': null,
        }),
        200,
        headers: {
          'content-type': 'application/json',
          'cache-control': 'no-store',
        },
      );
    });
    await HttpCloudCommercialGateway(
      origin: Uri.parse(target().publicOrigin),
      accountsAudience: target().accountsAudience,
      trustedAccountsIssuer: target().accountsOrigin,
      accountsClientId: 'cave-restaurants-native',
      sessions: Sessions(),
      httpClient: client,
      now: () => now,
    ).command(scope(null), {
      'action': 'payment.list',
      'offset': 0,
      'revision': null,
    }, isCurrent: () => true);
    expect(sends, 1);
  });
  test(
    'configured Accounts revocation uses its separate trusted origin and audience without Cloud target headers',
    () async {
      var sends = 0;
      final client = MockClient((request) async {
        sends++;
        expect(
          request.url.toString(),
          '${target().accountsOrigin}/api/native/cloud/session-revoke-v1',
        );
        expect(request.headers.containsKey('x-cave-cloud-target'), false);
        expect(jsonDecode(request.body), {
          'clientId': 'cave-restaurants-native',
          'token': 'x' * 43,
        });
        return http.Response(
          '{"revoked":true}',
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        );
      });
      final broker = NativeCloudAccountsBroker(
        product: 'restaurants',
        httpClient: client,
        trustedAccountsOrigin: Uri.parse(target().accountsOrigin),
        trustedAudience: target().accountsAudience,
        openSystemBrowser: (_) async => throw StateError('No browser expected'),
      );
      await broker.revoke(
        CloudAccountsGrant(
          token: 'x' * 43,
          issuer: target().accountsOrigin,
          audience: target().accountsAudience,
          clientId: 'cave-restaurants-native',
          expiresAt: now.add(const Duration(hours: 1)),
        ),
      );
      expect(sends, 1);
      await expectLater(
        broker.revoke(
          CloudAccountsGrant(
            token: 'x' * 43,
            issuer: target().publicOrigin,
            audience: target().accountsAudience,
            clientId: 'cave-restaurants-native',
            expiresAt: now.add(const Duration(hours: 1)),
          ),
        ),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(sends, 1);
    },
  );
  test(
    'foreign local binding is rejected before credentials/HTTP; target participates in recovery identity',
    () async {
      final client = Client({}, target().binding);
      final gateway = HttpCloudCommercialGateway(
        origin: Uri.parse(target().publicOrigin),
        accountsAudience: target().accountsAudience,
        trustedAccountsIssuer: target().accountsOrigin,
        expectedTargetBinding: target().binding,
        accountsClientId: 'cave-restaurants-native',
        sessions: Sessions(),
        httpClient: client,
        now: () => now,
      );
      await expectLater(
        gateway.command(scope(target('production').binding), {
          'action': 'payment.list',
          'offset': 0,
          'revision': null,
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(client.sends, 0);
      expect(
        scope(target().binding).matches(scope(target('production').binding)),
        false,
      );
    },
  );
  test(
    'all qualified runtime private intents survive source/evidence upgrades and remain isolated from development and another target',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'fictional-qualified-cloud-',
      );
      CloudNativeRuntime runtime(CloudNativeProfile config) =>
          CloudNativeRuntime(
            product: 'restaurants',
            profile: config,
            httpClient: Client({}, null),
            supportDirectory: () async => directory,
          );
      final a = target(), b = target('production');
      final command = <String, Object?>{
        'action': 'payment.prepare',
        'order': 'order',
        'subscription': 'sub',
        'acknowledged': true,
      };
      final address = <String, String>{
        ...scope(a.binding).toQuery(),
        'order': 'order',
        'subscription': 'sub',
      };
      try {
        final first = runtime(profile(a));
        final installation = await first.access.prepareIntent('org');
        final organization = await first.access.prepareOrganizationIntent!(
          'Fictional company',
        );
        var loads = 0;
        expect(
          await first.access.gateway.prepareEnrollmentAttempt!(
            installation.binding,
            'paid',
            1,
            () async {
              loads++;
              return 3;
            },
          ),
          3,
        );
        final store = await first.access.commercialIntents!(scope(a.binding));
        final retained = await store.prepare(
          scope(a.binding),
          command,
          address,
        );
        first.dispose();
        final upgraded = runtime(profile(a, 'b'));
        expect(
          (await upgraded.access.prepareIntent('org')).key,
          installation.key,
        );
        expect(
          (await upgraded.access.prepareOrganizationIntent!(
            'Fictional company',
          )).organization,
          organization.organization,
        );
        expect(
          await upgraded.access.gateway.prepareEnrollmentAttempt!(
            installation.binding,
            'paid',
            1,
            () async {
              loads++;
              return 99;
            },
          ),
          3,
        );
        expect(loads, 1);
        final reopened = await upgraded.access.commercialIntents!(
          scope(a.binding),
        );
        expect((await reopened.list(scope(a.binding))).single.id, retained.id);
        upgraded.dispose();
        for (final other in [
          runtime(profile(b)),
          runtime(const CloudNativeProfile.development()),
        ]) {
          final separate = await other.access.prepareIntent('org');
          expect(separate.key, isNot(installation.key));
          expect(
            (await other.access.prepareOrganizationIntent!(
              'Fictional company',
            )).organization,
            isNot(organization.organization),
          );
          expect(
            await other.access.gateway.prepareEnrollmentAttempt!(
              separate.binding,
              'paid',
              1,
              () async => 9,
            ),
            9,
          );
          final otherScope = scope(other.access.profile.targetBinding);
          expect(
            await (await other.access.commercialIntents!(
              otherScope,
            )).list(otherScope),
            isEmpty,
          );
          other.dispose();
        }
        final files =
            directory
                .listSync(recursive: true)
                .whereType<File>()
                .where((file) => file.path.endsWith('.json'))
                .toList();
        expect(
          files.where((file) => file.path.contains('/${a.binding}/')).length,
          4,
        );
        expect(
          files.where((file) => file.path.contains('/${b.binding}/')).length,
          3,
        );
        for (final file in files) {
          expect(
            await file.readAsString(),
            isNot(contains('fictional-bearer')),
          );
        }
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'copying foreign or legacy intent bytes into a qualified path cannot replay installation, organization, enrollment or commercial writes',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'fictional-target-copy-',
      );
      final a = target().binding, b = target('production').binding;
      final file = File('${directory.path}/intent.json');
      try {
        for (final oldTarget in [null, a]) {
          if (await file.exists()) await file.delete();
          final original = FileCloudInstallationIntentStore(
            file,
            product: 'restaurants',
            targetBinding: oldTarget,
          );
          await original.prepare('org');
          await expectLater(
            FileCloudInstallationIntentStore(
              file,
              product: 'restaurants',
              targetBinding: b,
            ).prepare('org'),
            throwsStateError,
          );
          await expectLater(
            FileCloudOrganizationIntentStore(
              file,
              product: 'restaurants',
              targetBinding: b,
            ).prepare('Fictional'),
            throwsStateError,
          );
          await file.delete();
          await FileCloudEnrollmentAttemptStore(
            file,
            targetBinding: oldTarget,
          ).prepare(binding(oldTarget), 'paid', 1, () async => 2);
          var loads = 0;
          await expectLater(
            FileCloudEnrollmentAttemptStore(file, targetBinding: b).prepare(
              binding(b),
              'paid',
              1,
              () async {
                loads++;
                return 99;
              },
            ),
            throwsStateError,
          );
          expect(loads, 0);
          await file.delete();
          final oldScope = scope(oldTarget);
          await FileCloudCommercialIntentStore(
            file,
            targetBinding: oldTarget,
          ).prepare(
            oldScope,
            {
              'action': 'payment.prepare',
              'order': 'order',
              'subscription': 'sub',
              'acknowledged': true,
            },
            {...oldScope.toQuery(), 'order': 'order', 'subscription': 'sub'},
          );
          await expectLater(
            FileCloudCommercialIntentStore(
              file,
              targetBinding: b,
            ).list(scope(b)),
            throwsFormatException,
          );
        }
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
}
