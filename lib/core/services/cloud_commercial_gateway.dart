import 'dart:async';
import 'dart:convert';
import 'cloud_native_profile.dart';
import 'package:http/http.dart' as http;
import 'cloud_commercial_models.dart';
import 'cloud_status_http_transport.dart';

abstract interface class CloudCommercialGateway {
  String? get sessionGeneration;
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  });
}

const commercialCommandShapes = {
  'subscription.list': 'action,offset,revision',
  'subscription.detail': 'action,subscription',
  'subscription.history': 'action,offset,revision,subscription',
  'subscription.mutate': 'action,expectedRevision,key,operation,subscription',
  'payment.list': 'action,offset,revision',
  'payment.detail': 'action,order',
  'payment.status': 'action,order',
  'payment.reconcile': 'action,order',
  'payment.prepare': 'acknowledged,action,order,subscription',
  'payment.prepareRenewal':
      'acknowledged,action,order,previousOrder,subscription',
  'payment.checkout': 'acknowledged,action,order',
};
const commercialWriteActions = {
  'subscription.mutate',
  'payment.prepare',
  'payment.prepareRenewal',
  'payment.checkout',
};
void validateCommercialCommand(
  CloudCommercialScope scope,
  Map<String, Object?> command, {
  bool enforceRole = true,
}) {
  final action = command['action'], shape = commercialCommandShapes[action];
  if (shape == null) commercialBad();
  commercialMap(command, shape);
  for (final key in ['subscription', 'order', 'previousOrder', 'key']) {
    if (command.containsKey(key)) commercialId(command[key]);
  }
  if (command.containsKey('acknowledged') && command['acknowledged'] != true) {
    commercialBad();
  }
  if (command.containsKey('expectedRevision')) {
    commercialInt(command['expectedRevision']);
  }
  if (command.containsKey('revision') && command['revision'] != null) {
    commercialInt(
      command['revision'],
      action == 'subscription.history' ? 0 : 1,
    );
  }
  if (command.containsKey('offset')) {
    final offset = commercialInt(command['offset'], 0, 1000);
    if ((offset > 0 && command['revision'] == null) ||
        (action != 'subscription.list' && offset % 25 != 0)) {
      commercialBad();
    }
  }
  if (action == 'subscription.mutate' &&
      !{
        'cancel_now',
        'cancel_at_period_end',
        'keep_active',
      }.contains(command['operation'])) {
    commercialBad();
  }
  if (action == 'payment.prepareRenewal' &&
      command['order'] == command['previousOrder']) {
    commercialBad();
  }
  if (enforceRole &&
      (commercialWriteActions.contains(action) ||
          action == 'payment.reconcile') &&
      scope.role == 'viewer') {
    throw const CloudStatusUnavailable();
  }
}

CloudCommercialPage<T> commercialPage<T>(
  Map<String, Object?> value,
  CloudCommercialScope scope,
  String action,
  int offset,
  T Function(Object?) parse,
) {
  final subscriptions = action == 'subscription.list',
      key = subscriptions ? 'subscriptions' : 'orders',
      coverage = subscriptions ? 'known_enrollments_only' : 'known_orders_only';
  final keys = ['availability', 'coverage', 'next', key, 'revision']..sort();
  final p = commercialMap(value, keys.join(','));
  return _page(p, scope, coverage, key, offset, subscriptions, parse);
}

CloudCommercialPage<T> _page<T>(
  Map<String, Object?> p,
  CloudCommercialScope scope,
  String coverage,
  String key,
  int offset,
  bool variable,
  T Function(Object?) parse,
) {
  if (p['coverage'] != coverage ||
      !{'indexed', 'not_indexed'}.contains(p['availability']) ||
      p[key] is! List ||
      (p[key] as List).length > 25) {
    commercialBad();
  }
  final raw = p[key] as List;
  if (p['availability'] == 'not_indexed') {
    if (raw.isNotEmpty ||
        p['revision'] != null ||
        p['next'] != null ||
        offset != 0) {
      commercialBad();
    }
    return CloudCommercialPage('not_indexed', coverage, [], null, null);
  }
  final revision = commercialInt(p['revision'], 1),
      items = raw.map(parse).toList();
  final ids =
      items
          .map(
            (v) =>
                v is CloudCommercialSubscription
                    ? v.subscription
                    : (v as CloudCommercialPayment).order,
          )
          .toSet();
  if (ids.length != items.length) commercialBad();
  return CloudCommercialPage(
    'indexed',
    coverage,
    items,
    revision,
    CloudCommercialCursor.parse(
      p['next'],
      revision,
      offset,
      items.length,
      variable: variable,
    ),
  );
}

