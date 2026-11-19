import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'cloud_accounts_session_provider.dart';
import 'cloud_native_profile.dart';
import 'cloud_native_callback.dart';
import 'cloud_status_http_transport.dart';

/// Accounts' separate native PKCE source contract. No production registration or
/// activation is implied. HTTP client and system browser opener are caller-owned.
class NativeCloudAccountsBroker
    implements CloudAccountsBroker, CloudAccountsCancelableBroker {
  NativeCloudAccountsBroker({
    required this.product,
    required this.httpClient,
    required this.openSystemBrowser,
    Uri? trustedAccountsOrigin,
    String? trustedAudience,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now,
       issuerOrigin = trustedAccountsOrigin ?? accountsOrigin,
       cloudAudience = trustedAudience ?? audience {
    if (!CloudBackendTarget.validOrigin(issuerOrigin.toString()) ||
        !CloudBackendTarget.validOrigin(cloudAudience) ||
        !{'pos', 'restaurants'}.contains(product)) {
      throw ArgumentError('Unsupported native product');
    }
  }
  final String product;
  final Uri issuerOrigin;
  final String cloudAudience;
  final http.Client httpClient;
  final Future<bool> Function(Uri) openSystemBrowser;
  final DateTime Function() now;
  String get clientId => 'cave-$product-native';
  static final accountsOrigin = Uri.parse('https://accounts.cave.technology');
  static const audience = 'https://cloud.cave.technology';
  CloudNativeCallback? _callback;
  bool _busy = false;
  int _generation = 0;
  @override
  void cancelConnect() {
    unawaited(cancel());
  }

  Future<void> cancel() async {
    _generation++;
    await _callback?.cancel();
  }

  @override
  Future<CloudAccountsGrant> connect() async {
    if (_busy) throw const CloudStatusUnavailable();
    _busy = true;
    final generation = ++_generation;
    CloudNativeCallback? receiver;
    String? rejectedToken;
    try {
      receiver = await CloudNativeCallback.start(
        timeout: const Duration(seconds: 90),
      );
      _callback = receiver;
      if (generation != _generation) throw const CloudStatusUnavailable();
      final launch = await _post('session-launch-v1', {
        'clientId': clientId,
        'redirectUri': receiver.redirectUri.toString(),
        'state': receiver.state,
        'challenge': receiver.challenge,
      });
      _shape(launch, 'authorizeUrl,launchId');
      final id = launch['launchId'];
      if (id is! String || !_opaque(id)) throw const CloudStatusUnavailable();
      final expected = issuerOrigin
          .resolve('/authorize/native-cloud')
          .replace(queryParameters: {'launch': id});
      if (launch['authorizeUrl'] != expected.toString() ||
          generation != _generation) {
        throw const CloudStatusUnavailable();
      }
      if (!await openSystemBrowser(
            expected,
          ).timeout(const Duration(seconds: 10)) ||
          generation != _generation) {
        throw const CloudStatusUnavailable();
      }
      final code = await receiver.result;
      if (generation != _generation) throw const CloudStatusUnavailable();
      final lease = await _post('session-redeem-v1', {
        'clientId': clientId,
        'code': code.code,
        'verifier': receiver.verifier,
        'redirectUri': receiver.redirectUri.toString(),
      });
      final receivedToken = lease['token'];
      if (receivedToken is String && _opaque(receivedToken)) {
        rejectedToken = receivedToken;
      }
      _shape(
        lease,
        'audience,clientId,expiresAt,issuedAt,issuer,product,token',
      );
      final token = lease['token'],
          issued = lease['issuedAt'],
          expires = lease['expiresAt'];
      final stamp = now().millisecondsSinceEpoch;
      if (token is! String ||
          !_opaque(token) ||
          lease['issuer'] != issuerOrigin.origin ||
          lease['audience'] != cloudAudience ||
          lease['clientId'] != clientId ||
          lease['product'] != product ||
          issued is! int ||
          expires is! int ||
          issued < 0 ||
          issued > stamp ||
          expires <= stamp ||
          expires <= issued ||
          expires - issued > 3600000) {
        throw const CloudStatusUnavailable();
      }
      final grant = CloudAccountsGrant(
        token: token,
        issuer: issuerOrigin.origin,
        audience: cloudAudience,
        clientId: clientId,
        expiresAt: DateTime.fromMillisecondsSinceEpoch(expires),
      );
      if (generation != _generation) {
        throw const CloudStatusUnavailable();
      }
      rejectedToken = null;
      return grant;
    } catch (_) {
      throw const CloudStatusUnavailable();
    } finally {
      if (rejectedToken != null) {
        try {
          await _post('session-revoke-v1', {
            'clientId': clientId,
            'token': rejectedToken,
          });
        } catch (_) {}
      }
      await receiver?.dispose();
      if (identical(_callback, receiver)) _callback = null;
      _busy = false;
    }
  }

  @override
  Future<void> revoke(CloudAccountsGrant grant) async {
    if (grant.issuer != issuerOrigin.origin ||
        grant.audience != cloudAudience ||
        grant.clientId != clientId ||
        !_opaque(grant.token)) {
      throw const CloudStatusUnavailable();
    }
    final result = await _post('session-revoke-v1', {
      'clientId': clientId,
      'token': grant.token,
    });
    _shape(result, 'revoked');
    if (result['revoked'] != true) throw const CloudStatusUnavailable();
  }

  bool _opaque(String value) => RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(value);
  void _shape(Map<String, dynamic> value, String keys) {
    if ((value.keys.toList()..sort()).join(',') != keys) {
      throw const CloudStatusUnavailable();
    }
  }

  Future<Map<String, dynamic>> _post(
    String operation,
    Map<String, Object?> body,
  ) async {
    final abort = Completer<void>();
    Future<Map<String, dynamic>> perform() async {
      final request =
          http.AbortableRequest(
              'POST',
              issuerOrigin.resolve('/api/native/cloud/$operation'),
              abortTrigger: abort.future,
            )
            ..followRedirects = false
            ..maxRedirects = 0
            ..headers.addAll({
              'content-type': 'application/json',
              'accept': 'application/json',
            })
            ..body = jsonEncode(body);
      final response = await httpClient.send(request);
      final headers = <String, String>{};
      for (final entry in response.headers.entries) {
        final k = entry.key.toLowerCase();
        if (headers.containsKey(k)) throw const CloudStatusUnavailable();
        headers[k] = entry.value;
      }
      if (response.statusCode != 200 ||
          headers['content-type']?.split(';').first.trim().toLowerCase() !=
              'application/json' ||
          !(headers['cache-control']
                  ?.split(',')
                  .any((v) => v.trim().toLowerCase() == 'no-store') ??
              false) ||
          (response.contentLength ?? 0) > 8192) {
        throw const CloudStatusUnavailable();
      }
      final bytes = <int>[];
      await for (final chunk in response.stream) {
        if (bytes.length + chunk.length > 8192) {
          throw const CloudStatusUnavailable();
        }
        bytes.addAll(chunk);
      }
      final parsed = jsonDecode(utf8.decode(bytes, allowMalformed: false));
      if (parsed is! Map<String, dynamic>) throw const CloudStatusUnavailable();
      return parsed;
    }

    try {
      return await perform().timeout(const Duration(seconds: 8));
    } catch (_) {
      throw const CloudStatusUnavailable();
    } finally {
      if (!abort.isCompleted) abort.complete();
    }
  }
}
