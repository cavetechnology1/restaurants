import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_models.dart';
import 'package:cave_restaurants/core/services/cloud_paid_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';

class _Sessions implements CloudSessionProvider {
  @override
  String? currentSessionKey = 'session';
  String audience = 'https://cloud.example.test';
  int calls = 0;
  Completer<CloudSessionLease>? blocked;
  CloudSessionLease get grant => CloudSessionLease(
    token: 'fictional-native-grant',
    issuer: 'https://accounts.example.test',
    audience: audience,
    clientId: 'cave-restaurants-native',
    sessionKey: currentSessionKey!,
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
  @override
  Future<CloudSessionLease> lease() async {
    calls++;
    return blocked == null ? grant : await blocked!.future;
  }
}

void main() {
  late _Sessions sessions;
  late CloudCommercialScope scope;
  late String device;
  Map<String, String> headers() => {
    'content-type': 'application/json',
    'cache-control': 'no-store',
    'x-cave-cloud-target': 'a' * 64,
  };
  HttpCloudPaidGateway gateway(
    http.Client client, {
    Duration timeout = const Duration(seconds: 1),
  }) => HttpCloudPaidGateway(
    origin: Uri.parse('https://cloud.example.test'),
    accountsOrigin: 'https://accounts.example.test',
    clientId: 'cave-restaurants-native',
    targetBinding: 'a' * 64,
    sessions: sessions,
    client: client,
    timeout: timeout,
  );
  setUp(() {
    sessions = _Sessions();
    scope = CloudCommercialScope(
      actor: 'accounts:owner',
      role: 'owner',
      organization: 'org',
      product: 'restaurants',
      instance: 'installation',
      targetBinding: 'a' * 64,
    );
    device = paidEncode(List.filled(32, 7));
  });
  test(
    'exact native product/target framing and public Accounts grant audience',
    () async {
      final client = MockClient((request) async {
        expect(
          request.url.toString(),
          'https://cloud.example.test/native/restaurants/v1/commands',
        );
        expect(request.followRedirects, isFalse);
        expect(request.headers['x-cave-cloud-target'], 'a' * 64);
        expect(
          request.headers['authorization'],
          'Bearer fictional-native-grant',
        );
        expect(jsonDecode(request.body), {
          'action': 'license.status',
          'device': device,
          'organization': 'org',
          'product': 'restaurants',
          'instance': 'installation',
        });
        return http.Response('{}', 200, headers: headers());
      });
      expect(
        await gateway(client).command(scope, {
          'action': 'license.status',
          'device': device,
        }, isCurrent: () => true),
        isEmpty,
      );
      client.close();
    },
  );
  test(
    'managed Accounts backchannel audience cannot substitute for native grant',
    () async {
      sessions.audience = 'https://accounts-api.example.test';
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('{}', 200, headers: headers());
      });
      await expectLater(
        gateway(client).command(scope, {
          'action': 'license.status',
          'device': device,
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(requests, 0);
      client.close();
    },
  );
  for (final problem in ['target', 'cache', 'redirect', 'type']) {
    test(
      'wrong response $problem is refused before body can become authority',
      () async {
        final h = headers();
        if (problem == 'target') h['x-cave-cloud-target'] = 'b' * 64;
        if (problem == 'cache') h['cache-control'] = 'public';
        if (problem == 'type') h['content-type'] = 'text/html';
        final client = MockClient(
          (_) async => http.Response(
            '{}',
            problem == 'redirect' ? 302 : 200,
            headers: h,
          ),
        );
        await expectLater(
          gateway(client).command(scope, {
            'action': 'license.status',
            'device': device,
          }, isCurrent: () => true),
          throwsA(isA<CloudStatusUnavailable>()),
        );
        client.close();
      },
    );
  }
  test(
    'foreign product or target refuses before credentials and network',
    () async {
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('{}', 200, headers: headers());
      });
      for (final foreign in [
        CloudCommercialScope(
          actor: scope.actor,
          role: scope.role,
          organization: 'org',
          product: 'pos',
          instance: 'installation',
          targetBinding: 'a' * 64,
        ),
        CloudCommercialScope(
          actor: scope.actor,
          role: scope.role,
          organization: 'org',
          product: 'restaurants',
          instance: 'installation',
          targetBinding: 'b' * 64,
        ),
      ]) {
        await expectLater(
          gateway(client).command(foreign, {
            'action': 'license.status',
            'device': device,
          }, isCurrent: () => true),
          throwsA(isA<CloudStatusUnavailable>()),
        );
      }
      expect(sessions.calls, 0);
      expect(requests, 0);
      client.close();
    },
  );
  test(
    'timeout retains actual pending work cap and late grant dispatches no request',
    () async {
      sessions.blocked = Completer<CloudSessionLease>();
      var requests = 0;
      final client = MockClient((_) async {
            requests++;
            return http.Response('{}', 200, headers: headers());
          }),
          g = gateway(client, timeout: const Duration(milliseconds: 20));
      final waiting = List.generate(
        4,
        (_) => g
            .command(scope, {
              'action': 'license.status',
              'device': device,
            }, isCurrent: () => true)
            .then((_) => false, onError: (_) => true),
      );
      expect(await Future.wait(waiting), everyElement(isTrue));
      expect(sessions.calls, 4);
      await expectLater(
        g.command(scope, {
          'action': 'license.status',
          'device': device,
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(sessions.calls, 4);
      sessions.blocked!.complete(sessions.grant);
      sessions.blocked = null;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(requests, 0);
      expect(
        await g.command(scope, {
          'action': 'license.status',
          'device': device,
        }, isCurrent: () => true),
        isEmpty,
      );
      expect(requests, 1);
      client.close();
    },
  );
  test(
    'extra common framing, proof fields and caller payment fields reject',
    () async {
      final client = MockClient((_) async => throw StateError('must not send'));
      for (final command in <Map<String, Object?>>[
        {'action': 'license.status', 'device': device, 'product': 'restaurants'},
        {
          'action': 'license.issue',
          'request': 'req',
          'device': device,
          'order': 'order',
          'expectedRevision': 0,
          'proof': {
            'challenge': paidEncode(List.filled(32, 2)),
            'signature': paidEncode([0x30, 6, 2, 1, 1, 2, 1, 1]),
            'price': 1,
          },
        },
        {'action': 'license.status', 'device': device, 'paid': true},
      ]) {
        await expectLater(
          gateway(client).command(scope, command, isCurrent: () => true),
          throwsFormatException,
        );
      }
      expect(sessions.calls, 0);
      client.close();
    },
  );
  test(
    'organization directory has no fabricated instance and retains required target',
    () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.url.path, '/native/restaurants/v1/commands');
        expect(request.headers['x-cave-cloud-target'], 'a' * 64);
        expect(jsonDecode(request.body), {
          'action': 'workspace.installations',
          'organization': 'org',
          'product': 'restaurants',
          'revision': null,
          'offset': 0,
        });
        return http.Response('{}', 200, headers: headers());
      });
      await gateway(client).directoryCommand('restaurants', {
        'action': 'workspace.installations',
        'organization': 'org',
        'revision': null,
        'offset': 0,
      }, isCurrent: () => true);
      expect(calls, 1);
      client.close();
    },
  );
  test(
    'strict management requests reject actor/proof/instance injection before credentials',
    () async {
      var network = 0;
      final client = MockClient((_) async {
        network++;
        return http.Response('{}', 200, headers: headers());
      });
      final g = gateway(client);
      final intent = {
        'operation': 'license.issue',
        'request': 'saved',
        'device': device,
        'order': 'paidOrder',
        'expectedRevision': 0,
      };
      for (final command in [
        {
          'action': 'license.resolve',
          'intent': {...intent, 'actor': 'other'},
          'acknowledged': true,
        },
        {
          'action': 'license.resolve',
          'intent': {...intent, 'proof': {}},
          'acknowledged': true,
        },
        {'action': 'license.resolve', 'intent': intent, 'acknowledged': false},
        {'action': 'license.devices', 'device': device},
        {
          'action': 'license.eligibility',
          'device': device,
          'order': 'paidOrder',
          'instance': 'other',
        },
      ]) {
        await expectLater(
          g.command(scope, command, isCurrent: () => true),
          throwsFormatException,
        );
      }
      await expectLater(
        g.directoryCommand('restaurants', {
          'action': 'workspace.installations',
          'organization': 'org',
          'revision': null,
          'offset': 0,
          'instance': 'invented',
        }, isCurrent: () => true),
        throwsFormatException,
      );
      expect(sessions.calls, 0);
      expect(network, 0);
      client.close();
    },
  );
  test(
    'directory body ceiling is bounded separately from ordinary paid commands',
    () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({'padding': 'x' * 150000}),
          200,
          headers: headers(),
        ),
      );
      final g = gateway(client);
      expect(
        (await g.directoryCommand('restaurants', {
          'action': 'workspace.installations',
          'organization': 'org',
          'revision': null,
          'offset': 0,
        }, isCurrent: () => true))['padding'],
        hasLength(150000),
      );
      await expectLater(
        g.command(scope, {
          'action': 'license.status',
          'device': device,
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      client.close();
      final over = MockClient(
        (_) async => http.Response(
          jsonEncode({'padding': 'x' * 200000}),
          200,
          headers: headers(),
        ),
      );
      await expectLater(
        gateway(over).directoryCommand('restaurants', {
          'action': 'workspace.installations',
          'organization': 'org',
          'revision': null,
          'offset': 0,
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      over.close();
    },
  );
}
