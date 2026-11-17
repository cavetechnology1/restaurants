import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';

class _Sessions implements CloudSessionProvider {
  @override
  String? currentSessionKey = 'session-A';
  late CloudSessionLease value;
  Future<CloudSessionLease>? pending;
  int reads = 0;
  @override
  Future<CloudSessionLease> lease() async {
    reads++;
    return pending ?? value;
  }
}

class _StreamingClient extends http.BaseClient {
  _StreamingClient(this.handler);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handler;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handler(request);
}

void main() {
  final native =
      jsonDecode(
            File('tool/cloud_native_status_fixture.json').readAsStringSync(),
          )
          as Map<String, dynamic>;
  final fixture = (native['pending'] as Map)['body'] as Map<String, dynamic>;
  final now = DateTime.fromMillisecondsSinceEpoch(
    fixture['evaluatedAt'] as int,
  );
  final binding = CloudProductBinding(
    subscription: 'sub',
    organization: fixture['organization'],
    product: fixture['product'],
    instance: fixture['instance'],
  );
  late _Sessions sessions;
  setUp(() {
    sessions =
        _Sessions()
          ..value = CloudSessionLease(
            token: 'synthetic-cloud-only',
            issuer: HttpCloudStatusTransport.accountsIssuer,
            audience: 'https://cloud.example.test',
            clientId: 'fixture-cloud-client',
            sessionKey: 'session-A',
            expiresAt: now.add(const Duration(hours: 1)),
          );
  });
  HttpCloudStatusTransport transport(
    http.Client client, {
    Duration timeout = const Duration(seconds: 1),
  }) => HttpCloudStatusTransport(
    origin: Uri.parse('https://cloud.example.test'),
    accountsAudience: 'https://cloud.example.test',
    accountsClientId: 'fixture-cloud-client',
    sessions: sessions,
    httpClient: client,
    now: () => now,
    timeout: timeout,
  );
  http.Response response([Object? body, int status = 200]) => http.Response(
    jsonEncode(body ?? fixture),
    status,
    headers: Map<String, String>.from(
      (native['pending'] as Map)['headers'] as Map,
    ),
  );
  http.Response replay(Map route) => http.Response(
    jsonEncode(route['body']),
    route['status'],
    headers: Map<String, String>.from(route['headers'] as Map),
  );
  test(
    'actual Cloud response fixture, exact route/auth/body; no cookies or redirects',
    () async {
      final client = MockClient((req) async {
        expect(req.method, 'POST');
        expect(
          req.url.toString(),
          'https://cloud.example.test/native/restaurants/v1/entitlement',
        );
        expect(req.headers['authorization'], 'Bearer synthetic-cloud-only');
        expect(req.headers.containsKey('origin'), false);
        expect(req.headers.containsKey('cookie'), false);
        expect(req.followRedirects, false);
        expect(req.maxRedirects, 0);
        expect(jsonDecode(req.body), binding.toQuery());
        return response();
      });
      expect(await transport(client).read(binding), fixture);
    },
  );
  test(
    'actual canceled native route is accepted without paid rights',
    () async {
      final route = native['canceled'] as Map;
      final result = await transport(
        MockClient((_) async => replay(route)),
      ).read(binding);
      expect(result['reason'], 'canceled');
      expect(result['features'], isEmpty);
      expect(result['paidUntil'], isNull);
    },
  );
  for (final denialCase in ['wrongShop', 'revokedSession']) {
    test('Accounts-only native $denialCase denial fails closed', () async {
      final denial = native[denialCase] as Map;
      expect(denial['status'], isNot(200));
      await expectLater(
        transport(MockClient((_) async => replay(denial))).read(binding),
        throwsA(isA<CloudStatusUnavailable>()),
      );
    });
  }
  test('actual native route refuses fake active lifecycle', () async {
    final denial = native['activeFake'] as Map;
    expect(denial['status'], isNot(200));
    await expectLater(
      transport(MockClient((_) async => replay(denial))).read(binding),
      throwsA(isA<CloudStatusUnavailable>()),
    );
  });
  test(
    'legacy active snapshot cannot impersonate native paid enrollment',
    () async {
      final body = Map<String, dynamic>.of(fixture)..addAll({
        'reason': 'active',
        'features': ['paid'],
        'paidUntil': now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      });
      await expectLater(
        transport(MockClient((_) async => response(body))).read(binding),
        throwsA(isA<CloudStatusUnavailable>()),
      );
    },
  );
  test('case-folded duplicate headers are rejected as ambiguous', () async {
    await expectLater(
      transport(
        MockClient(
          (_) async => http.Response(
            jsonEncode(fixture),
            200,
            headers: {
              'Content-Type': 'application/json',
              'content-type': 'text/html',
              'Cache-Control': 'no-store',
            },
          ),
        ),
      ).read(binding),
      throwsA(isA<CloudStatusUnavailable>()),
    );
  });
  test('reject unqualified URL and timeout configuration', () {
    for (final url in [
      'http://cloud.example.test',
      'https://user:pw@cloud.example.test',
      'https://cloud.example.test/path',
      'https://cloud.example.test/?x=1',
      'https://cloud.example.test/#x',
    ]) {
      expect(
        () => HttpCloudStatusTransport(
          origin: Uri.parse(url),
          accountsAudience: 'https://cloud.example.test',
          accountsClientId: 'fixture-cloud-client',
          sessions: sessions,
          httpClient: MockClient((_) async => response()),
        ),
        throwsArgumentError,
      );
    }
    expect(
      () => transport(
        MockClient((_) async => response()),
        timeout: Duration.zero,
      ),
      throwsArgumentError,
    );
  });
  test('reject absent session without requesting a token or HTTP', () async {
    sessions.currentSessionKey = null;
    var calls = 0;
    await expectLater(
      transport(
        MockClient((_) async {
          calls++;
          return response();
        }),
      ).read(binding),
      throwsA(isA<CloudStatusUnavailable>()),
    );
    expect(calls, 0);
    expect(sessions.reads, 0);
  });
  for (final kind in [
    'wrong-issuer',
    'wrong-audience',
    'wrong-client',
    'expired',
    'whitespace',
    'wrong-session',
  ]) {
    test('reject $kind before HTTP', () async {
      var calls = 0;
      sessions.value = CloudSessionLease(
        token: kind == 'whitespace' ? 'bad token' : 'synthetic',
        issuer:
            kind == 'wrong-issuer'
                ? 'https://securetoken.google.com/cave-cloud'
                : HttpCloudStatusTransport.accountsIssuer,
        audience:
            kind == 'wrong-audience'
                ? 'https://pos.example.test'
                : 'https://cloud.example.test',
        clientId:
            kind == 'wrong-client' ? 'wrong-client' : 'fixture-cloud-client',
        sessionKey: kind == 'wrong-session' ? 'session-B' : 'session-A',
        expiresAt: kind == 'expired' ? now : now.add(const Duration(hours: 1)),
      );
      await expectLater(
        transport(
          MockClient((_) async {
            calls++;
            return response();
          }),
        ).read(binding),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(calls, 0);
    });
  }
  for (final code in [301, 302, 401, 403, 429, 500]) {
    test('HTTP $code is generic, never retried or accepted', () async {
      var calls = 0;
      await expectLater(
        transport(
          MockClient((_) async {
            calls++;
            return response({'secret': 'never expose'}, code);
          }),
        ).read(binding),
        throwsA(predicate((e) => e.toString() == 'Cloud status unavailable')),
      );
      expect(calls, 1);
    });
  }
  test(
    'Restaurants network failure is bounded and a later explicit read succeeds',
    () async {
      expect(binding.product, 'restaurants');
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        expect(req.url.path, '/native/restaurants/v1/entitlement');
        expect(jsonDecode(req.body), binding.toQuery());
        if (calls == 1) throw const SocketException('synthetic unavailable');
        return response();
      });
      final reader = transport(client);
      await expectLater(
        reader.read(binding),
        throwsA(predicate((e) => e.toString() == 'Cloud status unavailable')),
      );
      expect(calls, 1, reason: 'The failed action must not retry itself.');
      expect(sessions.currentSessionKey, 'session-A');
      expect(await reader.read(binding), fixture);
      expect(calls, 2);
      final status = CloudCommercialStatus.parse(fixture, binding, now);
      expect(status.offlineCoreAvailable, true);
      expect(
        status.features,
        isEmpty,
        reason: 'A pending response cannot grant paid rights.',
      );
    },
  );
  test(
    'a dispatched Restaurants response is discarded after session generation replacement',
    () async {
      final entered = Completer<void>(), release = Completer<void>();
      var calls = 0;
      final reader = transport(
        MockClient((req) async {
          calls++;
          expect(req.url.path, '/native/restaurants/v1/entitlement');
          expect(req.headers['authorization'], 'Bearer synthetic-cloud-only');
          entered.complete();
          await release.future;
          return response();
        }),
      );
      final result = reader.read(binding);
      final rejected = expectLater(
        result,
        throwsA(isA<CloudStatusUnavailable>()),
      );
      await entered.future.timeout(const Duration(seconds: 2));
      expect(
        calls,
        1,
        reason: 'This must test a dispatched request, not an early denial.',
      );
      sessions.currentSessionKey = 'session-B';
      release.complete();
      await rejected;
      expect(calls, 1);
      expect(sessions.currentSessionKey, 'session-B');
    },
  );
  test('timeout during auth prevents late HTTP', () async {
    final lease = Completer<CloudSessionLease>();
    sessions.pending = lease.future;
    var calls = 0;
    await expectLater(
      transport(
        MockClient((_) async {
          calls++;
          return response();
        }),
        timeout: const Duration(milliseconds: 5),
      ).read(binding),
      throwsA(isA<CloudStatusUnavailable>()),
    );
    lease.complete(sessions.value);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(calls, 0);
  });
  test('session changes while streaming discard even valid bytes', () async {
    Stream<List<int>> chunks() async* {
      yield utf8.encode('{');
      sessions.currentSessionKey = 'session-new-generation';
      yield utf8.encode(jsonEncode(fixture).substring(1));
    }

    final client = _StreamingClient(
      (_) async => http.StreamedResponse(
        chunks(),
        200,
        headers: {
          'content-type': 'application/json',
          'cache-control': 'no-store',
        },
      ),
    );
    await expectLater(
      transport(client).read(binding),
      throwsA(isA<CloudStatusUnavailable>()),
    );
  });
  test(
    'unknown-length stream is bounded and abort signal is completed',
    () async {
      var aborted = false;
      final client = _StreamingClient((request) async {
        expect(request, isA<http.AbortableRequest>());
        (request as http.AbortableRequest).abortTrigger!.then(
          (_) => aborted = true,
        );
        return http.StreamedResponse(
          Stream.fromIterable([List.filled(32768, 32), List.filled(32769, 32)]),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        );
      });
      await expectLater(
        transport(client).read(binding),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(aborted, true);
    },
  );
  test(
    'timeout aborts a stalled response without closing a shared client',
    () async {
      var aborted = false;
      final stream = StreamController<List<int>>();
      final client = _StreamingClient((request) async {
        (request as http.AbortableRequest).abortTrigger!.then((_) {
          aborted = true;
          stream.addError(http.RequestAbortedException());
          stream.close();
        });
        return http.StreamedResponse(
          stream.stream,
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        );
      });
      await expectLater(
        transport(
          client,
          timeout: const Duration(milliseconds: 5),
        ).read(binding),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(aborted, true);
    },
  );
  for (final kind in [
    'wrong-shop',
    'wrong-product',
    'wrong-instance',
    'oversized',
    'non-json',
    'cacheable',
    'array',
  ]) {
    test('reject $kind response', () async {
      final body = Map<String, dynamic>.of(fixture);
      if (kind == 'wrong-shop') body['organization'] = 'another';
      if (kind == 'wrong-product') body['product'] = 'another';
      if (kind == 'wrong-instance') body['instance'] = 'another';
      if (kind == 'oversized') body['extra'] = 'x' * 65536;
      await expectLater(
        transport(
          MockClient(
            (_) async => http.Response(
              jsonEncode(kind == 'array' ? [] : body),
              200,
              headers: {
                'content-type':
                    kind == 'non-json' ? 'text/html' : 'application/json',
                'cache-control': kind == 'cacheable' ? 'public' : 'no-store',
              },
            ),
          ),
        ).read(binding),
        throwsA(isA<CloudStatusUnavailable>()),
      );
    });
  }
}
