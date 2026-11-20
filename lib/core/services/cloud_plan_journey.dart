import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'cloud_commercial_status.dart';

Never _bad() => throw const FormatException('Invalid Cloud plan contract');
Map<String, dynamic> _map(Object? v, String keys) {
  if (v is! Map<String, dynamic> ||
      (v.keys.toList()..sort()).join(',') != keys) {
    _bad();
  }
  return v;
}

String _id(Object? v) {
  if (v is! String ||
      !RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(v) ||
      {'__proto__', 'prototype', 'constructor'}.contains(v)) {
    _bad();
  }
  return v;
}

String _text(Object? v) {
  if (v is! String || v.trim().isEmpty || v.length > 120) _bad();
  return v;
}

int _number(Object? v, [int min = 0, int max = 9007199254740991]) {
  if (v is! int || v < min || v > max) _bad();
  return v;
}

const cloudReservedSyncCapability = 'online_sync';

class CloudCatalogPlan {
  CloudCatalogPlan._(
    this.id,
    this.name,
    this.amount,
    this.currency,
    this.exponent,
    this.billing,
    List<String> features,
    Map<String, int> limits,
    Map<String, String> limitUnits,
  ) : features = List.unmodifiable(features),
      limits = Map.unmodifiable(limits),
      limitUnits = Map.unmodifiable(limitUnits);
  final String id, name, currency, billing;
  final int amount, exponent;
  final List<String> features;
  final Map<String, int> limits;
  final Map<String, String> limitUnits;
  bool get syncUnavailable =>
      id == 'sync' || features.contains(cloudReservedSyncCapability);
  // Display only. No feature-unlock or payment API.
}

class CloudPlanCatalog {
  CloudPlanCatalog._(
    this.product,
    this.name,
    this.revision,
    List<CloudCatalogPlan> plans,
  ) : plans = List.unmodifiable(plans);
  final String product, name;
  final int? revision;
  bool get published => revision != null;
  final List<CloudCatalogPlan> plans;
  static CloudPlanCatalog parse(Object? value, CloudProductBinding binding) {
    if (utf8.encode(jsonEncode(value)).length > 300000) _bad();
    _id(binding.organization);
    _id(binding.instance);
    _id(binding.subscription);
    if (value is Map<String, dynamic> && value.containsKey('availability')) {
      final absent = _map(value, 'availability,plans,product,revision');
      if (_id(absent['product']) != binding.product ||
          absent['availability'] != 'not_published' ||
          absent['revision'] != null ||
          absent['plans'] is! List ||
          (absent['plans'] as List).isNotEmpty) {
        _bad();
      }
      return CloudPlanCatalog._(binding.product, binding.product, null, []);
    }
    final r = _map(value, 'capabilities,name,plans,product,revision');
    if (_id(r['product']) != binding.product) _bad();
    final name = _text(r['name']), revision = _number(r['revision'], 1);
    final caps = r['capabilities'], plans = r['plans'];
    if (caps is! List ||
        caps.length > 100 ||
        plans is! List ||
        plans.length > 50) {
      _bad();
    }
    final kinds = <String, String>{}, units = <String, String>{};
    for (final v in caps) {
      final c = _map(v, 'id,kind,unit'), id = _id((v as Map)['id']);
      if (kinds.containsKey(id) ||
          !{'feature', 'quantity'}.contains(c['kind'])) {
        _bad();
      }
      if (c['kind'] == 'feature'
          ? c['unit'] != null
          : _text(c['unit']).isEmpty) {
        _bad();
      }
      kinds[id] = c['kind'] as String;
      if (c['kind'] == 'quantity') units[id] = c['unit'] as String;
    }
    final seen = <String>{}, parsed = <CloudCatalogPlan>[];
    for (final v in plans) {
      final p = _map(v, 'audience,billing,features,id,limits,name,price');
      final id = _id(p['id']);
      if (!seen.add(id)) _bad();
      final a = p['audience'];
      if (a is! Map<String, dynamic>) _bad();
      _map(a, a['kind'] == 'public' ? 'kind' : 'kind,organization');
      if (a['kind'] != 'public' &&
          (a['kind'] != 'organization' ||
              _id(a['organization']) != binding.organization)) {
        _bad();
      }
      final price = _map(p['price'], 'amount,currency,exponent');
      final currency = price['currency'];
      if (currency is! String ||
          !RegExp(r'^[A-Z]{3}$').hasMatch(currency) ||
          !{'monthly', 'yearly', 'one-time'}.contains(p['billing'])) {
        _bad();
      }
      final fs = p['features'], ls = p['limits'];
      if (fs is! List ||
          fs.length > 100 ||
          fs.toSet().length != fs.length ||
          ls is! Map<String, dynamic> ||
          ls.length > 100) {
        _bad();
      }
      final features = <String>[];
      final limits = <String, int>{};
      for (final f in fs) {
        final key = _id(f);
        if (kinds[key] != 'feature') _bad();
        features.add(key);
      }
      for (final e in ls.entries) {
        final key = _id(e.key);
        if (kinds[key] != 'quantity') _bad();
        limits[key] = _number(e.value);
      }
      parsed.add(
        CloudCatalogPlan._(
          id,
          _text(p['name']),
          _number(price['amount']),
          currency,
          _number(price['exponent'], 0, 4),
          p['billing'],
          features,
          limits,
          {for (final key in limits.keys) key: units[key]!},
        ),
      );
    }
    return CloudPlanCatalog._(binding.product, name, revision, parsed);
  }
}

