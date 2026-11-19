import 'dart:async';
import 'package:http/http.dart' as http;
import 'preferences_service.dart';

/// Unmounted retained routing policy. Endpoints, mapping, client creation and
/// preference storage are mandatory caller inputs; the normal ApiRoute facade
/// remains fixed off and never constructs this adapter.
final class LegacyShopsRoute {
  LegacyShopsRoute({
    required Uri proxy,
    required Uri probe,
    required Map<String, String> servicePaths,
    required http.Client Function() clientFactory,
    required PreferencesService preferences,
  }) : _proxy = proxy,
       _probe = probe,
       _paths = Map.unmodifiable(servicePaths),
       _clientFactory = clientFactory,
       _prefs = preferences {
    if (![proxy, probe].every(
      (u) =>
          u.scheme == 'https' &&
          u.host.isNotEmpty &&
          u.userInfo.isEmpty &&
          u.query.isEmpty &&
          u.fragment.isEmpty,
    )) {
      throw ArgumentError('Invalid legacy route origin');
    }
    if (servicePaths.entries.any(
      (e) =>
          !RegExp(r'^[a-z0-9.-]+$').hasMatch(e.key) ||
          !RegExp(r'^/[a-z][a-z0-9_-]*$').hasMatch(e.value),
    )) {
      throw ArgumentError('Invalid legacy service mapping');
    }
  }
  final Uri _proxy, _probe;
  final Map<String, String> _paths;
  final http.Client Function() _clientFactory;
  final PreferencesService _prefs;
  static const _key = 'api_route_via_proxy';
  bool viaProxy = false;
  DateTime? _checkedAt;
  String get proxyHost => _proxy.host;
  Uri route(Uri url) {
    final prefix = viaProxy ? _paths[url.host] : null;
    if (prefix == null) return url;
    return _proxy.replace(
      path: '$prefix${url.path}',
      query: url.hasQuery ? url.query : null,
    );
  }

  String image(String url) {
    final parsed = Uri.tryParse(url);
    return parsed == null ? url : route(parsed).toString();
  }

  Future<void> load() async {
    try {
      viaProxy = await _prefs.getString(_key) == '1';
    } catch (_) {}
  }

  Future<void> checkIfDue({http.Client? client}) async {
    if (_checkedAt != null &&
        DateTime.now().difference(_checkedAt!) < const Duration(minutes: 10)) {
      return;
    }
    await check(client: client);
  }

  Future<bool?> check({http.Client? client}) async {
    final c = client ?? _clientFactory();
    try {
      bool? result;
      if (await _answers(c, _probe, (s) => s != 403)) {
        result = false;
      } else if (await _answers(
        c,
        _proxy.replace(path: '/ping'),
        (s) => s == 200,
      )) {
        result = true;
      }
      if (result == null) return null;
      _checkedAt = DateTime.now();
      if (viaProxy != result) {
        viaProxy = result;
        try {
          await _prefs.setString(_key, result ? '1' : '0');
        } catch (_) {}
      }
      return result;
    } finally {
      if (client == null) c.close();
    }
  }

  Future<bool> _answers(http.Client c, Uri url, bool Function(int) ok) async {
    try {
      return ok(
        (await c.head(url).timeout(const Duration(seconds: 6))).statusCode,
      );
    } catch (_) {
      return false;
    }
  }
}
