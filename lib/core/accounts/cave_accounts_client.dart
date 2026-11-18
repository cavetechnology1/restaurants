// Vendored from Cave Accounts adapters/flutter/lib/src/client.dart (central sign-in review).
// Keep protocol/security fixes aligned with that source; no new third-party dependency.
import 'dart:async';
import '../services/native_secret_namespace.dart';
import '../services/isolated_beta_runtime.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';

String _nonce() => base64UrlEncode(
  List.generate(32, (_) => Random.secure().nextInt(256)),
).replaceAll('=', '');
String _challenge(String verifier) => base64UrlEncode(
  sha256.convert(utf8.encode(verifier)).bytes,
).replaceAll('=', '');

class CaveAuthException implements Exception {
  final String code;
  const CaveAuthException(this.code);
  @override
  String toString() => 'CaveAuthException($code)';
}

abstract interface class CredentialVault {
  Future<void> write(String key, String value);
  Future<String?> read(String key);
  Future<void> delete(String key);
}

class OsCredentialVault implements CredentialVault {
  final FlutterSecureStorage storage;
  const OsCredentialVault([this.storage = NativeSecretNamespace.storage]);
  @override
  Future<void> write(String key, String value) => storage.write(
    key: NativeSecretNamespace.accountsKey(key),
    value: value,
    mOptions:
        IsolatedBetaRuntime.enabled ? NativeSecretNamespace.options : null,
  );
  @override
  Future<String?> read(String key) => storage.read(
    key: NativeSecretNamespace.accountsKey(key),
    mOptions:
        IsolatedBetaRuntime.enabled ? NativeSecretNamespace.options : null,
  );
  @override
  Future<void> delete(String key) => storage.delete(
    key: NativeSecretNamespace.accountsKey(key),
    mOptions:
        IsolatedBetaRuntime.enabled ? NativeSecretNamespace.options : null,
  );
}

class CloudSession {
  final String productUid, idToken, refreshToken, projectId;
  final String? email;
  final DateTime expiresAt;
  const CloudSession({
    required this.productUid,
    required this.idToken,
    required this.refreshToken,
    required this.projectId,
    required this.expiresAt,
    this.email,
  });
  Map<String, dynamic> toJson() => {
    'productUid': productUid,
    'idToken': idToken,
    'refreshToken': refreshToken,
    'projectId': projectId,
    'email': email,
    'expiresAt': expiresAt.toUtc().toIso8601String(),
  };
  factory CloudSession.fromJson(Map<String, dynamic> d) => CloudSession(
    productUid: d['productUid'] as String,
    idToken: d['idToken'] as String,
    refreshToken: d['refreshToken'] as String,
    projectId: d['projectId'] as String,
    email: d['email'] as String?,
    expiresAt: DateTime.parse(d['expiresAt'] as String),
  );
}

class NativeLaunch {
  final int generation;
  final String state, verifier;
  final Uri redirectUri, authorizeUri;
  final DateTime expiresAt;
  const NativeLaunch({
    this.generation = 0,
    required this.state,
    required this.verifier,
    required this.redirectUri,
    required this.authorizeUri,
    required this.expiresAt,
  });
}

class CaveAccountsClient {
  // Display invalidation only: no new session authority or persistence.
  static final _sessionChanges = StreamController<String>.broadcast(sync: true);
  static Stream<String> get sessionChanges => _sessionChanges.stream;
  static final _sessionRevisions = <String, int>{};
  static int sessionRevisionFor(String projectId) =>
      _sessionRevisions[projectId] ?? 0;
  void _notifySessionChange() {
    _sessionRevisions[productProjectId] =
        sessionRevisionFor(productProjectId) + 1;
    _sessionChanges.add(productProjectId);
  }

  final Uri accountsOrigin, productExchange;
  final String clientId, productProjectId, firebaseApiKey;
  final CredentialVault vault;
  final bool localOnly;
  final Future<bool> Function(Uri) openBrowser;
  final Future<void> Function(String oldUid, String newUid)?
  beforeAccountSwitch;
  final HttpClient _http;
  Future<CloudSession>? _refreshing;
  int _generation = 0;
  HttpServer? _callbackServer;
  Completer<String>? _callbackResult;
  Future<void> _vaultWrites = Future.value();
  Future<void> _persist(CloudSession session, int generation) async {
    final operation = _vaultWrites.then((_) async {
      if (generation != _generation) {
        throw const CaveAuthException('sign_in_cancelled');
      }
      _notifySessionChange();
      await vault.write(_key, jsonEncode(session.toJson()));
      _notifySessionChange();
      if (generation != _generation) {
        await vault.delete(_key);
        throw const CaveAuthException('sign_in_cancelled');
      }
    });
    _vaultWrites = operation.catchError((Object _) {});
    await operation;
  }