/// Trusted future gateway must check operation.current before dispatch, acquire
/// only current Accounts authority and enforce scope server-side. No HTTP here.
abstract interface class CloudPlanGateway {
  String? get sessionGeneration;
  Future<Object?> plans(
    CloudProductBinding binding,
    CloudPlanOperation operation,
  );
  Future<Object?> requestPending(
    CloudProductBinding binding,
    String plan,
    int revision,
    CloudPlanOperation operation,
  );
}

abstract interface class CloudEnrollmentLifecycleGateway {
  Future<CloudCommercialStatus> enrollmentStatus(
    CloudProductBinding binding,
    CloudPlanOperation operation,
  );
  Future<Object?> cancelPendingEnrollment(
    CloudProductBinding binding,
    String key,
    CloudPlanOperation operation,
  );
}

class CloudPlanOperation {
  CloudPlanOperation._(this._current);
  final bool Function() _current;
  bool get current => _current();
}

class CloudPlanJourney {
  CloudPlanJourney({
    required this.binding,
    this.gateway,
    this.timeout = const Duration(seconds: 8),
  }) {
    if (timeout <= Duration.zero || timeout > const Duration(seconds: 30)) {
      throw ArgumentError('Invalid timeout');
    }
    for (final id in [
      binding.product,
      binding.organization,
      binding.instance,
      binding.subscription,
    ]) {
      _id(id);
    }
    _session = gateway?.sessionGeneration;
  }
  final CloudProductBinding binding;
  final CloudPlanGateway? gateway;
  final Duration timeout;
  String? _session;
  bool _enrollmentAttempted = false;
  int _generation = 0;
  bool _disposed = false,
      _busy = false,
      _pending = false,
      _uncertain = false,
      _failed = false,
      _canceled = false,
      _cancellationUncertain = false;
  CloudPlanCatalog? _catalog;
  CloudCommercialStatus? _commercialStatus;
  CloudCommercialStatus? get commercialStatus {
    _sync();
    return _commercialStatus;
  }

  bool get commerciallyManaged => commercialStatus?.schemaVersion == 2;
  bool get supportsLifecycle => gateway is CloudEnrollmentLifecycleGateway;
  bool get canceled {
    _sync();
    return _canceled;
  }

  bool get cancellationUncertain {
    _sync();
    return _cancellationUncertain;
  }

  bool get canCancelPending =>
      connected &&
      supportsLifecycle &&
      !commerciallyManaged &&
      !_busy &&
      !_canceled &&
      (_pending || _cancellationUncertain);
  bool get offlineAvailable => true;
  void _sync() {
    if (_session != gateway?.sessionGeneration) {
      cancel();
      _session = gateway?.sessionGeneration;
    }
  }

  bool get connected {
    _sync();
    return !_disposed && _session != null && _session!.isNotEmpty;
  }

  bool get busy {
    _sync();
    return _busy;
  }

  bool get pending {
    _sync();
    return _pending;
  }

  bool get enrollmentUncertain {
    _sync();
    return _uncertain;
  }

  bool get failed {
    _sync();
    return _failed;
  }

  CloudPlanCatalog? get catalog {
    _sync();
    return _catalog;
  }

  /// Call synchronously from signout/account-change notifications. Stale futures
  /// cannot restore state even if that notification is missed.
  void cancel() {
    _generation++;
    _busy = false;
    _catalog = null;
    _commercialStatus = null;
    _pending = false;
    _canceled = false;
    _cancellationUncertain = false;
    _uncertain = _enrollmentAttempted;
    _failed = false;
  }

