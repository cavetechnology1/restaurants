import 'dart:async';
import 'dart:math';
import 'cloud_status_http_transport.dart';
import 'cloud_native_profile.dart';

/// Trusted native Accounts broker boundary, not a login protocol implementation.
/// The broker must qualify issuance, audience, callback and remote revocation.
abstract interface class CloudAccountsBroker {
  Future<CloudAccountsGrant> connect();
  Future<void> revoke(CloudAccountsGrant grant);
}

abstract interface class CloudAccountsCancelableBroker {
  void cancelConnect();
}

class CloudAccountsGrant {
  const CloudAccountsGrant({
    required this.token,
    required this.issuer,
    required this.audience,
    required this.clientId,
    required this.expiresAt,
  });
  final String token, issuer, audience, clientId;
  final DateTime expiresAt;
}

/// In-memory only. No Firebase Auth, files, browser tokens, local-staff identities,
/// endpoint defaults or paid rights. Metadata checks are not server verification.
class AccountsCloudSessionProvider implements CloudSessionProvider {
  AccountsCloudSessionProvider({
    required this.broker,
    required this.audience,
    required this.clientId,
    this.trustedIssuer = HttpCloudStatusTransport.accountsIssuer,
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 30),
  }) : now = now ?? DateTime.now {
    final uri = Uri.tryParse(audience);
    if (!CloudBackendTarget.validOrigin(trustedIssuer) ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.origin != audience ||
        !RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(clientId) ||
        timeout <= Duration.zero ||
        timeout > const Duration(minutes: 2)) {
      throw ArgumentError('Invalid qualified Accounts configuration');
    }
  }
  final CloudAccountsBroker broker;
  final String audience, clientId, trustedIssuer;
  final DateTime Function() now;
  final Duration timeout;
  CloudAccountsGrant? _grant;
  String? _key;
  int _generation = 0;
  bool _disposed = false, _connecting = false;
  bool get connecting => _connecting;
  void invalidate() {
    final source = broker;
    if (source is CloudAccountsCancelableBroker) {
      (source as CloudAccountsCancelableBroker).cancelConnect();
    }
    _generation++;
    _grant = null;
    _key = null;
  }

  @override
  String? get currentSessionKey {
    if (_disposed) return null;
    if (_grant != null && !now().isBefore(_grant!.expiresAt)) invalidate();
    return _key;
  }

  bool _valid(CloudAccountsGrant g) =>
      g.issuer == trustedIssuer &&
      g.audience == audience &&
      g.clientId == clientId &&
      now().isBefore(g.expiresAt) &&
      RegExp(r'^[^\s]{1,8192}$').hasMatch(g.token);
  Future<bool> connect() async {
    if (_disposed || _connecting) return false;
    final previous = _grant;
    invalidate();
    final generation = _generation;
    _connecting = true;
    var expired = false;
    Future<void>? cleanup;
    Future<void> revokeRejected(CloudAccountsGrant grant) =>
        cleanup ??=
            (() async {
              try {
                await broker.revoke(grant).timeout(timeout);
              } catch (_) {}
            })();
    final pending = Future<CloudAccountsGrant>.sync(() async {
      if (previous != null) await broker.revoke(previous).timeout(timeout);
      if (expired || _disposed || generation != _generation) {
        throw const CloudStatusUnavailable();
      }
      return broker.connect();
    });
    // Late grants must never be installed; best-effort remote cleanup is broker-owned.
    final observed = pending
        .then((grant) async {
          if (expired || _disposed || generation != _generation) {
            await revokeRejected(grant);
          }
          return grant;
        })
        .whenComplete(() {
          _connecting = false;
        });
    try {
      final grant = await observed.timeout(timeout);
      if (_disposed || generation != _generation || !_valid(grant)) {
        await revokeRejected(grant);
        return false;
      }
      final random = Random.secure();
      _grant = grant;
      _key =
          List.generate(
            32,
            (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join();
      return true;
    } catch (_) {
      return false;
    } finally {
      expired = true;
    }
  }

  @override
  Future<CloudSessionLease> lease() async {
    final key = currentSessionKey, g = _grant;
    if (key == null || g == null || !_valid(g)) {
      throw const CloudStatusUnavailable();
    }
    return CloudSessionLease(
      token: g.token,
      issuer: g.issuer,
      audience: g.audience,
      clientId: g.clientId,
      sessionKey: key,
      expiresAt: g.expiresAt,
    );
  }

  /// Local invalidation is immediate even offline. False means remote revocation
  /// is unconfirmed, never that a remote session was successfully revoked.
  Future<bool> signOut() async {
    final grant = _grant;
    invalidate();
    if (grant == null) return !_connecting;
    try {
      await broker.revoke(grant).timeout(timeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Disposal only clears local authority; caller must explicitly sign out for revoke.
  void dispose() {
    invalidate();
    _disposed = true;
  }
}