  CaveAccountsClient({
    required this.accountsOrigin,
    required this.productExchange,
    required this.clientId,
    required this.productProjectId,
    required this.firebaseApiKey,
    CredentialVault? vault,
    this.localOnly = false,
    this.beforeAccountSwitch,
    Future<bool> Function(Uri)? openBrowser,
    HttpClient? httpClient,
  }) : vault = vault ?? const OsCredentialVault(),
       openBrowser =
           openBrowser ??
           ((uri) => launchUrl(uri, mode: LaunchMode.externalApplication)),
       _http = httpClient ?? HttpClient() {
    for (final uri in [accountsOrigin, productExchange]) {
      if (uri.scheme != 'https' &&
          !(localOnly &&
              uri.scheme == 'http' &&
              (uri.host == '127.0.0.1' || uri.host == 'localhost'))) {
        throw const CaveAuthException('https_required');
      }
    }
    if (localOnly &&
        !{
          'demo-restaurants-unconfigured',
          'demo-cave-ai',
        }.contains(productProjectId)) {
      throw const CaveAuthException('demo_project_required');
    }
  }
  String get _key => 'cave.accounts.session.$productProjectId';
  Future<Map<String, dynamic>> _post(
    Uri uri,
    Map<String, dynamic> body, {
    String? idToken,
  }) async {
    final request = await _http
        .postUrl(uri)
        .timeout(const Duration(seconds: 10));
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.headers.set('X-Cave-Request', '1');
    if (idToken != null) {
      request.headers.set('Authorization', 'Bearer $idToken');
    }
    request.write(jsonEncode(body));
    final response = await request.close().timeout(const Duration(seconds: 15));
    final raw = await utf8.decoder.bind(response).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw CaveAuthException(
        response.statusCode == 401 || response.statusCode == 403
            ? 'sign_in_required'
            : 'exchange_failed',
      );
    }
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<NativeLaunch> beginMobile(Uri redirectUri) async {
    await cancelSignIn();
    final generation = _generation;
    if (redirectUri.scheme != 'https' ||
        redirectUri.hasFragment ||
        redirectUri.hasQuery) {
      throw const CaveAuthException('claimed_https_callback_required');
    }
    final state = _nonce(), verifier = _nonce();
    final launch = await _post(accountsOrigin.resolve('/api/broker/launch'), {
      'clientId': clientId,
      'redirectUri': redirectUri.toString(),
      'state': state,
      'challenge': _challenge(verifier),
    });
    final authorize = accountsOrigin
        .resolve('/authorize')
        .replace(queryParameters: {'launch': launch['launchId'] as String});
    if (!await openBrowser(authorize)) {
      throw const CaveAuthException('browser_unavailable');
    }
    return NativeLaunch(
      generation: generation,
      state: state,
      verifier: verifier,
      redirectUri: redirectUri,
      authorizeUri: authorize,
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 5)),
    );
  }

  Future<CloudSession> completeMobile(NativeLaunch launch, Uri callback) async {
    if (launch.generation != _generation ||
        !launch.expiresAt.isAfter(DateTime.now().toUtc()) ||
        callback.origin != launch.redirectUri.origin ||
        callback.path != launch.redirectUri.path) {
      throw const CaveAuthException('invalid_state');
    }
    return completeNative(
      code: callback.queryParameters['code'] ?? '',
      state: callback.queryParameters['state'] ?? '',
      expectedState: launch.state,
      verifier: launch.verifier,
      redirectUri: launch.redirectUri,
      flowGeneration: launch.generation,
    );
  }

  Future<CloudSession> signInDesktop({String language = 'en'}) async {
    await cancelSignIn();
    final generation = _generation;
    final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
          shared: false,
        ),
        state = _nonce(),
        verifier = _nonce();
    if (generation != _generation) {
      await server.close(force: true);
      throw const CaveAuthException('sign_in_cancelled');
    }
    _callbackServer = server;
    final result = Completer<String>();
    _callbackResult = result;
    result.future.ignore();
    final redirect = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
      path: '/cave/callback',
    );
    try {
      final launch = await _post(accountsOrigin.resolve('/api/broker/launch'), {
        'clientId': clientId,
        'redirectUri': redirect.toString(),
        'state': state,
        'challenge': _challenge(verifier),
      });
      final authorize = accountsOrigin
          .resolve('/authorize')
          .replace(queryParameters: {'launch': launch['launchId'] as String});
      if (!await openBrowser(authorize)) {
        throw const CaveAuthException('browser_unavailable');
      }
      final subscription = server.listen((request) async {
        if (request.method != 'GET' || request.uri.path != '/cave/callback') {
          request.response.statusCode = 404;
          await request.response.close();
          return;
        }
        final code = request.uri.queryParameters['code'],
            receivedState = request.uri.queryParameters['state'];
        if (receivedState != state ||
            code == null ||
            !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(code)) {
          request.response.statusCode = 400;
          await request.response.close();
          return;
        }
        request.response.headers.set('Cache-Control', 'no-store');
        request.response.headers.set('Referrer-Policy', 'no-referrer');
        request.response.headers.contentType = ContentType.html;
        request.response.write(
          language == 'ar'
              ? '<meta charset="utf-8"><p dir="rtl">تم استلام التفويض. ارجع إلى التطبيق لإكمال الدخول.</p>'
              : '<meta charset="utf-8"><p>Authorization received. Return to the application to finish sign-in.</p>',
        );
        await request.response.close();
        if (!result.isCompleted) result.complete(code);
      });
      try {
        final code = await result.future.timeout(const Duration(minutes: 5));
        return await completeNative(
          code: code,
          state: state,
          expectedState: state,
          verifier: verifier,
          redirectUri: redirect,
          flowGeneration: generation,
        );
      } finally {
        await subscription.cancel();
      }
    } on TimeoutException {
      throw const CaveAuthException('sign_in_expired');
    } finally {
      if (identical(_callbackServer, server)) {
        _callbackServer = null;
        _callbackResult = null;
      }
      await server.close(force: true);
    }
  }

  // Mobile hosts use claimed HTTPS app links and an in-memory verifier/state.
  Future<CloudSession> completeNative({
    required String code,
    required String state,
    required String expectedState,
    required String verifier,
    required Uri redirectUri,
    int? flowGeneration,
  }) async {
    final generation = flowGeneration ?? _generation;
    if (generation != _generation) {
      throw const CaveAuthException('sign_in_cancelled');
    }
    if (state != expectedState ||
        !RegExp(r'^[A-Za-z0-9._~-]{43,128}$').hasMatch(verifier)) {
      throw const CaveAuthException('invalid_state');
    }
    final grant = await _post(productExchange, {
      'clientId': clientId,
      'code': code,
      'verifier': verifier,
      'redirectUri': redirectUri.toString(),
    });
    final localPort =
        productProjectId == 'demo-restaurants-unconfigured' ? 9122 : 9123;
    final endpoint =
        localOnly
            ? Uri.parse(
              'http://127.0.0.1:$localPort/disabled.invalid/v1/accounts:signInWithCustomToken?key=$firebaseApiKey',
            )
            : Uri.https(
              'disabled.invalid',
              '/v1/accounts:signInWithCustomToken',
              {'key': firebaseApiKey},
            );
    final token = await _post(endpoint, {
      'token': grant['customToken'],
      'returnSecureToken': true,
    });
    // Custom-token REST responses need not contain localId. Resolve identity through Auth lookup.
    final lookupEndpoint =
        localOnly
            ? Uri.parse(
              'http://127.0.0.1:$localPort/disabled.invalid/v1/accounts:lookup?key=$firebaseApiKey',
            )
            : Uri.https('disabled.invalid', '/v1/accounts:lookup', {
              'key': firebaseApiKey,
            });
    final identity = await _post(lookupEndpoint, {'idToken': token['idToken']});
    final users = identity['users'] as List?;
    final uid =
        users?.isNotEmpty == true ? (users!.first as Map)['localId'] : null;
    if (uid != grant['productUid']) {
      throw const CaveAuthException('identity_mismatch');
    }
    final previous = await restore();
    if (previous != null && previous.productUid != uid) {
      if (beforeAccountSwitch == null) {
        throw const CaveAuthException('account_switch_requires_review');
      }
      await beforeAccountSwitch!(previous.productUid, uid as String);
    }
    final session = CloudSession(
      productUid: uid as String,
      idToken: token['idToken'] as String,
      refreshToken: token['refreshToken'] as String,
      projectId: productProjectId,
      email: (users!.first as Map)['email'] as String?,
      expiresAt: DateTime.now().toUtc().add(
        Duration(seconds: int.parse(token['expiresIn'].toString())),
      ),
    );
    await _persist(session, generation);
    return session;
  }

  Future<CloudSession?> restore() async {
    final raw = await vault.read(_key);
    if (raw == null) return null;
    final s = CloudSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    if (s.projectId != productProjectId) {
      throw const CaveAuthException('identity_mismatch');
    }
    return s;
  }

  Future<CloudSession> renew() {
    final pending = _refreshing;
    if (pending != null) return pending;
    final future = _renew();
    _refreshing = future;
    return future.whenComplete(() => _refreshing = null);
  }

  Future<CloudSession> _renew() async {
    final generation = _generation;
    final old = await restore();
    if (old == null) throw const CaveAuthException('sign_in_required');
    final localPort =
        productProjectId == 'demo-restaurants-unconfigured' ? 9122 : 9123;
    final endpoint =
        localOnly
            ? Uri.parse(
              'http://127.0.0.1:$localPort/disabled.invalid/v1/token?key=$firebaseApiKey',
            )
            : Uri.https('disabled.invalid', '/v1/token', {
              'key': firebaseApiKey,
            });
    final request = await _http
        .postUrl(endpoint)
        .timeout(const Duration(seconds: 10));
    request.followRedirects = false;
    request.headers.contentType = ContentType(
      'application',
      'x-www-form-urlencoded',
    );
    request.write(
      Uri(
        queryParameters: {
          'grant_type': 'refresh_token',
          'refresh_token': old.refreshToken,
        },
      ).query,
    );
    final response = await request.close().timeout(const Duration(seconds: 15)),
        raw = await utf8.decoder.bind(response).join();
    if (response.statusCode != 200) {
      throw const CaveAuthException('sign_in_required');
    }
    final d = jsonDecode(raw) as Map<String, dynamic>;
    if (d['user_id'] != old.productUid) {
      throw const CaveAuthException('identity_mismatch');
    }
    final next = CloudSession(
      productUid: old.productUid,
      idToken: d['id_token'] as String,
      refreshToken: d['refresh_token'] as String,
      projectId: productProjectId,
      email: old.email,
      expiresAt: DateTime.now().toUtc().add(
        Duration(seconds: int.parse(d['expires_in'].toString())),
      ),
    );
    await _persist(next, generation);
    return next;
  }

  Future<void> cancelSignIn() async {
    _generation++;
    _notifySessionChange();
    final result = _callbackResult;
    if (result != null && !result.isCompleted) {
      result.completeError(const CaveAuthException('sign_in_cancelled'));
    }
    await _callbackServer?.close(force: true);
  }

  Future<DateTime> admissionLease(CloudSession session) async {
    if (session.projectId != productProjectId) {
      throw const CaveAuthException('identity_mismatch');
    }
    final result = await _post(
      productExchange.resolve('session'),
      {},
      idToken: session.idToken,
    );
    if (result['productUid'] != session.productUid ||
        result['projectId'] != productProjectId ||
        result['expiresAt'] is! int) {
      throw const CaveAuthException('identity_mismatch');
    }
    final milliseconds = result['expiresAt'] as int;
    final now = DateTime.now().toUtc();
    if (milliseconds <= now.millisecondsSinceEpoch ||
        milliseconds >
            now
                .add(const Duration(hours: 1, minutes: 1))
                .millisecondsSinceEpoch) {
      throw const CaveAuthException('sign_in_required');
    }
    final expires = DateTime.fromMillisecondsSinceEpoch(
      milliseconds,
      isUtc: true,
    );
    if (!expires.isAfter(DateTime.now().toUtc()) ||
        expires.isAfter(
          DateTime.now().toUtc().add(const Duration(hours: 1, minutes: 1)),
        )) {
      throw const CaveAuthException('sign_in_required');
    }
    return expires;
  }

  Future<void> signOut() async {
    // Enqueue the local deletion before yielding to cancellation/network work. Newer sign-ins
    // queue after it; no late logout completion may delete their credentials.
    final cancellation = cancelSignIn();
    CloudSession? previous;
    final clearing = _vaultWrites.then((_) async {
      try {
        previous = await restore();
      } catch (_) {
        /* Corrupt local state is still cleared. */
      }
      await vault.delete(_key);
      _notifySessionChange();
    });
    _vaultWrites = clearing.catchError((Object _) {});
    await cancellation;
    await clearing;
    if (previous != null) {
      try {
        await _post(
          productExchange.resolve('logout'),
          {},
          idToken: previous!.idToken,
        ).timeout(const Duration(seconds: 3));
      } catch (_) {
        /* Local logout already completed; remote lease remains bounded. */
      }
    }
  } // Never clears business DB/staff sessions.

  /// Drop only a cancelled attempt's own session, without cancelling or erasing a newer attempt.
  Future<void> discardSession(CloudSession session) async {
    final operation = _vaultWrites.then((_) async {
      final current = await restore();
      if (current?.idToken == session.idToken &&
          current?.productUid == session.productUid) {
        _notifySessionChange();
        await vault.delete(_key);
        _notifySessionChange();
      }
    });
    _vaultWrites = operation.catchError((Object _) {});
    await operation;
  }

  void dispose() {
    unawaited(cancelSignIn());
    _http.close(force: true);
  }
}
