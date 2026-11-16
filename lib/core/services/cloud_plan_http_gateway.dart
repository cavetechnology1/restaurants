import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'cloud_commercial_status.dart';
import 'cloud_plan_journey.dart';
import 'cloud_status_http_transport.dart';

/// Unwired command gateway. A trusted, separately qualified Cave Accounts broker
/// must supply leases. Enrollment writes only pending records, never payment or
/// entitlement. Timeout can leave a pending write uncertain; never auto-retry.
class HttpCloudPlanGateway implements CloudPlanGateway {
  HttpCloudPlanGateway({
    required Uri origin,
    required this.accountsAudience,
    required this.accountsClientId,
    required this.sessions,
    required this.httpClient,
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
        timeout <= Duration.zero ||
        timeout > const Duration(seconds: 10)) {
      throw ArgumentError('Invalid qualified Cloud transport configuration');
    }
  }
  final Uri origin;
  static const accountsIssuer = 'https://accounts.cave.technology';
  final String accountsAudience, accountsClientId;
  final CloudSessionProvider sessions;
  final http.Client httpClient;
  final DateTime Function() now;
  final Duration timeout;
  static const maxResponseBytes = 300000;
  @override
  String? get sessionGeneration => sessions.currentSessionKey;
  @override
  Future<Object?> plans(
    CloudProductBinding binding,
    CloudPlanOperation operation,
  ) async {
    final result = await _send(binding, operation, {
      'action': 'catalog.plans',
      'organization': binding.organization,
      'product': binding.product,
    });
    try {
      CloudPlanCatalog.parse(result, binding);
    } catch (_) {
      throw const CloudStatusUnavailable();
    }
    return result;
  }

  @override
  Future<Object?> requestPending(
    CloudProductBinding binding,
    String plan,
    int revision,
    CloudPlanOperation operation,
  ) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(plan) ||
        {'__proto__', 'prototype', 'constructor'}.contains(plan) ||
        revision < 1 ||
        revision > 9007199254740991) {
      throw const CloudStatusUnavailable();
    }
    final result = await _send(binding, operation, {
      'action': 'catalog.accept',
      ...binding.toQuery(),
      'plan': plan,
      'revision': revision,
    });
    if (result.length != 3 ||
        !result.containsKey('subscription') ||
        !result.containsKey('state') ||
        !result.containsKey('replayed') ||
        result['subscription'] != binding.subscription ||
        result['state'] != 'pending' ||
        result['replayed'] is! bool) {
      throw const CloudStatusUnavailable();
    }
    return result;
  }

  Future<Map<String, Object?>> _send(
    CloudProductBinding binding,
    CloudPlanOperation operation,
    Map<String, Object?> body,
  ) async {
    for (final value in binding.toQuery().values) {
      if (!RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(value) ||
          {'__proto__', 'prototype', 'constructor'}.contains(value)) {
        throw const CloudStatusUnavailable();
      }
    }
    // An expired operation must not start a request after slow auth resolves.
    if (!{'pos', 'restaurants'}.contains(binding.product)) {
      throw const CloudStatusUnavailable();
    }
    var live = true;
    final abort = Completer<void>();
    final key = sessions.currentSessionKey;
    final deadline = now().add(timeout);
    bool current() =>
        live &&
        operation.current &&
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
          lease.issuer == accountsIssuer &&
          lease.audience == accountsAudience &&
          lease.clientId == accountsClientId &&
          now().isBefore(lease.expiresAt);
      if (!authorized() || !RegExp(r'^[^\s]{1,8192}$').hasMatch(lease.token)) {
        throw const CloudStatusUnavailable();
      }
      final request =
          http.AbortableRequest(
              'POST',
              origin.resolve('/native/${binding.product}/v1/commands'),
              abortTrigger: abort.future,
            )
            ..followRedirects = false
            ..maxRedirects = 0
            ..headers.addAll({
              'authorization': 'Bearer ${lease.token}',
              'content-type': 'application/json',
              'accept': 'application/json',
            })
            ..body = jsonEncode(body);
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
