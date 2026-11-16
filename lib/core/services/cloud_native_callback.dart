import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';

class CloudNativeCallbackResult {
  const CloudNativeCallbackResult(this.code);
  final String code;
  @override
  String toString() => 'Cloud native callback received';
}

class CloudNativeCallbackFailure implements Exception {
  const CloudNativeCallbackFailure();
  @override
  String toString() => 'Cloud native callback unavailable';
}

/// Local callback plumbing only, not an Accounts protocol or registration.
/// Never log state, verifier or callback URI queries. No browser or exchange here.
class CloudNativeCallback {
  CloudNativeCallback._(
    this._server,
    this.state,
    this.verifier,
    Duration timeout,
  ) : _port = _server.port {
    // Mark asynchronous rejection observed even if caller attaches after cancel.
    result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _timer = Timer(timeout, () {
      unawaited(cancel());
    });
    _server.listen(
      (request) {
        unawaited(_handle(request));
      },
      onError: (Object _) {
        unawaited(cancel());
      },
      onDone: () {
        if (!_finished) unawaited(cancel());
      },
    );
  }
  static const callbackPath = '/auth/cave/callback';
  final HttpServer _server;
  final int _port;
  final String state, verifier;
  final _completion = Completer<CloudNativeCallbackResult>();
  late final Timer _timer;
  bool _finished = false;
  Future<void>? _closing;
  Future<CloudNativeCallbackResult> get result => _completion.future;
  Uri get redirectUri => Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: _port,
    path: callbackPath,
  );
  String get challenge => base64Url
      .encode(sha256.convert(ascii.encode(verifier)).bytes)
      .replaceAll('=', '');
  static String _random() => base64Url
      .encode(List<int>.generate(32, (_) => Random.secure().nextInt(256)))
      .replaceAll('=', '');
  static Future<CloudNativeCallback> start({
    Duration timeout = const Duration(minutes: 2),
  }) async {
    if (timeout <= Duration.zero || timeout > const Duration(minutes: 5)) {
      throw ArgumentError('Invalid callback timeout');
    }
    final state = _random(), verifier = _random();
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
      shared: false,
    );
    return CloudNativeCallback._(server, state, verifier, timeout);
  }

  Future<void> _close() =>
      _closing ??=
          (() async {
            _timer.cancel();
            await _server.close(force: true);
          })();
  Future<void> cancel() async {
    if (!_finished) {
      _finished = true;
      _completion.completeError(const CloudNativeCallbackFailure());
    }
    await _close();
  }

  Future<void> dispose() => cancel();
  Future<void> _handle(HttpRequest request) async {
    try {
      final uri = request.uri, hosts = request.headers[HttpHeaders.hostHeader];
      final query = uri.queryParametersAll;
      final valid =
          !_finished &&
          request.method == 'GET' &&
          !uri.hasScheme &&
          !uri.hasAuthority &&
          !uri.hasFragment &&
          uri.path == callbackPath &&
          hosts?.length == 1 &&
          hosts!.single == '127.0.0.1:$_port' &&
          request.contentLength <= 0 &&
          request.headers[HttpHeaders.transferEncodingHeader] == null &&
          query.length == 2 &&
          query.keys.toSet().containsAll({'code', 'state'}) &&
          query.values.every(
            (v) =>
                v.length == 1 &&
                RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(v.single),
          ) &&
          query['state']!.single == state;
      request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      request.response.headers.set('Referrer-Policy', 'no-referrer');
      request.response.headers.set('X-Content-Type-Options', 'nosniff');
      request.response.persistentConnection = false;
      request.response.headers.contentType = ContentType.text;
      if (!valid) {
        request.response.statusCode = 400;
        request.response.write('Invalid callback.');
        await request.response.close().timeout(const Duration(seconds: 1));
        return;
      }
      // Consume before awaiting any IO; concurrent replay cannot win.
      _finished = true;
      _timer.cancel();
      final code = query['code']!.single;
      request.response.statusCode = 200;
      request.response.write('Connection received. You may close this window.');
      try {
        await request.response.close().timeout(const Duration(seconds: 1));
      } finally {
        _completion.complete(CloudNativeCallbackResult(code));
        await _close();
      }
    } catch (_) {
      // Invalid HTTP/query input never consumes a valid future callback.
      try {
        request.response.statusCode = 400;
        await request.response.close().timeout(const Duration(seconds: 1));
      } catch (_) {}
    }
  }
}
