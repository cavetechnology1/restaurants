/// Cave Cloud online commercial status. Display-only: never an offline license.
/// No production transport is configured by this module.
class CloudProductBinding {
  CloudProductBinding({
    required this.subscription,
    required this.organization,
    required this.product,
    required this.instance,
  }) {
    if (![
      subscription,
      organization,
      product,
      instance,
    ].every((s) => RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(s))) {
      throw ArgumentError('Invalid Cloud binding');
    }
  }
  final String subscription, organization, product, instance;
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
  ) : features = List.unmodifiable(features);
  final String reason;
  final List<String> features;
  final int revision;
  final DateTime evaluatedAt;
  final DateTime? paidUntil;
  // Deliberately no hasFeature/unlock/license conversion API.
  bool get offlineCoreAvailable => true;

  static CloudCommercialStatus parse(
    Map<String, Object?> value,
    CloudProductBinding binding,
    DateTime now,
  ) {
    final data = Map<String, Object?>.of(value);
    const keys = {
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
    final revision = data['revision'], at = data['evaluatedAt'];
    final until = data['paidUntil'], features = data['features'];
    final reason = data['reason'];
    bool safeInt(Object? n) => n is int && n >= 0 && n <= 8640000000000000;
    if (data.length != keys.length ||
        !keys.every(data.containsKey) ||
        data['schemaVersion'] != 1 ||
        data['proof'] != 'unsigned-online-snapshot' ||
        data['product'] != binding.product ||
        data['organization'] != binding.organization ||
        data['instance'] != binding.instance ||
        data['offlineCore'] != true ||
        !safeInt(revision) ||
        !safeInt(at) ||
        (until != null && !safeInt(until)) ||
        !{'pending', 'active', 'expired', 'canceled'}.contains(reason) ||
        features is! List ||
        features.length > 256 ||
        features.any(
          (v) => v is! String || !RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(v),
        ) ||
        features.toSet().length != features.length) {
      throw const FormatException('Invalid Cloud commercial status');
    }
    final checked = DateTime.fromMillisecondsSinceEpoch(at as int, isUtc: true);
    final expiry =
        until == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(until as int, isUtc: true);
    if (checked.isAfter(now) ||
        now.difference(checked) > const Duration(minutes: 5) ||
        (reason != 'active' && features.isNotEmpty) ||
        (reason == 'active' && (expiry == null || !expiry.isAfter(now)))) {
      throw const FormatException('Stale Cloud commercial status');
    }
    return CloudCommercialStatus._(
      reason as String,
      features.cast<String>(),
      revision as int,
      checked,
      expiry,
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
