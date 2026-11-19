/// Cave Cloud online commercial status. Display-only: never an offline license.
/// No production transport is configured by this module.
class CloudProductBinding {
  CloudProductBinding({
    required this.subscription,
    required this.organization,
    required this.product,
    required this.instance,
    this.targetBinding,
  }) {
    if ((targetBinding != null &&
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(targetBinding!)) ||
        ![
          subscription,
          organization,
          product,
          instance,
        ].every((s) => RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(s))) {
      throw ArgumentError('Invalid Cloud binding');
    }
  }
  final String subscription, organization, product, instance;
  final String? targetBinding;
  Map<String, String> toQuery() => Map.unmodifiable({
    'subscription': subscription,
    'organization': organization,
    'product': product,
    'instance': instance,
  });
}

/// Transport must authenticate the current Cave Accounts-backed Cloud session.
/// A local staff ID, email or partner referral is not authorization.
abstract interface class CloudStatusTransport {
  Future<Map<String, Object?>> read(CloudProductBinding binding);
}

class CloudCommercialStatus {
  CloudCommercialStatus._(
    this.reason,
    List<String> features,
    this.revision,
    this.evaluatedAt,
    this.paidUntil,
    this.schemaVersion,
    this.subscription,
    Map<String, int> limits,
  ) : features = List.unmodifiable(features),
      limits = Map.unmodifiable(limits);
  final String reason;
  final List<String> features;
  final Map<String, int> limits;
  final int revision, schemaVersion;
  final String? subscription;
  final DateTime evaluatedAt;
  final DateTime? paidUntil;
  // Display only: no feature-unlock, persistence or license conversion API.
  bool get offlineCoreAvailable => true;
  static CloudCommercialStatus parse(
    Map<String, Object?> value,
    CloudProductBinding binding,
    DateTime now,
  ) {
    final data = Map<String, Object?>.of(value), schema = data['schemaVersion'];
    const legacy = {
      'schemaVersion',
      'product',
      'organization',
      'instance',
      'revision',
      'offlineCore',
      'features',
      'reason',
      'evaluatedAt',
      'paidUntil',
      'proof',
    };
    final keys = schema == 2 ? {...legacy, 'subscription', 'limits'} : legacy;
    final revision = data['revision'],
        at = data['evaluatedAt'],
        until = data['paidUntil'],
        features = data['features'],
        reason = data['reason'];
    bool safeInt(Object? v) => v is int && v >= 0 && v <= 8640000000000000;
    bool id(Object? v) =>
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
    final rawLimits = schema == 2 ? data['limits'] : <String, Object?>{};
    if (data.length != keys.length ||
        !keys.every(data.containsKey) ||
        schema is! int ||
        !{1, 2}.contains(schema) ||
        data['proof'] != 'unsigned-online-snapshot' ||
        data['product'] != binding.product ||
        data['organization'] != binding.organization ||
        data['instance'] != binding.instance ||
        data['offlineCore'] != true ||
        !safeInt(revision) ||
        !safeInt(at) ||
        (until != null && !safeInt(until)) ||
        !(schema == 2
                ? {
                  'pending',
                  'active',
                  'expired',
                  'canceled',
                  'suspended',
                  'held',
                  'refunded',
                  'disputed',
                }
                : {'pending', 'active', 'expired', 'canceled'})
            .contains(reason) ||
        features is! List ||
        features.length > 256 ||
        features.any(
          (v) => v is! String || !RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(v),
        ) ||
        features.toSet().length != features.length ||
        rawLimits is! Map ||
        rawLimits.length > 100 ||
        rawLimits.entries.any(
          (e) =>
              !id(e.key) ||
              e.value is! int ||
              e.value < 0 ||
              e.value > 9007199254740991,
        ) ||
        (schema == 2 &&
            (!id(data['subscription']) ||
                data['subscription'] != binding.subscription))) {
      throw const FormatException('Invalid Cloud commercial status');
    }
    final checked = DateTime.fromMillisecondsSinceEpoch(at as int, isUtc: true),
        expiry =
            until == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(
                  until as int,
                  isUtc: true,
                );
    if (checked.isAfter(now) ||
        now.difference(checked) > const Duration(minutes: 5) ||
        (reason != 'active' && (features.isNotEmpty || rawLimits.isNotEmpty)) ||
        (reason == 'active' && (expiry == null || !expiry.isAfter(now)))) {
      throw const FormatException('Stale Cloud commercial status');
    }
    return CloudCommercialStatus._(
      reason as String,
      features.cast<String>(),
      revision as int,
      checked,
      expiry,
      schema,
      schema == 2 ? data['subscription'] as String : null,
      Map<String, int>.from(rawLimits),
    );
  }
}

/// A short-lived informational query. No persistence, refresh-token storage,
/// automatic enrollment, billing mutation, entitlement grant or offline lock.
class CloudCommercialStatusClient {
  CloudCommercialStatusClient({
    required this.product,
    this.transport,
    this.enabled = false,
    this.timeout = const Duration(seconds: 10),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (timeout <= Duration.zero || timeout > const Duration(seconds: 30)) {
      throw ArgumentError("Invalid Cloud timeout");
    }
  }
  final Duration timeout;
  final String product;
  final CloudStatusTransport? transport;
  final bool enabled;
  final DateTime Function() _clock;
  int _sessionEpoch = 0;
  int _requestSequence = 0;
  // Call on account/signout/installation switch to discard in-flight responses.
  void invalidateSession() => _sessionEpoch++;
  Future<CloudCommercialStatus?> read(CloudProductBinding binding) async {
    if (!enabled) return null;
    if (binding.product != product) throw ArgumentError('Wrong Cloud product');
    final endpoint = transport;
    if (endpoint == null) throw StateError('Cloud transport is not configured');
    final epoch = _sessionEpoch;
    final sequence = ++_requestSequence;
    final response = await endpoint.read(binding).timeout(timeout);
    if (sequence != _requestSequence) {
      throw StateError("Cloud response superseded");
    }
    if (epoch != _sessionEpoch) throw StateError('Cloud session changed');
    return CloudCommercialStatus.parse(response, binding, _clock());
  }
}