  void dispose() {
    cancel();
    _disposed = true;
  }

  Future<void> load() => _run(null);

  /// Explicit user action only, after choosing a plan from the current catalog.
  /// This requests pending enrollment, not payment or activation.
  Future<void> requestPending(String plan) => _run(plan);
  Future<void> refreshEnrollment() => _lifecycle(false);
  Future<void> cancelPendingEnrollment() => _lifecycle(true);
  Future<void> _lifecycle(bool cancelRequest) async {
    if (!connected ||
        _busy ||
        !supportsLifecycle ||
        (cancelRequest && !canCancelPending)) {
      return;
    }
    final lifecycle = gateway as CloudEnrollmentLifecycleGateway;
    final generation = ++_generation, session = _session;
    var live = true;
    bool current() =>
        live &&
        !_disposed &&
        generation == _generation &&
        session == gateway?.sessionGeneration;
    final operation = CloudPlanOperation._(current);
    _busy = true;
    _failed = false;
    try {
      if (cancelRequest) {
        final result = await lifecycle
            .cancelPendingEnrollment(
              binding,
              'cancel-${sha256.convert(utf8.encode(jsonEncode(binding.toQuery())))}',
              operation,
            )
            .timeout(timeout);
        if (!current()) return;
        final r = _map(
          result,
          'paymentChanged,replayed,revision,state,subscription',
        );
        if (r['subscription'] != binding.subscription ||
            r['state'] != 'canceled' ||
            r['revision'] is! int ||
            r['revision'] != 1 ||
            r['replayed'] is! bool ||
            r['paymentChanged'] != false) {
          _bad();
        }
        _canceled = true;
        _pending = false;
        _uncertain = false;
        _cancellationUncertain = false;
        _enrollmentAttempted = true;
      } else {
        final status = await lifecycle
            .enrollmentStatus(binding, operation)
            .timeout(timeout);
        if (!current()) return;
        if (status.schemaVersion == 1 &&
            (!{'pending', 'canceled'}.contains(status.reason) ||
                status.features.isNotEmpty ||
                status.paidUntil != null)) {
          _bad();
        }
        _commercialStatus = status;
        _pending = status.reason == 'pending';
        _canceled = status.reason == 'canceled';
        _enrollmentAttempted = true;
        _uncertain = false;
        _cancellationUncertain = false;
      }
    } catch (_) {
      if (current()) {
        _failed = true;
        if (cancelRequest) {
          _cancellationUncertain = true;
          _pending = false;
        }
      }
    } finally {
      if (current()) _busy = false;
      live = false;
      _sync();
    }
  }

  Future<void> _run(String? plan) async {
    if (!connected ||
        _busy ||
        (plan != null &&
            (_pending ||
                _uncertain ||
                _canceled ||
                _cancellationUncertain ||
                commerciallyManaged))) {
      return;
    }
    final snapshot = _catalog;
    if (plan != null &&
        (snapshot == null ||
            snapshot.revision == null ||
            !snapshot.plans.any((p) => p.id == plan && !p.syncUnavailable))) {
      throw ArgumentError('Select an available plan');
    }
    final generation = ++_generation, session = _session;
    var live = true;
    bool current() =>
        live &&
        !_disposed &&
        generation == _generation &&
        session == gateway?.sessionGeneration;
    final operation = CloudPlanOperation._(current);
    _busy = true;
    _failed = false;
    if (plan != null) _enrollmentAttempted = true;
    if (plan == null) _catalog = null;
    try {
      final result = await (plan == null
              ? gateway!.plans(binding, operation)
              : gateway!.requestPending(
                binding,
                plan,
                snapshot!.revision!,
                operation,
              ))
          .timeout(timeout);
      if (!current()) return;
      if (plan == null) {
        _catalog = CloudPlanCatalog.parse(result, binding);
      } else {
        final r = _map(result, 'replayed,state,subscription');
        if (r['subscription'] != binding.subscription ||
            r['state'] != 'pending' ||
            r['replayed'] is! bool) {
          _bad();
        }
        _pending = true;
      }
    } catch (_) {
      if (current()) {
        _failed = true;
        if (plan != null) _uncertain = true;
      }
    } finally {
      if (current()) _busy = false;
      live = false;
      _sync();
    }
  }
}
