import 'dart:async';
import 'dart:convert';
import 'cloud_native_profile.dart';
import 'package:http/http.dart' as http;
import 'cloud_commercial_status.dart';

/// Obtained only by a trusted Cave Accounts session broker for Cloud. Never build
/// this from a local staff ID or reuse a POS/Restaurants/Shops Firebase token.
/// In-memory only; intentionally no serialization or token-bearing toString.
class CloudSessionLease {
  const CloudSessionLease({
    required this.token,
    required this.issuer,
    required this.audience,
    required this.clientId,
    required this.sessionKey,
    required this.expiresAt,
  });
  final String token, issuer, audience, clientId, sessionKey;
  final DateTime expiresAt;
}

abstract interface class CloudSessionProvider {
  /// Unique, never-reused generation key (not a UID). Changes synchronously on
  /// logout, account change, replacement or revocation, including A -> B -> A.
  String? get currentSessionKey;
  Future<CloudSessionLease> lease();
}

class CloudStatusUnavailable implements Exception {
  const CloudStatusUnavailable();
  @override
  String toString() => 'Cloud status unavailable';
}

/// Source transport for CloudApiBoundary POST /v1/entitlement. No default URL,
/// SDK/credential initialization, retries, enrollment, persistence or grants.
/// Production composition must separately qualify the Accounts token/audience/client contract and admission.
/// The injected client must support AbortableRequest. Session replacement drops
/// results at the next check; stalled requests abort at the bounded timeout.
class HttpCloudStatusTransport implements CloudStatusTransport {
  HttpCloudStatusTransport({
    required Uri origin,
    required this.accountsAudience,
    required this.accountsClientId,
    required this.sessions,
    required this.httpClient,
    this.expectedTargetBinding,
    this.trustedAccountsIssuer = 'https://accounts.cave.technology',
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 8),
  }) : origin = origin,
       now = now ?? DateTime.now {
    if (origin.scheme != 'https' ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        origin.hasQuery ||
        origin.hasFragment ||
        (origin.path.isNotEmpty && origin.path != '/') ||
        Uri.tryParse(accountsAudience)?.scheme != 'https' ||
        Uri.tryParse(accountsAudience)?.hasAuthority != true ||
        Uri.tryParse(accountsAudience)?.host.isEmpty != false ||
        Uri.tryParse(accountsAudience)?.origin != accountsAudience ||
        Uri.tryParse(accountsAudience)?.userInfo.isNotEmpty == true ||
        !RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(accountsClientId) ||
        !CloudBackendTarget.validOrigin(trustedAccountsIssuer) ||
        (expectedTargetBinding != null &&
            !CloudNativeProfile.validDigest(expectedTargetBinding!)) ||
        timeout <= Duration.zero ||
        timeout > const Duration(seconds: 10)) {
      throw ArgumentError('Invalid qualified Cloud transport configuration');
    }
  }
  final Uri origin;
  static const accountsIssuer = 'https://accounts.cave.technology';
  final String accountsAudience, accountsClientId, trustedAccountsIssuer;
  final String? expectedTargetBinding;
  final CloudSessionProvider sessions;
  final http.Client httpClient;
  final DateTime Function() now;
  final Duration timeout;
  static const maxResponseBytes = 65536;

  @override
  Future<Map<String, Object?>> read(CloudProductBinding binding) async {
    // An expired operation must not start a request after slow auth resolves.
    if (binding.targetBinding != expectedTargetBinding ||
        !{'pos', 'restaurants'}.contains(binding.product)) {
      throw const CloudStatusUnavailable();
    }
    var live = true;
    final abort = Completer<void>();
    final key = sessions.currentSessionKey;
    final deadline = now().add(timeout);
    bool current() =>
        live &&
        key != null &&
        key.isNotEmpty &&
        sessions.currentSessionKey == key &&
        now().isBefore(deadline);
    Future<Map<String, Object?>> perform() async {
      if (!current()) throw const CloudStatusUnavailable();
      final lease = await sessions.lease();
      bool authorized() =>
          current() &&
          lease.sessionKey == key &&
          lease.issuer == trustedAccountsIssuer &&
          lease.audience == accountsAudience &&
          lease.clientId == accountsClientId &&
          now().isBefore(lease.expiresAt);
      if (!authorized() || !RegExp(r'^[^\s]{1,8192}$').hasMatch(lease.token)) {
        throw const CloudStatusUnavailable();
      }
      final request =
          http.AbortableRequest(
              'POST',
              origin.resolve('/native/${binding.product}/v1/entitlement'),
              abortTrigger: abort.future,
            )
            ..followRedirects = false
            ..maxRedirects = 0
            ..headers.addAll({
              'authorization': 'Bearer ${lease.token}',
              'content-type': 'application/json',
              'accept': 'application/json',
              if (expectedTargetBinding != null)
                'x-cave-cloud-target': expectedTargetBinding!,
            })
            ..body = jsonEncode(binding.toQuery());
      final response = await httpClient.send(request);
      // HTTP field names are case-insensitive; preserve ambiguity rejection.
      final responseHeaders = <String, String>{};
      for (final header in response.headers.entries) {
        final key = header.key.toLowerCase();
        if (responseHeaders.containsKey(key)) {
          throw const CloudStatusUnavailable();
        }
        responseHeaders[key] = header.value;
      }
      if (!authorized() ||
          (expectedTargetBinding != null &&
              responseHeaders['x-cave-cloud-target'] !=
                  expectedTargetBinding) ||
          response.statusCode != 200 ||
          (responseHeaders['content-type'] ?? '')
                  .split(';')
                  .first
                  .trim()
                  .toLowerCase() !=
              'application/json' ||
          responseHeaders['cache-control'] != 'no-store' ||
          (response.contentLength ?? 0) > maxResponseBytes) {
        throw const CloudStatusUnavailable();
      }
      final bytes = <int>[];
      await for (final chunk in response.stream) {
        if (!authorized() || bytes.length + chunk.length > maxResponseBytes) {
          throw const CloudStatusUnavailable();
        }
        bytes.addAll(chunk);
      }
      if (!authorized()) throw const CloudStatusUnavailable();
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw const CloudStatusUnavailable();
      }
      final result = Map<String, Object?>.of(decoded);
      // Validate at transport boundary too; never return unscoped response data.
      CloudCommercialStatus.parse(result, binding, now());
      // Legacy schema 1 remains pending/canceled only on the native route.
      // Explicit commercial schema 2 is a fresh online display projection,
      // never an offline license or a local feature-unlock authority.
      if (result['schemaVersion'] == 1 &&
          (!{'pending', 'canceled'}.contains(result['reason']) ||
              (result['features'] as List).isNotEmpty ||
              result['paidUntil'] != null)) {
        throw const CloudStatusUnavailable();
      }
      return Map.unmodifiable(result);
    }

    try {
      return await perform().timeout(timeout);
    } catch (_) {
      // Never surface credential, network body, actor or provider details.
      throw const CloudStatusUnavailable();
    } finally {
      live = false;
      if (!abort.isCompleted) abort.complete();
    }
  }
}
