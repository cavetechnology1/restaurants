import 'dart:async';
import 'dart:convert';
import 'dart:io';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_enrollment_attempt_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_plan_http_gateway.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_plan_journey.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_commercial_status.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_status_http_transport.dart';

class Sessions implements CloudSessionProvider {
  @override
  String? currentSessionKey = 'A';
  late CloudSessionLease value;
  Future<CloudSessionLease>? delayed;
  @override
  Future<CloudSessionLease> lease() async => delayed ?? value;
}

class StreamClient extends http.BaseClient {
  StreamClient(this.handler);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handler;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) => handler(r);
}

void main() {
  final wire =
      jsonDecode(
            File('tool/cloud_native_status_fixture.json').readAsStringSync(),
          )
          as Map;
  final b = wire['binding'] as Map;
  final binding = CloudProductBinding(
    subscription: b['subscription'],
    organization: b['organization'],
    product: b['product'],
    instance: b['instance'],
  );
  final now = DateTime.utc(2026);
  late Sessions sessions;
  setUp(
    () =>
        sessions =
            Sessions()
              ..value = CloudSessionLease(
                token: 'synthetic',
                issuer: HttpCloudPlanGateway.accountsIssuer,
                audience: 'https://cloud.example.test',
                clientId: 'fake-client',
                sessionKey: 'A',
                expiresAt: now.add(Duration(hours: 1)),
              ),
  );
  http.Response replay(String name) => http.Response(
    jsonEncode(wire[name]['body']),
    wire[name]['status'],
    headers: Map<String, String>.from(wire[name]['headers']),
  );
  CloudPlanJourney journey(
    http.Client client, {
    Duration timeout = const Duration(seconds: 1),
    CloudEnrollmentAttempt? prepare,
  }) => CloudPlanJourney(
    binding: binding,
    gateway: HttpCloudPlanGateway(
      prepareEnrollmentAttempt:
          prepare ?? (binding, plan, revision, load) async => 0,
      origin: Uri.parse('https://cloud.example.test'),
      accountsAudience: 'https://cloud.example.test',
      accountsClientId: 'fake-client',
      sessions: sessions,
      httpClient: client,
      now: () => now,
      timeout: timeout,
    ),
  );
  test(
    'gateway pins actual context before accept and never refreshes uncertain retry',
    () async {
      final dir = await Directory.systemTemp.createTemp('gateway-attempt-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/attempt.json');
      var contexts = 0, accepts = 0;
      Future<int> prepare(
        CloudProductBinding b,
        String p,
        int r,
        Future<int> Function() load,
      ) => FileCloudEnrollmentAttemptStore(file).prepare(b, p, r, load);
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        if (body['action'] == 'catalog.plans') return replay('plans');
        if (body['action'] == 'catalog.enrollmentContext') {
          contexts++;
          return http.Response(
            jsonEncode({
              'organization': binding.organization,
              'product': binding.product,
              'instance': binding.instance,
              'generation': 7,
            }),
            200,
            headers: {
              'content-type': 'application/json',
              'cache-control': 'no-store',
            },
          );
        }
        expect(body['action'], 'catalog.accept');
        expect(body['expectedGeneration'], 7);
        expect(await file.exists(), true);
        accepts++;
        return http.Response('{}', 503);
      });
      final first = journey(client, prepare: prepare);
      await first.load();
      await first.requestPending('standard');
      expect(first.pending, false);
      final reopened = journey(client, prepare: prepare);
      await reopened.load();
      await reopened.requestPending('standard');
      expect(contexts, 1);
      expect(accepts, 2);
    },
  );
  test('wrong context never persists an attempt or sends accept', () async {
    var accepts = 0;
    final j = journey(
      MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        if (body['action'] == 'catalog.plans') return replay('plans');
        if (body['action'] == 'catalog.accept') accepts++;
        return http.Response(
          jsonEncode({
            'organization': 'foreign',
            'product': binding.product,
            'instance': binding.instance,
            'generation': 0,
          }),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        );
      }),
      prepare: (b, p, r, load) => load(),
    );
    await j.load();
    await j.requestPending('standard');
    expect(accepts, 0);
  });
  test(
    'actual catalog and pending acceptance exact command shape, one explicit write',
    () async {
      final bodies = <Map>[];
      final j = journey(
        MockClient((r) async {
          expect(
            r.url.toString(),
            'https://cloud.example.test/native/restaurants/v1/commands',
          );
          expect(r.method, 'POST');
          expect(r.followRedirects, false);
          expect(r.maxRedirects, 0);
          expect(r.headers['authorization'], 'Bearer synthetic');
          expect(r.headers.containsKey('cookie'), false);
          final body = jsonDecode(r.body) as Map;
          bodies.add(body);
          return replay(
            body['action'] == 'catalog.plans' ? 'plans' : 'accepted',
          );
        }),
      );
      await j.load();
      expect(j.catalog, isNotNull);
      expect(bodies.single, {
        'action': 'catalog.plans',
        'organization': binding.organization,
        'product': binding.product,
      });
      await j.requestPending('standard');
      expect(j.pending, true);
      expect(bodies.last, {
        'action': 'catalog.accept',
        'expectedGeneration': 0,
        ...binding.toQuery(),
        'plan': 'standard',
        'revision': 1,
      });
      await j.requestPending('standard');
      expect(bodies.length, 2);
    },
  );
  for (final kind in [
    'issuer',
    'audience',
    'client',
    'session',
    'expired',
    'token',
  ]) {
    test('invalid $kind never dispatches', () async {
      var calls = 0;
      sessions.value = CloudSessionLease(
        token: kind == 'token' ? 'bad token' : 'synthetic',
        issuer:
            kind == 'issuer' ? 'wrong' : HttpCloudPlanGateway.accountsIssuer,
        audience:
            kind == 'audience'
                ? 'https://other.test'
                : 'https://cloud.example.test',
        clientId: kind == 'client' ? 'other' : 'fake-client',
        sessionKey: kind == 'session' ? 'B' : 'A',
        expiresAt: kind == 'expired' ? now : now.add(Duration(hours: 1)),
      );
      final j = journey(
        MockClient((_) async {
          calls++;
          return replay('plans');
        }),
      );
      await j.load();
      expect(j.catalog, null);
      expect(j.failed, true);
      expect(calls, 0);
    });
  }
  test('cancel during lease prevents late dispatch', () async {
    final c = Completer<CloudSessionLease>();
    sessions.delayed = c.future;
    var calls = 0;
    final j = journey(
      MockClient((_) async {
        calls++;
        return replay('plans');
      }),
    );
    final f = j.load();
    j.cancel();
    c.complete(sessions.value);
    await f;
    expect(calls, 0);
    expect(j.catalog, null);
  });
  test('session replacement during HTTP suppresses response', () async {
    final j = journey(
      MockClient((_) async {
        sessions.currentSessionKey = 'B';
        return replay('plans');
      }),
    );
    await j.load();
    expect(j.catalog, null);
  });
  for (final kind in ['redirect', 'cache', 'malformed', 'scope']) {
    test('reject $kind response without retry', () async {
      var calls = 0;
      final j = journey(
        MockClient((_) async {
          calls++;
          return http.Response(
            kind == 'malformed'
                ? 'bad json'
                : jsonEncode(
                  kind == 'scope'
                      ? {
                        ...Map<String, dynamic>.from(wire['plans']['body']),
                        'product': 'other',
                      }
                      : wire['plans']['body'],
                ),
            kind == 'redirect' ? 302 : 200,
            headers: {
              'content-type': 'application/json',
              'cache-control': kind == 'cache' ? 'public' : 'no-store',
            },
          );
        }),
      );
      await j.load();
      expect(j.failed, true);
      expect(j.catalog, null);
      expect(calls, 1);
    });
  }
  test(
    'pending acknowledgement rejects activation and leaves uncertain',
    () async {
      var calls = 0;
      final j = journey(
        MockClient((_) async {
          calls++;
          return calls == 1
              ? replay('plans')
              : http.Response(
                jsonEncode({
                  'subscription': binding.subscription,
                  'state': 'active',
                  'replayed': false,
                }),
                200,
                headers: {
                  'content-type': 'application/json',
                  'cache-control': 'no-store',
                },
              );
        }),
      );
      await j.load();
      await j.requestPending('standard');
      expect(j.pending, false);
      expect(j.enrollmentUncertain, true);
      await j.requestPending('standard');
      expect(calls, 2);
    },
  );
  test('stalled response aborts at timeout', () async {
    var aborted = false;
    final stream = StreamController<List<int>>();
    final j = journey(
      StreamClient((r) async {
        (r as http.AbortableRequest).abortTrigger!.then((_) {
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
      }),
      timeout: Duration(milliseconds: 5),
    );
    await j.load();
    await Future<void>.delayed(Duration(milliseconds: 10));
    expect(j.failed, true);
    expect(aborted, true);
  });
  test('unknown length overflow fails closed', () async {
    final j = journey(
      StreamClient(
        (_) async => http.StreamedResponse(
          Stream.value(List.filled(300001, 32)),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        ),
      ),
    );
    await j.load();
    expect(j.failed, true);
    expect(j.catalog, null);
  });
}