Map<String, Object?> commercialHistory(
  Map<String, Object?> value,
  CloudCommercialScope scope,
  String subscription,
  int offset,
  DateTime now,
) {
  final h = commercialMap(
    value,
    'availability,events,next,organization,revision,subscription',
  );
  if (h['organization'] != scope.organization ||
      h['subscription'] != subscription ||
      !{'indexed', 'legacy_state_only'}.contains(h['availability']) ||
      h['events'] is! List ||
      (h['events'] as List).length > 25) {
    commercialBad();
  }
  final revision = commercialInt(h['revision']);
  Map<String, Object?>? prior;
  var newerAt = now;
  for (final item in h['events'] as List) {
    final e = commercialMap(
      item,
      'actor,at,next,operation,organization,previous,schema,subscription',
    );
    commercialId(e['actor'], actor: true);
    final at = commercialDate(e['at']),
        next = commercialControl(e['next']),
        previous = commercialControl(e['previous']);
    if (e['schema'] is! int ||
        e['schema'] != 1 ||
        e['organization'] != scope.organization ||
        e['subscription'] != subscription ||
        at.isAfter(newerAt) ||
        !{
          'cancel_now',
          'cancel_at_period_end',
          'keep_active',
          'suspend',
          'resume',
        }.contains(e['operation']) ||
        next['revision'] != (previous['revision'] as int) + 1 ||
        (prior != null && !commercialSame(next, prior))) {
      commercialBad();
    }
    if (prior == null && next['revision'] != revision - offset) commercialBad();
    if (previous['state'] == 'canceled') commercialBad();
    final op = e['operation'];
    if (op == 'cancel_now'
        ? (next['state'] != 'canceled' || next['cancelAt'] != null)
        : op == 'cancel_at_period_end'
        ? (previous['state'] != 'open' ||
            previous['cancelAt'] != null ||
            next['state'] != 'open' ||
            next['cancelAt'] == null)
        : op == 'keep_active'
        ? (previous['state'] != 'open' ||
            previous['cancelAt'] == null ||
            next['state'] != 'open' ||
            next['cancelAt'] != null)
        : op == 'suspend'
        ? (previous['state'] != 'open' ||
            next['state'] != 'suspended' ||
            next['cancelAt'] != previous['cancelAt'])
        : (previous['state'] != 'suspended' ||
            next['state'] != 'open' ||
            next['cancelAt'] != previous['cancelAt'])) {
      commercialBad();
    }
    prior = previous;
    newerAt = at;
  }
  if (h['availability'] == 'indexed' &&
      (h['events'] as List).length != (revision - offset).clamp(0, 25)) {
    commercialBad();
  }
  if (h['availability'] == 'legacy_state_only' &&
      ((h['events'] as List).isNotEmpty || h['next'] != null)) {
    commercialBad();
  }
  CloudCommercialCursor.parse(
    h['next'],
    revision,
    offset,
    (h['events'] as List).length,
  );
  return commercialCopy(h);
}

void validateCommercialResult(
  Map<String, Object?> result,
  CloudCommercialScope scope,
  Map<String, Object?> command,
  DateTime now,
) {
  final action = command['action'];
  if (command.containsKey('revision') &&
      command['revision'] != null &&
      result['revision'] != command['revision']) {
    commercialBad();
  }
  if (action == 'subscription.list') {
    commercialPage(
      result,
      scope,
      action as String,
      command['offset'] as int,
      (v) => CloudCommercialSubscription.parse(v, scope, now),
    );
    return;
  }
  if (action == 'payment.list') {
    commercialPage(
      result,
      scope,
      action as String,
      command['offset'] as int,
      (v) => CloudCommercialPayment.parse(v, scope),
    );
    return;
  }
  if (action == 'subscription.detail') {
    if (CloudCommercialSubscription.parse(result, scope, now).subscription !=
        command['subscription']) {
      commercialBad();
    }
    return;
  }
  if (action == 'subscription.history') {
    commercialHistory(
      result,
      scope,
      command['subscription'] as String,
      command['offset'] as int,
      now,
    );
    return;
  }
  if (action == 'subscription.mutate') {
    commercialMap(
      result,
      'control,entitlementActivated,fundsTransferred,organization,replayed,subscription',
    );
    commercialBool(result['replayed']);
    final control = commercialControl(result['control']);
    if (result['organization'] != scope.organization ||
        result['subscription'] != command['subscription'] ||
        result['entitlementActivated'] != false ||
        result['fundsTransferred'] != false ||
        control['revision'] != (command['expectedRevision'] as int) + 1) {
      commercialBad();
    }
    if (command['operation'] == 'cancel_now'
        ? (control['state'] != 'canceled' || control['cancelAt'] != null)
        : command['operation'] == 'cancel_at_period_end'
        ? (control['state'] != 'open' || control['cancelAt'] == null)
        : (control['state'] != 'open' || control['cancelAt'] != null)) {
      commercialBad();
    }
    return;
  }
  if (action == 'payment.checkout') {
    CloudCommercialCheckout.parse(result, command['order'] as String);
    return;
  }
  final payment = CloudCommercialPayment.parse(result, scope);
  if (payment.order != command['order'] ||
      (command.containsKey('subscription') &&
          payment.subscription != command['subscription']) ||
      (action == 'payment.prepare' && payment.previousOrder != null) ||
      (action == 'payment.prepareRenewal' &&
          payment.previousOrder != command['previousOrder'])) {
    commercialBad();
  }
}

