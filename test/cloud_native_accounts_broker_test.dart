import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_native_accounts_broker.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';

void main() {
  late NativeCloudAccountsBroker broker;
  late http.Client client;
  final product = 'restaurants';
  late Map<String, dynamic> launch;
  late List<String> calls;
  late int opens;
  bool badUrl = false, badLease = false;
  Completer<http.Response>? delayed;
  http.Response json(Object body, {int status = 200}) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json', 'cache-control': 'no-store'},
  );
  setUp(() {
    calls = [];
    opens = 0;
    badUrl = false;
    badLease = false;
    delayed = null;
    client = MockClient((r) async {
      expect(r.followRedirects, false);
      expect(r.headers.containsKey('origin'), false);
      expect(r.headers.containsKey('cookie'), false);
      expect(r.headers.containsKey('authorization'), false);
      expect(r.url.origin, 'https://accounts.cave.technology');
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      expect(body['clientId'], 'cave-$product-native');
      calls.add(r.url.path);
      if (r.url.path.endsWith('session-launch-v1')) {
        launch = body;
        expect(Uri.parse(body['redirectUri']).path, '/auth/cave/callback');
        expect(body['challenge'], matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
        return delayed?.future ??
            json({
              'launchId': 'L' * 43,
              'authorizeUrl':
                  badUrl
                      ? 'https://evil.invalid'
                      : 'https://accounts.cave.technology/authorize/native-cloud?launch=${'L' * 43}',
            });
      }
      if (r.url.path.endsWith('session-redeem-v1')) {
        expect(body.keys.toSet(), {
          'clientId',
          'code',
          'verifier',
          'redirectUri',
        });
        expect(body['code'], 'C' * 43);
        expect(
          base64Url
              .encode(
                sha256.convert(ascii.encode(body['verifier'] as String)).bytes,
              )
              .replaceAll('=', ''),
          launch['challenge'],
        );
        expect(body['redirectUri'], launch['redirectUri']);
        return json({
          'token': 'T' * 43,
          'issuer': 'https://accounts.cave.technology',
          'audience': 'https://cloud.cave.technology',
          'clientId': 'cave-$product-native',
          'product': badLease ? 'wrong' : product,
          'issuedAt': 1000,
          'expiresAt': 5000,
        });
      }
      expect(r.url.path, '/api/native/cloud/session-revoke-v1');
      expect(body.keys.toSet(), {'clientId', 'token'});
      return json({'revoked': true});
    });
    broker = NativeCloudAccountsBroker(
      product: product,
      httpClient: client,
      now: () => DateTime.fromMillisecondsSinceEpoch(1000),
      openSystemBrowser: (uri) async {
        opens++;
        expect(uri.host, 'accounts.cave.technology');
        final callback = Uri.parse(launch['redirectUri']).replace(
          queryParameters: {'code': 'C' * 43, 'state': launch['state']},
        );
        final h = HttpClient();
        try {
          final req = await h.getUrl(callback);
          final response = await req.close();
          expect(response.statusCode, 200);
          await response.drain<void>();
        } finally {
          h.close(force: true);
        }
        return true;
      },
    );
  });
  tearDown(() async {
    await broker.cancel();
    client.close();
  });
  test(
    'real loopback callback with fake launch/redeem/revoke transport',
    () async {
      final grant = await broker.connect();
      expect(grant.token, 'T' * 43);
      expect(opens, 1);
      await broker.revoke(grant);
      expect(calls, [
        '/api/native/cloud/session-launch-v1',
        '/api/native/cloud/session-redeem-v1',
        '/api/native/cloud/session-revoke-v1',
      ]);
    },
  );
  test('untrusted authorize URL never opens browser or redeems', () async {
    badUrl = true;
    await expectLater(broker.connect(), throwsA(isA<CloudStatusUnavailable>()));
    expect(opens, 0);
    expect(calls, hasLength(1));
  });
  test('wrong product lease never accepted', () async {
    badLease = true;
    await expectLater(broker.connect(), throwsA(isA<CloudStatusUnavailable>()));
  });
  test('canceled pending launch never opens or redeems', () async {
    delayed = Completer();
    final pending = broker.connect();
    while (calls.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    await broker.cancel();
    delayed!.complete(
      json({
        'launchId': 'L' * 43,
        'authorizeUrl':
            'https://accounts.cave.technology/authorize/native-cloud?launch=${'L' * 43}',
      }),
    );
    await expectLater(pending, throwsA(isA<CloudStatusUnavailable>()));
    expect(opens, 0);
    expect(calls, hasLength(1));
  });
  test('unsupported product rejected without network', () {
    expect(
      () => NativeCloudAccountsBroker(
        product: 'other',
        httpClient: client,
        openSystemBrowser: (_) async => true,
      ),
      throwsArgumentError,
    );
    expect(calls, isEmpty);
  });
  for (final response in [
    http.Response('{}', 302, headers: {'location': 'https://evil.invalid'}),
    http.Response('{}', 200, headers: {'content-type': 'application/json'}),
    http.Response(
      'x' * 8193,
      200,
      headers: {
        'content-type': 'application/json',
        'cache-control': 'no-store',
      },
    ),
  ]) {
    test(
      'unsafe launch HTTP ${response.statusCode}/${response.body.length} never opens browser',
      () async {
        final unsafe = MockClient((_) async => response);
        final candidate = NativeCloudAccountsBroker(
          product: product,
          httpClient: unsafe,
          openSystemBrowser: (_) async {
            opens++;
            return true;
          },
        );
        await expectLater(
          candidate.connect(),
          throwsA(isA<CloudStatusUnavailable>()),
        );
        expect(opens, 0);
        await candidate.cancel();
        unsafe.close();
      },
    );
  }
}
