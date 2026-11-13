import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';

class _Vault implements CredentialVault {
  final values = <String, String>{};
  bool broken = false;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    if (broken) throw StateError('vault unavailable');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _Headers extends Fake implements HttpHeaders {
  final values = <String, Object>{};
  @override
  ContentType? contentType;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = value;
  }
}

class _Response extends StreamView<List<int>> implements HttpClientResponse {
  _Response(Map<String, dynamic> body)
    : super(Stream.value(utf8.encode(jsonEncode(body))));
  @override
  int get statusCode => 200;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.answer);
  final Future<Map<String, dynamic>> Function(String) answer;
  final body = StringBuffer();
  @override
  final headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  void write(Object? object) {
    body.write(object);
  }

  @override
  Future<HttpClientResponse> close() async =>
      _Response(await answer(body.toString()));
}

class _Http extends Fake implements HttpClient {
  final calls = <(Uri, Map<String, dynamic>)>[];
  String lookupUid = 'original-shops-uid';
  Completer<void>? gate;
  Completer<void>? logoutGate;
  Map<String, dynamic>? leaseResponse;
  @override
  Future<HttpClientRequest> postUrl(Uri url) async => _Request((raw) async {
    final body = jsonDecode(raw) as Map<String, dynamic>;
    calls.add((url, body));
    if (url.path.endsWith('native-exchange')) {
      if (gate != null) await gate!.future;
      return {
        'customToken': 'synthetic-custom',
        'productUid': 'original-shops-uid',
      };
    }
    if (url.path.contains('signInWithCustomToken')) {
      return {
        'idToken': 'synthetic-id',
        'refreshToken': 'synthetic-refresh',
        'expiresIn': '3600',
      };
    }
    if (url.path.contains('lookup')) {
      return {
        'users': [
          {'localId': lookupUid, 'email': 'synthetic@example.test'},
        ],
      };
    }
    if (url.path.endsWith('/session')) {
      return leaseResponse ??
          {
            'productUid': lookupUid,
            'projectId': 'restaurants-unconfigured',
            'expiresAt':
                DateTime.now()
                    .add(const Duration(hours: 1))
                    .millisecondsSinceEpoch,
          };
    }
    if (url.path.endsWith('/logout') && logoutGate != null) {
      await logoutGate!.future;
    }
    return {};
  });
  @override
  void close({bool force = false}) {}
}

void main() {
  const key = 'cave.accounts.session.restaurants-unconfigured';
  CaveAccountsClient client(_Http http, _Vault vault) => CaveAccountsClient(
    accountsOrigin: Uri.parse('https://accounts.example.test'),
    productExchange: Uri.parse(
      'https://shops.example.test/api/auth/cave/native-exchange',
    ),
    clientId: 'cave-restaurants-desktop',
    productProjectId: 'restaurants-unconfigured',
    firebaseApiKey: 'synthetic',
    httpClient: http,
    vault: vault,
  );
  Future<CloudSession> complete(CaveAccountsClient c) => c.completeNative(
    code: 'c' * 43,
    state: 's',
    expectedState: 's',
    verifier: 'v' * 43,
    redirectUri: Uri.parse('http://127.0.0.1:12345/cave/callback'),
  );

  test(
    'exchange preserves original UID and sends verifier only in the backend request body',
    () async {
      final http = _Http(), vault = _Vault();
      final c = client(http, vault);
      final session = await complete(c);
      expect(session.productUid, 'original-shops-uid');
      expect(session.email, 'synthetic@example.test');
      expect(http.calls.first.$2['clientId'], 'cave-restaurants-desktop');
      expect(http.calls.first.$2['verifier'], 'v' * 43);
      expect(
        http.calls.every(
          (call) => !call.$1.toString().contains('synthetic-id'),
        ),
        isTrue,
      );
      expect((await c.restore())!.productUid, 'original-shops-uid');
      c.dispose();
    },
  );
  test('wrong Firebase lookup UID cannot write any credential', () async {
    final http = _Http()..lookupUid = 'another-user', vault = _Vault();
    final c = client(http, vault);
    await expectLater(complete(c), throwsA(isA<CaveAuthException>()));
    expect(vault.values, isEmpty);
    c.dispose();
  });
  test(
    'vault failure rejects cloud authentication without a database fallback',
    () async {
      final http = _Http(), vault = _Vault()..broken = true;
      final c = client(http, vault);
      await expectLater(complete(c), throwsStateError);
      expect(vault.values, isEmpty);
      c.dispose();
    },
  );
  test('cancellation while exchanging cannot persist a late session', () async {
    final http = _Http()..gate = Completer<void>(), vault = _Vault();
    final c = client(http, vault);
    final result = complete(c);
    await Future<void>.delayed(Duration.zero);
    await c.cancelSignIn();
    http.gate!.complete();
    await expectLater(result, throwsA(isA<CaveAuthException>()));
    expect(vault.values, isEmpty);
    c.dispose();
  });
  test(
    'switching another account fails closed and leaves its old session intact',
    () async {
      final http = _Http(), vault = _Vault();
      final old = CloudSession(
        productUid: 'old-owner',
        idToken: 'old-id',
        refreshToken: 'old-refresh',
        projectId: 'restaurants-unconfigured',
        expiresAt: DateTime.now(),
      );
      vault.values[key] = jsonEncode(old.toJson());
      final c = client(http, vault);
      await expectLater(complete(c), throwsA(isA<CaveAuthException>()));
      expect((await c.restore())!.productUid, 'old-owner');
      c.dispose();
    },
  );
  test('late remote logout cannot erase a newly signed-in session', () async {
    final http = _Http()..logoutGate = Completer<void>(), vault = _Vault();
    final c = client(http, vault);
    await complete(c);
    final leaving = c.signOut();
    while (!http.calls.any((call) => call.$1.path.endsWith('/logout'))) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(await c.restore(), isNull);
    await complete(c);
    http.logoutGate!.complete();
    await leaving;
    expect((await c.restore())!.productUid, 'original-shops-uid');
    c.dispose();
  });
  test('corrupt stored state is cleared during explicit sign-out', () async {
    final vault = _Vault()..values[key] = 'invalid-json';
    final c = client(_Http(), vault);
    await c.signOut();
    expect(vault.values, isEmpty);
    c.dispose();
  });
  test(
    'native session lease binds product UID/project and expires without renewal',
    () async {
      final http = _Http(), c = client(http, _Vault());
      final session = await complete(c);
      final expires = await c.admissionLease(session);
      expect(expires.isAfter(DateTime.now()), true);
      expect(http.calls.last.$1.path, '/api/auth/cave/session');
      expect(http.calls.last.$2, isEmpty);
      for (final patch in [
        {'productUid': 'wrong'},
        {'projectId': 'cave-restaurants'},
        {'expiresAt': 'not-time'},
        {'expiresAt': 0},
        {
          'expiresAt':
              DateTime.now()
                  .add(const Duration(days: 1))
                  .millisecondsSinceEpoch,
        },
      ]) {
        http.leaseResponse = {
          'productUid': session.productUid,
          'projectId': 'restaurants-unconfigured',
          'expiresAt':
              DateTime.now()
                  .add(const Duration(hours: 1))
                  .millisecondsSinceEpoch,
          ...patch,
        };
        await expectLater(
          c.admissionLease(session),
          throwsA(isA<CaveAuthException>()),
        );
      }
      c.dispose();
    },
  );
}
