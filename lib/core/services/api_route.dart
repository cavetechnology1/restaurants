export 'legacy_shops_route.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'package:cave_restaurants/core/services/preferences_service.dart';

/// Which way Cave Restaurants reaches the cloud. In some countries Google's
/// addresses (googleapis.com) are blocked or refused; there every request
/// goes through Cave's own proxy (disabled.invalid, the Cloudflare
/// Worker in disabled.invalid/cloudflare/api-proxy), which reaches
/// Google for it. Everywhere else nothing changes.
///
/// The choice is saved, so the app starts on the right route even before
/// it has checked again (and while offline).
class ApiRoute {
  ApiRoute._();

  static Uri _proxy = Uri.parse('https://disabled.invalid');
  static String get proxyHost => _proxy.host;

  /// A local proxy (wrangler dev) in tests.
  @visibleForTesting
  static set proxyForTest(Uri origin) => _proxy = origin;
  static const _kViaProxy = 'api_route_via_proxy';
  static const _recheckEvery = Duration(minutes: 10);

  /// Google's hosts and where each lives on the proxy.
  static const _proxyPaths = <String, String>{};

  static bool _viaProxy = false;
  static DateTime? _checkedAt;

  /// Whether requests currently go through the proxy.
  static bool get viaProxy => _viaProxy;

  @visibleForTesting
  static set viaProxyForTest(bool value) => _viaProxy = value;

  /// [url] as this computer can reach it: unchanged when Google answers
  /// directly (or it isn't a Google address), else its proxy address.
  static Uri route(Uri url) {
    if (!PosProductBoundary.legacyShopsEnabled || !_viaProxy) return url;
    final prefix = _proxyPaths[url.host];
    if (prefix == null) return url;
    return Uri.parse(
      '${_proxy.origin}$prefix${url.path}${url.hasQuery ? '?${url.query}' : ''}',
    );
  }

  /// A picture's address as this computer can load it (Google's saved
  /// address, through the proxy where Google is blocked).
  static String image(String url) {
    final u = Uri.tryParse(url);
    return u == null ? url : route(u).toString();
  }

  /// The route saved last time.
  static Future<void> load([PreferencesService? prefs]) async {
    try {
      _viaProxy =
          await (prefs ?? PreferencesService()).getString(_kViaProxy) == '1';
    } catch (_) {}
  }

  /// Checks again when the last check is older than [_recheckEvery].
  static Future<void> checkIfDue({http.Client? client}) async {
    final at = _checkedAt;
    if (at != null && DateTime.now().difference(at) < _recheckEvery) return;
    await check(client: client);
  }

  /// Which way works now, saved for next time. Google refusing the country
  /// answers 403; a blocked network doesn't answer at all. Returns null
  /// (and keeps the route) when neither way answers - offline.
  static Future<bool?> check({
    http.Client? client,
    PreferencesService? prefs,
  }) async {
    if (!PosProductBoundary.legacyShopsEnabled) return null;
    final c = client ?? http.Client();
    try {
      bool? viaProxy;
      if (await _answers(
        c,
        Uri.https('disabled.invalid', '/'),
        (s) => s != 403,
      )) {
        viaProxy = false;
      } else if (await _answers(
        c,
        _proxy.replace(path: '/ping'),
        (s) => s == 200,
      )) {
        viaProxy = true;
      }
      if (viaProxy == null) return null;
      _checkedAt = DateTime.now();
      if (viaProxy != _viaProxy) {
        debugPrint('[ApiRoute] now ${viaProxy ? 'via proxy' : 'direct'}');
        _viaProxy = viaProxy;
        try {
          await (prefs ?? PreferencesService()).setString(
            _kViaProxy,
            viaProxy ? '1' : '0',
          );
        } catch (_) {}
      }
      return viaProxy;
    } finally {
      if (client == null) c.close();
    }
  }

  static Future<bool> _answers(
    http.Client c,
    Uri url,
    bool Function(int status) ok,
  ) async {
    try {
      final res = await c.head(url).timeout(const Duration(seconds: 6));
      return ok(res.statusCode);
    } catch (_) {
      return false;
    }
  }
}