/// Native Accounts lease only. No credential defaults, redirects, caller prices,
/// automatic retries or browser identity. Calls remain bounded after caller timeout.
class HttpCloudCommercialGateway implements CloudCommercialGateway {
  HttpCloudCommercialGateway({
    required this.origin,
    required this.accountsAudience,
    required this.accountsClientId,
    required this.sessions,
    required this.httpClient,
    this.expectedTargetBinding,
    this.trustedAccountsIssuer = 'https://accounts.cave.technology',
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 8),
  }) : now = now ?? DateTime.now {
    final audience = Uri.tryParse(accountsAudience);
    if (origin.scheme != 'https' ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        origin.hasQuery ||
        origin.hasFragment ||
        (origin.path.isNotEmpty && origin.path != '/') ||
        audience == null ||
        audience.scheme != 'https' ||
        audience.host.isEmpty ||
        audience.userInfo.isNotEmpty ||
        audience.origin != accountsAudience ||
        !RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(accountsClientId) ||
        !CloudBackendTarget.validOrigin(trustedAccountsIssuer) ||
        (expectedTargetBinding != null &&
            !CloudNativeProfile.validDigest(expectedTargetBinding!)) ||
        timeout <= Duration.zero ||
        timeout > const Duration(seconds: 10)) {
      throw ArgumentError('Invalid Cloud commercial transport configuration');
    }
  }
  final Uri origin;
  final String accountsAudience, accountsClientId, trustedAccountsIssuer;
  final String? expectedTargetBinding;
  final CloudSessionProvider sessions;
  final http.Client httpClient;
  final DateTime Function() now;
  final Duration timeout;
  int _outstanding = 0;
  @override
  String? get sessionGeneration => sessions.currentSessionKey;
  @override
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    if (scope.targetBinding != expectedTargetBinding) {
      throw const CloudStatusUnavailable();
    }
    validateCommercialCommand(scope, command);
    final frozen = commercialCopy(command);
    if (_outstanding >= 4) throw const CloudStatusUnavailable();
    final key = sessions.currentSessionKey,
        deadline = now().add(timeout),
        abort = Completer<void>();
    var live = true;
    bool current() =>
        live &&
        isCurrent() &&
        key != null &&
        key.isNotEmpty &&
        sessions.currentSessionKey == key &&
        now().isBefore(deadline);
    Future<Map<String, Object?>> work() async {
      _outstanding++;
      try {
        if (!current()) throw const CloudStatusUnavailable();
        final lease = await sessions.lease();
        bool authorized() =>
            current() &&
            lease.sessionKey == key &&
            lease.issuer == trustedAccountsIssuer &&
            lease.audience == accountsAudience &&
            lease.clientId == accountsClientId &&
            now().isBefore(lease.expiresAt);
        if (!authorized() ||
            !RegExp(r'^[^\s]{1,8192}$').hasMatch(lease.token)) {
          throw const CloudStatusUnavailable();
        }
        final request =
            http.AbortableRequest(
                'POST',
                origin.resolve('/native/${scope.product}/v1/commands'),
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
              ..body = jsonEncode({...frozen, ...scope.toQuery()});
        if (utf8.encode(request.body).length > 16384) {
          throw const CloudStatusUnavailable();
        }
        final response = await httpClient.send(request),
            headers = <String, String>{};
        for (final e in response.headers.entries) {
          final name = e.key.toLowerCase();
          if (headers.containsKey(name)) throw const CloudStatusUnavailable();
          headers[name] = e.value;
        }
        final limit = frozen['action'] == 'subscription.list' ? 200000 : 300000;
        if (!authorized() ||
            (expectedTargetBinding != null &&
                headers['x-cave-cloud-target'] != expectedTargetBinding) ||
            response.statusCode != 200 ||
            (headers['content-type'] ?? '')
                    .split(';')
                    .first
                    .trim()
                    .toLowerCase() !=
                'application/json' ||
            headers['cache-control'] != 'no-store' ||
            (response.contentLength ?? 0) > limit) {
          throw const CloudStatusUnavailable();
        }
        final bytes = <int>[];
        await for (final chunk in response.stream) {
          if (!authorized() || bytes.length + chunk.length > limit) {
            throw const CloudStatusUnavailable();
          }
          bytes.addAll(chunk);
        }
        if (!authorized()) throw const CloudStatusUnavailable();
        final value = jsonDecode(utf8.decode(bytes));
        if (value is! Map<String, dynamic>) {
          throw const CloudStatusUnavailable();
        }
        final result = Map<String, Object?>.from(value);
        validateCommercialResult(result, scope, frozen, now());
        return commercialCopy(result);
      } finally {
        _outstanding--;
      }
    }

    try {
      return await work().timeout(timeout);
    } catch (_) {
      throw const CloudStatusUnavailable();
    } finally {
      live = false;
      if (!abort.isCompleted) abort.complete();
    }
  }
}
