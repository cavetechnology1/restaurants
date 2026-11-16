import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_native_callback.dart';

void main() {
  late CloudNativeCallback callback;
  late HttpClient client;
  setUp(() async {
    callback = await CloudNativeCallback.start();
    client = HttpClient()..connectionTimeout = Duration(seconds: 1);
  });
  tearDown(() async {
    client.close(force: true);
    await callback.dispose();
  });
  final code = 'c' * 43;
  Uri uri({String? state}) => callback.redirectUri.replace(
    queryParameters: {'code': code, 'state': state ?? callback.state},
  );
  Future<int> send(Uri u, {String method = 'GET', String? host}) async {
    final r = await client.openUrl(method, u);
    if (host != null) r.headers.set(HttpHeaders.hostHeader, host);
    final response = await r.close();
    await response.drain<void>();
    return response.statusCode;
  }

  test('only literal IPv4 loopback ephemeral and secure S256 state', () {
    expect(callback.redirectUri.host, '127.0.0.1');
    expect(callback.redirectUri.port, greaterThan(0));
    expect(callback.redirectUri.path, '/auth/cave/callback');
    expect(callback.state, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    expect(callback.verifier, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    expect(callback.state, isNot(callback.verifier));
    expect(
      callback.challenge,
      base64Url
          .encode(sha256.convert(ascii.encode(callback.verifier)).bytes)
          .replaceAll('=', ''),
    );
  });
  test('valid callback once then socket closed; no secret response', () async {
    final target = uri();
    final request = await client.getUrl(target);
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    expect(response.statusCode, 200);
    expect(response.headers.value('cache-control'), 'no-store');
    expect(text, isNot(contains(code)));
    expect(text, isNot(contains(callback.state)));
    expect((await callback.result).code, code);
    await callback.dispose();
    await expectLater(send(target), throwsA(isA<SocketException>()));
  });
  test('invalid state method host path and query do not consume', () async {
    for (final request in [
      () => send(uri(state: 'x' * 43)),
      () => send(uri(), method: 'POST'),
      () => send(uri(), host: 'localhost:${callback.redirectUri.port}'),
      () => send(uri().replace(path: '/wrong')),
      () => send(
        uri().replace(query: 'code=$code&state=${callback.state}&extra=x'),
      ),
      () => send(
        uri().replace(query: 'code=$code&code=$code&state=${callback.state}'),
      ),
      () => send(uri().replace(query: 'code=short&state=${callback.state}')),
    ]) {
      expect(await request(), 400);
    }
    expect(await send(uri()), 200);
    expect((await callback.result).code, code);
  });
  test('cancel rejects result and prevents stale callback', () async {
    final target = uri();
    await callback.cancel();
    await expectLater(
      callback.result,
      throwsA(isA<CloudNativeCallbackFailure>()),
    );
    await expectLater(send(target), throwsA(isA<SocketException>()));
    await callback.cancel();
  });
  test('timeout closes socket and cannot complete later', () async {
    await callback.dispose();
    callback = await CloudNativeCallback.start(
      timeout: Duration(milliseconds: 15),
    );
    final target = uri();
    await expectLater(
      callback.result,
      throwsA(isA<CloudNativeCallbackFailure>()),
    );
    await callback.dispose();
    await expectLater(send(target), throwsA(isA<SocketException>()));
  });
  test('raw fragment is rejected without consuming callback', () async {
    final socket = await Socket.connect('127.0.0.1', callback.redirectUri.port);
    socket.write(
      'GET ${uri().path}?${uri().query}#fragment HTTP/1.1\r\nHost: 127.0.0.1:${callback.redirectUri.port}\r\nConnection: close\r\n\r\n',
    );
    await socket.flush();
    final reply = await utf8.decoder
        .bind(socket)
        .join()
        .timeout(Duration(seconds: 2));
    socket.destroy();
    expect(reply, startsWith('HTTP/1.1 400'));
    expect(await send(uri()), 200);
    expect((await callback.result).code, code);
  });
  test('concurrent replay yields at most one successful response', () async {
    final target = uri();
    Future<int> attempt() async {
      try {
        return await send(target);
      } catch (_) {
        return 0;
      }
    }

    final statuses = await Future.wait([attempt(), attempt()]);
    expect(statuses.where((s) => s == 200), hasLength(1));
    expect((await callback.result).code, code);
  });
  test('invalid timeout rejected', () async {
    await expectLater(
      CloudNativeCallback.start(timeout: Duration.zero),
      throwsArgumentError,
    );
  });
}
