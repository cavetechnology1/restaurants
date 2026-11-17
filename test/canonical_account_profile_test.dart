import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/accounts/canonical_account_profile.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'support/canonical_profile_fixture.dart';

class _StreamClient extends http.BaseClient {
  _StreamClient(this.reply);
  final Future<http.StreamedResponse> Function(http.BaseRequest) reply;
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      reply(request);
  @override
  void close() {
    closed = true;
  }
}

void main() {
  late DateTime now;
  late CloudSession? session;
  late List<http.Request> calls;
  late Object projection, receipt;
  late int status;
  late Map<String, String> headers;
  setUp(() {
    now = DateTime.utc(2030, 1, 1);
    session = profileSession(now);
    calls = [];
    projection = profileProjection();
    receipt = profileReceipt(now);
    status = 200;
    headers = {};
  });
  Future<CanonicalAccountProfile?> read({
    Future<void> Function(http.Request)? during,
  }) => CanonicalAccountProfileClient(
    now: () => now,
    clientFactory:
        () => MockClient((request) async {
          calls.add(request);
          await during?.call(request);
          return profileJson(
            request.url.path.endsWith('/session-status') ? receipt : projection,
            status: status,
            headers: headers,
          );
        }),
  ).read(currentSession: () async => session);

  test(
    'native own-profile uses exact source routes, product bearer and empty body',
    () async {
      final value = await read();
      expect(value?.displayName, 'Canonical Owner');
      expect(value?.displayNameAr, 'الاسم المركزي');
      expect(value?.profileVersion, 3);
      expect(value?.avatarBytes, isNull);
      expect(value?.isFresh, true);
      expect(value!.remainingLifetime.inSeconds, lessThanOrEqualTo(60));
      expect(calls.map((r) => r.url.toString()), [
        'https://disabled.invalid/api/auth/cave/profile-self-native-v1',
        'https://disabled.invalid/api/auth/cave/session-status',
      ]);
      for (final call in calls) {
        expect(call.method, 'POST');
        expect(call.body, '{}');
        expect(call.headers['authorization'], 'Bearer ${session!.idToken}');
        expect(call.headers['x-cave-request'], '1');
        expect(call.headers['accept-encoding'], 'identity');
        expect(call.headers.containsKey('origin'), false);
        expect(call.followRedirects, false);
        expect(call.maxRedirects, 0);
        expect(call.url.hasQuery, false);
      }
    },
  );

  test('disabled and legacy modes never invoke the reader', () async {
    final client = CanonicalAccountProfileClient(
      clientFactory: () => throw StateError('must not open transport'),
    );
    expect(
      await CloudSyncService(
        centralAccounts: true,
        canonicalProfiles: false,
        canonicalProfileClient: client,
      ).fetchCanonicalAccountProfile(),
      isNull,
    );
    expect(
      await CloudSyncService(
        centralAccounts: false,
        canonicalProfiles: true,
        canonicalProfileClient: client,
      ).fetchCanonicalAccountProfile(),
      isNull,
    );
  });

  test('signed-out state opens no transport', () async {
    session = null;
    expect(await read(), isNull);
    expect(calls, isEmpty);
  });

  for (final claims in <Map<String, dynamic>>[
    {'aud': 'cave-account'},
    {'iss': 'https://foreign.invalid'},
    {'sub': 'another'},
    {'user_id': 'another'},
    {'cave_sid': 'short'},
    {'cave_epoch': -1},
    {'cave_epoch': 1.5},
    {
      'firebase': {'sign_in_provider': 'password'},
    },
    {
      'firebase': {'sign_in_provider': 'custom', 'tenant': 'other'},
    },
    {'exp': 0},
    {'iat': 9999999999},
    {'auth_time': 9999999999},
  ]) {
    test('invalid source token is rejected before network: $claims', () async {
      session = profileSession(now, claims: claims);
      expect(await read(), isNull);
      expect(calls, isEmpty);
    });
  }
  test('foreign product project is never sent to the source', () async {
    session = profileSession(now, project: 'cave-account');
    expect(await read(), isNull);
    expect(calls, isEmpty);
  });
  for (final code in [301, 302, 401, 403, 404, 500]) {
    test('HTTP $code stays unavailable without fallback or redirect', () async {
      status = code;
      expect(await read(), isNull);
      expect(calls.length, 1);
    });
  }
  for (final type in ['text/html', 'image/webp', 'application/jsonp']) {
    test('rejects response type $type', () async {
      headers = {'content-type': type};
      expect(await read(), isNull);
    });
  }
  test('rejects encoded response', () async {
    headers = {'content-encoding': 'gzip'};
    expect(await read(), isNull);
  });
  for (final change in <void Function(Map<String, dynamic>)>[
    (v) => v['email'] = 'owner@example.test',
    (v) => v['version'] = 2,
    (v) => v['profile']['email'] = 'owner@example.test',
    (v) => v['profile']['displayName'] = ' ',
    (v) => v['profile']['displayName'] = 'a' * 101,
    (v) => v['profile']['displayName'] = 'bad\u202e',
    (v) => v['profile']['profileVersion'] = -1,
    (v) =>
        v['profile']['names'] = {
          'en': {'email': 'wrong'},
        },
    (v) =>
        v['profile']['avatar'] = {
          'status': 'unavailable',
          'url': 'https://private.invalid',
        },
    (v) =>
        v['profile']['avatar'] = {
          'status': 'available',
          'mimeType': 'image/svg+xml',
          'base64': 'bad',
        },
    (v) =>
        v['profile']['avatar'] = {
          'status': 'available',
          'mimeType': 'image/webp',
          'base64': base64Encode(List.filled(65537, 1)),
        },
    (v) =>
        v['profile']['avatar'] = {
          'status': 'available',
          'mimeType': 'image/webp',
          'base64': 'UklGRgQAAABXRUJQ=',
        },
  ]) {
    test(
      'rejects malformed or expanded canonical projection ${change.hashCode}',
      () async {
        final changed = profileProjection();
        change(changed);
        projection = changed;
        expect(await read(), isNull);
        expect(calls.length, 1);
      },
    );
  }
  test(
    'accepts only inline bounded WebP bytes without following URLs',
    () async {
      final bytes = Uint8List.fromList([
        ...ascii.encode('RIFF'),
        4,
        0,
        0,
        0,
        ...ascii.encode('WEBP'),
      ]);
      (projection as Map)['profile']['avatar'] = {
        'status': 'available',
        'mimeType': 'image/webp',
        'base64': base64Encode(bytes),
      };
      expect((await read())?.avatarBytes, bytes);
      expect(calls.length, 2);
    },
  );
  for (final change in <void Function(Map<String, dynamic>)>[
    (v) => v['uid'] = 'foreign',
    (v) => v['state'] = 'legacy',
    (v) => v['expiresAt'] = v['checkedAt'],
    (v) => v['expiresAt'] = v['checkedAt'] + 3600001,
    (v) => v['centralUid'] = 'private',
  ]) {
    test(
      'invalid own-session receipt cannot authorize a display ${change.hashCode}',
      () async {
        final changed = profileReceipt(now);
        change(changed);
        receipt = changed;
        expect(await read(), isNull);
      },
    );
  }
  for (final route in ['profile-self-native-v1', 'session-status']) {
    test('sign-out during $route suppresses the late response', () async {
      expect(
        await read(
          during: (request) async {
            if (request.url.path.endsWith(route)) session = null;
          },
        ),
        isNull,
      );
    });
    test(
      'token replacement during $route suppresses the late response',
      () async {
        expect(
          await read(
            during: (request) async {
              if (request.url.path.endsWith(route)) {
                session = profileSession(now, claims: {'cave_epoch': 2});
              }
            },
          ),
          isNull,
        );
      },
    );
  }
  test(
    'receipt round-trip time is subtracted; expired receipts fail closed',
    () async {
      receipt = profileReceipt(now, lifetimeMs: 1000);
      expect(
        await read(
          during: (request) async {
            if (request.url.path.endsWith('session-status')) {
              now = now.add(const Duration(seconds: 2));
            }
          },
        ),
        isNull,
      );
    },
  );
  test(
    'profile expires with the shorter source lease and never survives backward time',
    () async {
      receipt = profileReceipt(now, lifetimeMs: 2000);
      final value = await read();
      expect(value?.isFresh, true);
      now = now.add(const Duration(seconds: 3));
      expect(value?.isFresh, false);
      now = now.subtract(const Duration(seconds: 4));
      expect(value?.isFresh, false);
    },
  );
  test(
    'an observed expired projection cannot revive after a clock correction',
    () async {
      receipt = profileReceipt(now, lifetimeMs: 2000);
      final value = await read();
      now = now.add(const Duration(seconds: 3));
      expect(value?.isFresh, false);
      now = now.subtract(const Duration(seconds: 2));
      expect(value?.isFresh, false);
    },
  );
  test('declared oversized body is rejected before reading bytes', () async {
    final transport = _StreamClient(
      (_) async => http.StreamedResponse(
        Stream.value(utf8.encode('{}')),
        200,
        contentLength: 131073,
        headers: {'content-type': 'application/json'},
      ),
    );
    expect(
      await CanonicalAccountProfileClient(
        now: () => now,
        clientFactory: () => transport,
      ).read(currentSession: () async => session),
      isNull,
    );
    expect(transport.closed, true);
  });
  test('malformed UTF-8 cannot become canonical display text', () async {
    final transport = _StreamClient(
      (_) async => http.StreamedResponse(
        Stream.value([0xff, 0xfe]),
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    expect(
      await CanonicalAccountProfileClient(
        now: () => now,
        clientFactory: () => transport,
      ).read(currentSession: () async => session),
      isNull,
    );
  });
  test('final binding check cannot freeze a source receipt deadline', () async {
    var restores = 0;
    final value = await CanonicalAccountProfileClient(
      now: () => now,
      clientFactory:
          () => MockClient(
            (request) async => profileJson(
              request.url.path.endsWith('/session-status')
                  ? profileReceipt(now, lifetimeMs: 20)
                  : profileProjection(),
            ),
          ),
    ).read(
      currentSession: () async {
        if (++restores == 3) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        return session;
      },
    );
    expect(value, isNull);
  });
  test('streamed body limit aborts before unbounded accumulation', () async {
    final transport = _StreamClient(
      (_) async => http.StreamedResponse(
        Stream.value(List.filled(131073, 32)),
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    final value = await CanonicalAccountProfileClient(
      now: () => now,
      clientFactory: () => transport,
    ).read(currentSession: () async => session);
    expect(value, isNull);
    expect(transport.closed, true);
  });
  test(
    'deadline closes transport; a late profile cannot start a session request',
    () async {
      final gate = Completer<http.StreamedResponse>();
      var sends = 0;
      final transport = _StreamClient((_) {
        sends++;
        return gate.future;
      });
      final value = await CanonicalAccountProfileClient(
        now: () => now,
        timeout: const Duration(milliseconds: 10),
        clientFactory: () => transport,
      ).read(currentSession: () async => session);
      expect(value, isNull);
      expect(transport.closed, true);
      gate.complete(
        http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode(profileProjection()))),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sends, 1);
    },
  );
}
