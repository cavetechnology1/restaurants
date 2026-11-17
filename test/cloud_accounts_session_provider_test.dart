import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_plan_journey.dart';
import 'package:cave_restaurants/core/services/cloud_plan_http_gateway.dart';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';

class Broker implements CloudAccountsBroker {
  int connects = 0, revokes = 0;
  Completer<CloudAccountsGrant>? pending;
  bool failRevoke = false, failConnect = false;
  Completer<void>? delayedRevoke;
  CloudAccountsGrant value = grant();
  @override
  Future<CloudAccountsGrant> connect() {
    connects++;
    if (failConnect) throw StateError('secret');
    return pending?.future ?? Future.value(value);
  }

  @override
  Future<void> revoke(CloudAccountsGrant grant) async {
    revokes++;
    if (failRevoke) throw StateError('secret');
    await delayedRevoke?.future;
  }
}

CloudAccountsGrant grant({
  String issuer = HttpCloudStatusTransport.accountsIssuer,
}) => CloudAccountsGrant(
  token: 'fake-only',
  issuer: issuer,
  audience: 'https://cloud.example.test',
  clientId: 'fake-native-client',
  expiresAt: DateTime.utc(2030),
);
void main() {
  late Broker broker;
  late AccountsCloudSessionProvider provider;
  late DateTime now;
  setUp(() {
    broker = Broker();
    now = DateTime.utc(2026);
    provider = AccountsCloudSessionProvider(
      broker: broker,
      audience: 'https://cloud.example.test',
      clientId: 'fake-native-client',
      now: () => now,
      timeout: const Duration(milliseconds: 30),
    );
  });
  tearDown(() => provider.dispose());
  test('no session or IO until explicit connect', () async {
    expect(provider.currentSessionKey, null);
    expect(broker.connects, 0);
    await expectLater(provider.lease(), throwsA(isA<CloudStatusUnavailable>()));
  });
  test('fresh generation per replacement and exact Accounts lease', () async {
    expect(await provider.connect(), true);
    final a = await provider.lease();
    expect(a.issuer, HttpCloudStatusTransport.accountsIssuer);
    expect(await provider.connect(), true);
    expect(provider.currentSessionKey, isNot(a.sessionKey));
  });
  test('expiry clears local authority', () async {
    await provider.connect();
    now = DateTime.utc(2031);
    expect(provider.currentSessionKey, null);
    await expectLater(provider.lease(), throwsA(isA<CloudStatusUnavailable>()));
  });
  test('wrong issuer never installed', () async {
    broker.value = grant(issuer: 'https://evil.invalid');
    expect(await provider.connect(), false);
    expect(provider.currentSessionKey, null);
    expect(broker.revokes, 1);
  });
  test('synchronous broker failure sanitized and releases slot', () async {
    broker.failConnect = true;
    expect(await provider.connect(), false);
    expect(provider.connecting, false);
    expect(provider.currentSessionKey, null);
  });
  test('timeout keeps outstanding issuance slot; late grant revoked', () async {
    broker.pending = Completer();
    expect(await provider.connect(), false);
    expect(provider.connecting, true);
    expect(await provider.connect(), false);
    expect(broker.connects, 1);
    broker.pending!.complete(grant());
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(provider.currentSessionKey, null);
    expect(broker.revokes, 1);
    expect(provider.connecting, false);
  });
  test('signout during connect cannot install late grant', () async {
    broker.pending = Completer();
    final pending = provider.connect();
    expect(await provider.signOut(), false);
    broker.pending!.complete(grant());
    expect(await pending, false);
    expect(provider.currentSessionKey, null);
    expect(broker.revokes, 1);
  });
  test('remote revoke failure does not keep local session', () async {
    await provider.connect();
    broker.failRevoke = true;
    expect(await provider.signOut(), false);
    expect(provider.currentSessionKey, null);
  });
  test('dispose only local clear and rejects further connect', () async {
    await provider.connect();
    provider.dispose();
    expect(provider.currentSessionKey, null);
    expect(broker.revokes, 0);
    expect(await provider.connect(), false);
  });
  test(
    'Accounts session to HTTP catalog to pending request, then signout',
    () async {
      final wire =
          jsonDecode(
                File(
                  'tool/cloud_native_status_fixture.json',
                ).readAsStringSync(),
              )
              as Map;
      final b = wire['binding'] as Map;
      final binding = CloudProductBinding(
        subscription: b['subscription'],
        organization: b['organization'],
        product: b['product'],
        instance: b['instance'],
      );
      final actions = <String>[];
      final client = MockClient((request) async {
        expect(request.headers['authorization'], 'Bearer fake-only');
        expect(request.followRedirects, false);
        final body = jsonDecode(request.body) as Map;
        actions.add(body['action'] as String);
        final route =
            wire[body['action'] == 'catalog.plans'
                    ? 'plans'
                    : body['action'] == 'catalog.enrollmentContext'
                    ? 'enrollmentContext'
                    : 'accepted']
                as Map;
        return http.Response(
          jsonEncode(route['body']),
          route['status'] as int,
          headers: Map<String, String>.from(route['headers'] as Map),
        );
      });
      final gateway = HttpCloudPlanGateway(
        prepareEnrollmentAttempt: (b, p, r, load) => load(),
        origin: Uri.parse('https://cloud.example.test'),
        accountsAudience: 'https://cloud.example.test',
        accountsClientId: 'fake-native-client',
        sessions: provider,
        httpClient: client,
        now: () => now,
      );
      final journey = CloudPlanJourney(binding: binding, gateway: gateway);
      expect(journey.offlineAvailable, true);
      await journey.load();
      expect(actions, isEmpty);
      expect(await provider.connect(), true);
      await journey.load();
      expect(journey.catalog?.plans.single.id, 'standard');
      await journey.requestPending('standard');
      expect(journey.pending, true);
      expect(actions, [
        'catalog.plans',
        'catalog.enrollmentContext',
        'catalog.accept',
      ]);
      expect(await provider.signOut(), true);
      expect(journey.connected, false);
      expect(journey.catalog, null);
      await journey.load();
      expect(actions, hasLength(3));
      expect(journey.offlineAvailable, true);
      journey.dispose();
      client.close();
    },
  );

  test('failed replacement revoke never issues a new grant', () async {
    expect(await provider.connect(), true);
    broker.failRevoke = true;
    expect(await provider.connect(), false);
    expect(broker.connects, 1);
    expect(provider.currentSessionKey, null);
  });
  test('expired replacement cannot issue after revoke settles', () async {
    expect(await provider.connect(), true);
    broker.delayedRevoke = Completer<void>();
    expect(await provider.connect(), false);
    broker.delayedRevoke!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(broker.connects, 1);
    expect(provider.currentSessionKey, null);
  });
}
