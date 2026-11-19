import 'dart:async';
import 'dart:convert';
import 'cloud_native_profile.dart';
import 'package:http/http.dart' as http;
import 'cloud_commercial_status.dart';
import 'cloud_plan_journey.dart';
import 'cloud_status_http_transport.dart';

typedef CloudEnrollmentAttempt =
    Future<int> Function(
      CloudProductBinding binding,
      String plan,
      int revision,
      Future<int> Function() loadGeneration,
    );

/// Unwired command gateway. A trusted, separately qualified Cave Accounts broker
/// must supply leases. Enrollment writes only pending records, never payment or
/// entitlement. Timeout can leave a pending write uncertain; never auto-retry.
class HttpCloudPlanGateway
    implements CloudPlanGateway, CloudEnrollmentLifecycleGateway {
  HttpCloudPlanGateway({
    required Uri origin,
    required this.accountsAudience,
    required this.accountsClientId,
    required this.sessions,
    required this.httpClient,
    this.expectedTargetBinding,
    this.trustedAccountsIssuer = 'https://accounts.cave.technology',
    this.prepareEnrollmentAttempt,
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
  final CloudEnrollmentAttempt? prepareEnrollmentAttempt;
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
    _validateBinding(binding);
    if (binding.targetBinding != expectedTargetBinding) {
      throw const CloudStatusUnavailable();
    }
    final result = await _send(binding.product, () => operation.current, {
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
        {
          '__proto__',
          'prototype',
          'constructor',
          'toString',
          'valueOf',
          'hasOwnProperty',
        }.contains(plan) ||
        revision < 1 ||
        revision > 9007199254740991) {
      throw const CloudStatusUnavailable();
    }
    _validateBinding(binding);
    if (binding.targetBinding != expectedTargetBinding) {
      throw const CloudStatusUnavailable();
    }
    final prepare = prepareEnrollmentAttempt;
    if (prepare == null || !operation.current) {
      throw const CloudStatusUnavailable();
    }
    final generation = await prepare(binding, plan, revision, () async {
      final context = await _send(binding.product, () => operation.current, {
        'action': 'catalog.enrollmentContext',
        'organization': binding.organization,
        'product': binding.product,
        'instance': binding.instance,
      });
      if ((context.keys.toList()..sort()).join(',') !=
              'generation,instance,organization,product' ||
          context['organization'] != binding.organization ||
          context['product'] != binding.product ||
          context['instance'] != binding.instance ||
          context['generation'] is! int ||
          (context['generation'] as int) < 0 ||
          (context['generation'] as int) >= 9007199254740991) {
        throw const CloudStatusUnavailable();
      }
      return context['generation'] as int;
    });
    if (!operation.current ||
        generation < 0 ||
        generation >= 9007199254740991) {
      throw const CloudStatusUnavailable();
    }
    final result = await _send(binding.product, () => operation.current, {
      'action': 'catalog.accept',
      'expectedGeneration': generation,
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

  @override
  Future<CloudCommercialStatus> enrollmentStatus(
    CloudProductBinding binding,
    CloudPlanOperation operation,
  ) async {
    _validateBinding(binding);
    if (binding.targetBinding != expectedTargetBinding) {
      throw const CloudStatusUnavailable();
    }
    if (!operation.current) throw const CloudStatusUnavailable();
    final result = await HttpCloudStatusTransport(
      origin: origin,
      expectedTargetBinding: expectedTargetBinding,
      trustedAccountsIssuer: trustedAccountsIssuer,
      accountsAudience: accountsAudience,
      accountsClientId: accountsClientId,
      sessions: sessions,
      httpClient: httpClient,
      now: now,
      timeout: timeout,
    ).read(binding);
    if (!operation.current) throw const CloudStatusUnavailable();
    final status = CloudCommercialStatus.parse(result, binding, now());
    if (status.schemaVersion == 1 &&
        (!{'pending', 'canceled'}.contains(status.reason) ||
            status.features.isNotEmpty ||
            status.paidUntil != null)) {
      throw const CloudStatusUnavailable();
    }
    return status;
  }

  @override
  Future<Object?> cancelPendingEnrollment(
    CloudProductBinding binding,
    String key,
    CloudPlanOperation operation,
  ) async {
    _validateBinding(binding);
    if (binding.targetBinding != expectedTargetBinding) {
      throw const CloudStatusUnavailable();
    }
    if (!_identifier(key)) throw const CloudStatusUnavailable();
    final result = await _send(binding.product, () => operation.current, {
      'action': 'catalog.cancelPending',
      ...binding.toQuery(),
      'expectedRevision': 0,
      'key': key,
    });
    final keys = result.keys.toList()..sort();
    if (keys.join(',') !=
            'paymentChanged,replayed,revision,state,subscription' ||
        result['subscription'] != binding.subscription ||
        result['state'] != 'canceled' ||
        result['revision'] is! int ||
        result['revision'] != 1 ||
        result['replayed'] is! bool ||
        result['paymentChanged'] != false) {
      throw const CloudStatusUnavailable();
    }
    return result;
  }

  static void _validateBinding(CloudProductBinding binding) {
    for (final value in binding.toQuery().values) {
      if (!RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(value) ||
          {
            '__proto__',
            'prototype',
            'constructor',
            'toString',
            'valueOf',
            'hasOwnProperty',
          }.contains(value)) {
        throw const CloudStatusUnavailable();
      }
    }
  }

  /// Discovery is only a membership hint. No index is not an empty account.
  Future<Map<String, Object?>> organizations(
    String product, {
    int? revision,
    int offset = 0,
    required bool Function() isCurrent,
  }) async {
    if (offset < 0 ||
        offset > 75 ||
        offset % 25 != 0 ||
        (offset > 0 && revision == null) ||
        (revision != null && (revision < 0 || revision > 9007199254740991))) {
      throw const CloudStatusUnavailable();
    }
    final r = await _send(product, isCurrent, {
      'action': 'workspace.organizations',
      'product': product,
      'revision': revision,
      'offset': offset,
    });
    bool shape(Map m, String keys) =>
        (m.keys.map((e) => e.toString()).toList()..sort()).join(',') == keys;
    if (!shape(
          r,
          r['availability'] == 'indexed'
              ? 'availability,coverage,next,organizations,revision'
              : 'availability,next,organizations,revision',
        ) ||
        r['organizations'] is! List) {
      throw const CloudStatusUnavailable();
    }
    final rows = r['organizations'] as List;
    if ({'not_indexed', 'repair_needed'}.contains(r['availability'])) {
      if (rows.isNotEmpty || r['revision'] != null || r['next'] != null) {
        throw const CloudStatusUnavailable();
      }
      return r;
    }
    final rev = r['revision'];
    if (r['availability'] != 'indexed' ||
        r['coverage'] != 'known_memberships_only' ||
        rev is! int ||
        rev < 0 ||
        rev > 9007199254740991 ||
        (revision != null && revision != rev) ||
        rows.length > 25) {
      throw const CloudStatusUnavailable();
    }
    final ids = <String>{};
    for (final row in rows) {
      if (row is! Map ||
          !shape(row, 'name,organization,role') ||
          !_identifier(row['organization']) ||
          !ids.add(row['organization'] as String) ||
          row['name'] is! String ||
          (row['name'] as String).isEmpty ||
          (row['name'] as String).length > 160 ||
          !{'owner', 'billing', 'viewer'}.contains(row['role'])) {
        throw const CloudStatusUnavailable();
      }
    }
    final next = r['next'];
    if (next != null &&
        (next is! Map ||
            !shape(next, 'offset,revision') ||
            next['revision'] is! int ||
            next['offset'] is! int ||
            next['revision'] != rev ||
            next['offset'] != offset + 25 ||
            offset >= 75)) {
      throw const CloudStatusUnavailable();
    }
    return r;
  }

  static bool validKnownOrganizations(List<String> ids) =>
      ids.isNotEmpty &&
      ids.length <= 100 &&
      ids.toSet().length == ids.length &&
      ids.every(_identifier);

  Future<void> reconcileOrganizations({
    required String product,
    required List<String> organizations,
    required int? expectedRevision,
    required bool acknowledged,
    required bool Function() isCurrent,
  }) async {
    if (!acknowledged ||
        !validKnownOrganizations(organizations) ||
        (expectedRevision != null &&
            (expectedRevision < 0 || expectedRevision > 9007199254740991))) {
      throw const CloudStatusUnavailable();
    }
    final r = await _send(product, isCurrent, {
      'action': 'workspace.reconcile',
      'product': product,
      'organizations': List<String>.of(organizations),
      'expectedRevision': expectedRevision,
    });
    final keys = r.keys.toList()..sort();
    final revision = r['revision'], changed = r['changed'];
    if (keys.join(',') != 'changed,coverage,revision' ||
        r['coverage'] != 'known_memberships_only' ||
        changed is! bool ||
        revision is! int ||
        revision < 0 ||
        revision > 9007199254740991 ||
        revision !=
            (changed ? (expectedRevision ?? 0) + 1 : expectedRevision)) {
      throw const CloudStatusUnavailable();
    }
  }

  /// Read-only current actor and member role for this exact installation.
  /// Does not replay its creator's binding or establish device possession.
  Future<Map<String, Object?>> installationContext({
    required String product,
    required String organization,
    required String instance,
    required bool Function() isCurrent,
  }) async {
    if (![organization, instance].every(_identifier)) {
      throw const CloudStatusUnavailable();
    }
    final r = await _send(product, isCurrent, {
      'action': 'installation.context',
      'product': product,
      'organization': organization,
      'instance': instance,
    });
    final actor = r['actor'], revision = r['revision'];
    if ((r.keys.toList()..sort()).join(',') !=
            'actor,instance,organization,product,revision,role,state' ||
        r['organization'] != organization ||
        r['product'] != product ||
        r['instance'] != instance ||
        actor is! String ||
        !RegExp(r'^[A-Za-z0-9:_-]{1,128}$').hasMatch(actor) ||
        {
          '__proto__',
          'prototype',
          'constructor',
          'toString',
          'valueOf',
          'hasOwnProperty',
        }.contains(actor) ||
        !{'owner', 'billing', 'viewer'}.contains(r['role']) ||
        !{'unbound', 'bound', 'revoked'}.contains(r['state']) ||
        (r['state'] == 'unbound'
            ? revision != null
            : revision is! int ||
                revision < 1 ||
                revision > 9007199254740991)) {
      throw const CloudStatusUnavailable();
    }
    return Map.unmodifiable(r);
  }

  /// Explicit user-confirmed binding only. The caller retains key across uncertain
  /// outcomes; neither this method nor discovery creates a subscription.
  Future<Map<String, Object?>> bindInstallation({
    required String product,
    required String organization,
    required String instance,
    required String key,
    required bool acknowledged,
    required bool Function() isCurrent,
  }) async {
    if (!acknowledged || ![organization, instance, key].every(_identifier)) {
      throw const CloudStatusUnavailable();
    }
    final r = await _send(product, isCurrent, {
      'action': 'installation.bind',
      'product': product,
      'organization': organization,
      'instance': instance,
      'key': key,
      'acknowledged': true,
    });
    final keys = r.keys.toList()..sort();
    if (keys.join(',') !=
            'actor,instance,organization,product,replayed,state' ||
        r['organization'] != organization ||
        r['product'] != product ||
        r['instance'] != instance ||
        r['actor'] is! String ||
        {
          '__proto__',
          'prototype',
          'constructor',
          'toString',
          'valueOf',
          'hasOwnProperty',
        }.contains(r['actor']) ||
        !RegExp(r'^[A-Za-z0-9:_-]{1,128}$').hasMatch(r['actor'] as String) ||
        r['state'] != 'bound' ||
        r['replayed'] is! bool) {
      throw const CloudStatusUnavailable();
    }
    return r;
  }

  /// Explicit creation of a new organization, never claiming an existing one.
  /// The caller must durably retain the exact key, ID and name before sending.
  Future<Map<String, Object?>> createOrganization({
    required String product,
    required String organization,
    required String name,
    required String key,
    required bool acknowledged,
    required bool Function() isCurrent,
  }) async {
    if (!acknowledged ||
        !_identifier(organization) ||
        !_identifier(key) ||
        name != name.trim() ||
        name.isEmpty ||
        name.length > 160 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) {
      throw const CloudStatusUnavailable();
    }
    final result = await _send(product, isCurrent, {
      'action': 'organization.create',
      'product': product,
      'organization': organization,
      'name': name,
      'key': key,
      'acknowledged': true,
    });
    final keys = result.keys.toList()..sort();
    if (keys.join(',') != 'organization,replayed,role' ||
        result['organization'] != organization ||
        result['role'] != 'owner' ||
        result['replayed'] is! bool) {
      throw const CloudStatusUnavailable();
    }
    return result;
  }

  static bool _identifier(Object? v) =>
      v is String &&
      RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(v) &&
      !{
        '__proto__',
        'prototype',
        'constructor',
        'toString',
        'valueOf',
        'hasOwnProperty',
      }.contains(v);

  Future<Map<String, Object?>> _send(
    String product,
    bool Function() isCurrent,
    Map<String, Object?> body,
  ) async {
    // An expired operation must not start a request after slow auth resolves.
    if (!{'pos', 'restaurants'}.contains(product)) {
      throw const CloudStatusUnavailable();
    }
    var live = true;
    final abort = Completer<void>();
    final key = sessions.currentSessionKey;
    final deadline = now().add(timeout);
    bool current() =>
        live &&
        isCurrent() &&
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
              origin.resolve('/native/$product/v1/commands'),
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
