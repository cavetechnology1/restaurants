part of 'legacy_shops_protocol.dart';

/// No boolean admission hook and no default authority. Stored credentials and
/// Accounts leases are evaluated by the retained private algorithm unchanged.
abstract interface class LegacyShopsAuthority {
  Future<String?> token(LegacyShopsProtocol protocol);
  Future<CanonicalAccountProfile?> profile(LegacyShopsProtocol protocol);
  Future<({bool success, String? error})> signIn(
    LegacyShopsProtocol protocol,
    String language,
  );
}

final class StoredLegacyShopsAuthority implements LegacyShopsAuthority {
  const StoredLegacyShopsAuthority();
  @override
  Future<String?> token(LegacyShopsProtocol protocol) async {
    if (protocol._centralAccountsEnabled &&
        protocol._accountsOverride == null) {
      return null;
    }
    return protocol._storedSessionToken();
  }

  @override
  Future<CanonicalAccountProfile?> profile(LegacyShopsProtocol protocol) async {
    if (protocol._accountsOverride == null ||
        protocol._canonicalProfileClient == null) {
      return null;
    }
    return protocol._readCanonicalAccountProfile();
  }

  @override
  Future<({bool success, String? error})> signIn(
    LegacyShopsProtocol protocol,
    String language,
  ) async {
    if (protocol._accountsOverride == null) {
      return (success: false, error: 'central_sign_in_unavailable');
    }
    return protocol._signInStoredAccounts(language: language);
  }
}

final class ClosedLegacyShopsAuthority implements LegacyShopsAuthority {
  const ClosedLegacyShopsAuthority();
  @override
  Future<String?> token(LegacyShopsProtocol protocol) async => null;
  @override
  Future<CanonicalAccountProfile?> profile(
    LegacyShopsProtocol protocol,
  ) async => null;
  @override
  Future<({bool success, String? error})> signIn(
    LegacyShopsProtocol protocol,
    String language,
  ) async => (success: false, error: 'central_sign_in_unavailable');
}

abstract interface class LegacyShopsTransport {
  Future<http.Response> get(Uri url, {Map<String, String>? headers});
  Future<http.Response> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  });
  Future<http.Response> patch(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  });
  Future<http.Response> delete(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  });
  Future<void> verifyClock();
}

final class ClosedLegacyShopsTransport implements LegacyShopsTransport {
  const ClosedLegacyShopsTransport();
  Never _denied() => throw StateError('LEGACY_SHOPS_INTEGRATION_DISABLED');
  @override
  Future<http.Response> get(Uri url, {Map<String, String>? headers}) async =>
      _denied();
  @override
  Future<http.Response> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) async => _denied();
  @override
  Future<http.Response> patch(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) async => _denied();
  @override
  Future<http.Response> delete(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) async => _denied();
  @override
  Future<void> verifyClock() async => _denied();
}

/// Unmounted adapter: caller must provide every I/O policy explicitly. Importing
/// or constructing it performs no request. No production provider constructs it.
final class InjectedLegacyShopsTransport implements LegacyShopsTransport {
  InjectedLegacyShopsTransport({
    required http.Client Function() clientFactory,
    required Uri Function(Uri) route,
    required Future<void> Function() verifyClock,
  }) : _clientFactory = clientFactory,
       _route = route,
       _verifyClock = verifyClock;
  final http.Client Function() _clientFactory;
  final Uri Function(Uri) _route;
  final Future<void> Function() _verifyClock;
  Future<http.Response> _using(
    Future<http.Response> Function(http.Client) action,
  ) async {
    final client = _clientFactory();
    try {
      return await action(client);
    } finally {
      client.close();
    }
  }

  @override
  Future<http.Response> get(Uri url, {Map<String, String>? headers}) =>
      _using((c) => c.get(_route(url), headers: headers));
  @override
  Future<http.Response> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) => _using(
    (c) =>
        c.post(_route(url), headers: headers, body: body, encoding: encoding),
  );
  @override
  Future<http.Response> patch(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) => _using(
    (c) =>
        c.patch(_route(url), headers: headers, body: body, encoding: encoding),
  );
  @override
  Future<http.Response> delete(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) => _using(
    (c) =>
        c.delete(_route(url), headers: headers, body: body, encoding: encoding),
  );
  @override
  Future<void> verifyClock() => _verifyClock();
}
