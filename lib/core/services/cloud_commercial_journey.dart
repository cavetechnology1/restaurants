import 'dart:async';
import 'package:uuid/uuid.dart';
import 'cloud_commercial_models.dart';
import 'cloud_commercial_gateway.dart';
import 'cloud_commercial_intent_store.dart';
export 'cloud_commercial_models.dart';
export 'cloud_commercial_gateway.dart' show CloudCommercialGateway;
export 'cloud_commercial_intent_store.dart'
    show CloudCommercialIntent, CloudCommercialIntentStore;

/// Optional online commercial workflow. All snapshots are display-only and all
/// durable inputs are reauthorized by Cloud. Never unlocks or blocks offline POS.
/// Construction is inert; each read/write starts from an explicit UI action.
class CloudCommercialJourney {
  CloudCommercialJourney({
    required this.scope,
    required this.gateway,
    required this.intents,
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 8),
  }) : now = now ?? DateTime.now {
    if (timeout <= Duration.zero || timeout > const Duration(seconds: 30)) {
      throw ArgumentError('Invalid commercial workflow timeout');
    }
    _session = gateway.sessionGeneration;
  }
  final CloudCommercialScope scope;
  final CloudCommercialGateway gateway;
  final CloudCommercialIntentStore intents;
  final DateTime Function() now;
  final Duration timeout;
  String? _session;
  int _generation = 0;
  bool _disposed = false,
      _invalidated = false,
      _busy = false,
      _failed = false,
      _uncertain = false,
      _lastActionConfirmed = false;
  List<CloudCommercialSubscription> _subscriptions = [];
  List<CloudCommercialPayment> _payments = [];
  List<CloudCommercialIntent> _recovery = [];
  List<Map<String, Object?>> _history = [];
  CloudCommercialSubscription? _selectedSubscription;
  CloudCommercialPayment? _selectedPayment;
  CloudCommercialCheckout? _lastCheckout;
  CloudCommercialCursor? _subscriptionNext, _paymentNext, _historyNext;
  String? get sessionGeneration => connected ? _session : null;
  bool get connected {
    if (!_disposed && !_invalidated && gateway.sessionGeneration != _session) {
      cancel();
    }
    return !_disposed &&
        !_invalidated &&
        _session != null &&
        _session!.isNotEmpty;
  }

  bool get busy => connected && _busy;
  bool get failed {
    connected;
    return _failed;
  }

  bool get uncertain {
    connected;
    return _uncertain;
  }

  bool get lastActionConfirmed {
    connected;
    return _lastActionConfirmed;
  }

  bool get canManage => connected && scope.role != 'viewer';
  bool get offlineAvailable => true;
  List<CloudCommercialSubscription> get subscriptions {
    connected;
    return List.unmodifiable(_subscriptions);
  }

  List<CloudCommercialPayment> get payments {
    connected;
    return List.unmodifiable(_payments);
  }

  List<CloudCommercialIntent> get recovery {
    connected;
    return List.unmodifiable(_recovery);
  }

  List<Map<String, Object?>> get history {
    connected;
    return List.unmodifiable(_history);
  }

  CloudCommercialSubscription? get selectedSubscription {
    connected;
    return _selectedSubscription;
  }

  CloudCommercialPayment? get selectedPayment {
    connected;
    return _selectedPayment;
  }

  CloudCommercialCheckout? get lastCheckout {
    connected;
    return _lastCheckout;
  }

  CloudCommercialCursor? get subscriptionNext {
    connected;
    return _subscriptionNext;
  }

  CloudCommercialCursor? get paymentNext {
    connected;
    return _paymentNext;
  }

  CloudCommercialCursor? get historyNext {
    connected;
    return _historyNext;
  }

  void cancel() {
    _generation++;
    _invalidated = true;
    _busy = false;
    _failed = false;
    _uncertain = false;
    _lastActionConfirmed = false;
    _subscriptions = [];
    _payments = [];
    _recovery = [];
    _history = [];
    _selectedSubscription = null;
    _selectedPayment = null;
    _lastCheckout = null;
    _subscriptionNext = null;
    _paymentNext = null;
    _historyNext = null;
  }

  /// End view-owned work without signing out the app-owned workspace.
  /// Late durable prepares remain in the exact journal; known outcomes are not
  /// reinterpreted. Reopening the view requires fresh lists before new writes.
  void interruptPending() {
    if (!connected) return;
    _generation++;
    _busy = false;
    _subscriptions = [];
    _payments = [];
    _history = [];
    _selectedSubscription = null;
    _selectedPayment = null;
    _lastCheckout = null;
    _subscriptionNext = null;
    _paymentNext = null;
    _historyNext = null;
  }

  void dispose() {
    cancel();
    _disposed = true;
  }

  Future<void> _run(Future<void> Function(bool Function()) work) async {
    if (!connected || _busy) return;
    _busy = true;
    _failed = false;
    _uncertain = false;
    _lastActionConfirmed = false;
    final generation = ++_generation;
    var live = true;
    bool current() => live && connected && generation == _generation;
    try {
      await work(current).timeout(timeout);
    } catch (_) {
      if (current()) _failed = true;
    } finally {
      if (current()) _busy = false;
      live = false;
    }
  }

  Future<Map<String, Object?>> _call(
    Map<String, Object?> command,
    bool Function() current,
  ) async {
    if (!current()) throw StateError('Cloud session changed');
    validateCommercialCommand(scope, command);
    final result = await gateway.command(scope, command, isCurrent: current);
    if (!current()) throw StateError('Cloud session changed');
    validateCommercialResult(result, scope, command, now());
    return result;
  }

  Future<void> _loadRecovery(bool Function() current) async {
    final entries = await intents.list(scope);
    if (!current()) return;
    if (entries.any((e) => !e.scope.matches(scope))) commercialBad();
    _recovery = List.of(entries);
  }

  Future<void> _lists(bool Function() current) async {
    final raw = await _call({
      'action': 'subscription.list',
      'revision': null,
      'offset': 0,
    }, current);
    final subscriptions = commercialPage(
      raw,
      scope,
      'subscription.list',
      0,
      (v) => CloudCommercialSubscription.parse(v, scope, now()),
    );
    final paid = await _call({
      'action': 'payment.list',
      'revision': null,
      'offset': 0,
    }, current);
    final payments = commercialPage(
      paid,
      scope,
      'payment.list',
      0,
      (v) => CloudCommercialPayment.parse(v, scope),
    );
    if (!current()) return;
    _subscriptions = subscriptions.items;
    _subscriptionNext = subscriptions.next;
    _payments = payments.items;
    _paymentNext = payments.next;
  }

  Future<void> _subscription(
    String id,
    bool Function() current, {
    bool history = true,
  }) async {
    final value = CloudCommercialSubscription.parse(
      await _call({
        'action': 'subscription.detail',
        'subscription': id,
      }, current),
      scope,
      now(),
    );
    if (!current()) return;
    _selectedSubscription = value;
    if (_selectedPayment?.subscription != id) {
      _selectedPayment = null;
      _lastCheckout = null;
    }
    if (history) {
      final page = await _call({
        'action': 'subscription.history',
        'subscription': id,
        'revision': null,
        'offset': 0,
      }, current);
      if (!current()) return;
      _history =
          (page['events'] as List)
              .map((e) => commercialCopy(Map<String, Object?>.from(e as Map)))
              .toList();
      _historyNext = CloudCommercialCursor.parse(
        page['next'],
        page['revision'] as int,
        0,
        _history.length,
      );
    }
  }

  Future<CloudCommercialPayment> _payment(
    String order,
    bool Function() current,
  ) async {
    final payment = CloudCommercialPayment.parse(
      await _call({'action': 'payment.detail', 'order': order}, current),
      scope,
    );
    if (current()) {
      _selectedPayment = payment;
      _lastCheckout = null;
    }
    return payment;
  }

  Future<void> refresh() => _run((current) async {
    await _loadRecovery(current);
    await _lists(current);
    final sub = _selectedSubscription?.subscription,
        order = _selectedPayment?.order;
    if (sub != null) await _subscription(sub, current);
    if (order != null) await _payment(order, current);
  });
  Future<void> loadMoreSubscriptions() => _run((current) async {
    final next = _subscriptionNext;
    if (next == null) return;
    final page = commercialPage(
      await _call({
        'action': 'subscription.list',
        'revision': next.revision,
        'offset': next.offset,
      }, current),
      scope,
      'subscription.list',
      next.offset,
      (v) => CloudCommercialSubscription.parse(v, scope, now()),
    );
    if (page.items.any(
      (e) => _subscriptions.any((s) => s.subscription == e.subscription),
    )) {
      commercialBad();
    }
    if (current()) {
      _subscriptions = [..._subscriptions, ...page.items];
      _subscriptionNext = page.next;
    }
  });
  Future<void> loadMorePayments() => _run((current) async {
    final next = _paymentNext;
    if (next == null) return;
    final page = commercialPage(
      await _call({
        'action': 'payment.list',
        'revision': next.revision,
        'offset': next.offset,
      }, current),
      scope,
      'payment.list',
      next.offset,
      (v) => CloudCommercialPayment.parse(v, scope),
    );
    if (page.items.any((e) => _payments.any((p) => p.order == e.order))) {
      commercialBad();
    }
    if (current()) {
      _payments = [..._payments, ...page.items];
      _paymentNext = page.next;
    }
  });
  Future<void> loadSubscription(String subscription) => _run((current) async {
    commercialId(subscription);
    await _loadRecovery(current);
    await _subscription(subscription, current);
  });
  Future<void> loadPayment(String order) => _run((current) async {
    commercialId(order);
    await _loadRecovery(current);
    final payment = await _payment(order, current);
    await _subscription(payment.subscription, current);
  });
  Future<void> loadMoreHistory() => _run((current) async {
    final next = _historyNext, sub = _selectedSubscription?.subscription;
    if (next == null || sub == null) return;
    final page = await _call({
      'action': 'subscription.history',
      'subscription': sub,
      'revision': next.revision,
      'offset': next.offset,
    }, current);
    final entries =
        (page['events'] as List)
            .map((e) => commercialCopy(Map<String, Object?>.from(e as Map)))
            .toList();
    if (current()) {
      _history = [..._history, ...entries];
      _historyNext = CloudCommercialCursor.parse(
        page['next'],
        page['revision'] as int,
        next.offset,
        entries.length,
      );
    }
  });
  Map<String, String> _subscriptionTarget(CloudCommercialSubscription sub) => {
    ...scope.toQuery(),
    'subscription': sub.subscription,
  };
  Future<void> _write(
    Map<String, Object?> command,
    Map<String, String> target,
    bool Function() current, {
    CloudCommercialIntent? retry,
  }) async {
    if (!canManage || !current()) throw StateError('Cloud action unavailable');
    final intent = retry ?? await intents.prepare(scope, command, target);
    if (!current()) throw StateError('Cloud session changed');
    if (!intent.scope.matches(scope) ||
        !commercialSame(intent.command, command) ||
        !commercialSame(intent.target, target)) {
      commercialBad();
    }
    await _loadRecovery(current);
    _uncertain = true;
    try {
      final result = await _call(command, current);
      if (!current()) return;
      _lastActionConfirmed = true;
      _uncertain = false;
      if (command['action'] == 'payment.checkout') {
        _lastCheckout = CloudCommercialCheckout.parse(
          result,
          command['order'] as String,
        );
      }
      if (command['action'] == 'payment.prepare' ||
          command['action'] == 'payment.prepareRenewal') {
        _selectedPayment = CloudCommercialPayment.parse(result, scope);
      }
      await intents.resolve(scope, intent);
      if (!current()) return;
      await _loadRecovery(current);
    } catch (_) {
      if (current()) {
        try {
          await _loadRecovery(current);
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> _afterWrite(
    bool Function() current, {
    String? order,
    String? subscription,
    bool keepCheckout = false,
  }) async {
    final checkout = keepCheckout ? _lastCheckout : null;
    if (order != null) await _payment(order, current);
    if (subscription != null) await _subscription(subscription, current);
    await _lists(current);
    if (current() && keepCheckout) _lastCheckout = checkout;
  }

  Future<void> preparePayment({required bool acknowledged}) => _run((
    current,
  ) async {
    if (!acknowledged || !canManage || _selectedSubscription == null) {
      throw StateError('Confirmation required');
    }
    final reviewed = _selectedSubscription!;
    final sub = reviewed.subscription;
    await _subscription(sub, current, history: false);
    if (!commercialSame(
          reviewed.raw['plan'],
          _selectedSubscription!.raw['plan'],
        ) ||
        reviewed.releaseRevision != _selectedSubscription!.releaseRevision ||
        !commercialSame(
          reviewed.raw['capabilities'],
          _selectedSubscription!.raw['capabilities'],
        )) {
      throw StateError('Subscription terms changed');
    }
    final order = const Uuid().v4(),
        command = <String, Object?>{
          'action': 'payment.prepare',
          'subscription': sub,
          'order': order,
          'acknowledged': true,
        };
    await _write(command, {
      ..._subscriptionTarget(_selectedSubscription!),
      'order': order,
    }, current);
    await _afterWrite(current, order: order, subscription: sub);
  });
  Future<void> prepareRenewal({required bool acknowledged}) => _run((
    current,
  ) async {
    if (!acknowledged || !canManage || _selectedPayment == null) {
      throw StateError('Confirmation required');
    }
    final reviewed = _selectedPayment!;
    final old = await _payment(reviewed.order, current);
    if (!old.sameTerms(reviewed)) {
      throw StateError('Payment changed');
    }
    await _subscription(old.subscription, current, history: false);
    if (old.paymentState != 'settled' ||
        _selectedSubscription!.controlState != 'open' ||
        _selectedSubscription!.cancelAt != null) {
      throw StateError('Renewal unavailable');
    }
    final order = const Uuid().v4(),
        command = <String, Object?>{
          'action': 'payment.prepareRenewal',
          'subscription': old.subscription,
          'order': order,
          'previousOrder': old.order,
          'acknowledged': true,
        };
    await _write(command, {
      ..._subscriptionTarget(_selectedSubscription!),
      'order': order,
    }, current);
    await _afterWrite(current, order: order, subscription: old.subscription);
  });
  Future<void> createCheckout({required bool acknowledged}) => _run((
    current,
  ) async {
    if (!acknowledged || !canManage || _selectedPayment == null) {
      throw StateError('Confirmation required');
    }
    final old = _selectedPayment!, payment = await _payment(old.order, current);
    if (!payment.sameTerms(old) || !payment.canCheckout) {
      throw StateError('Payment changed');
    }
    await _write(
      {
        'action': 'payment.checkout',
        'order': payment.order,
        'acknowledged': true,
      },
      payment.target,
      current,
    );
    await _afterWrite(
      current,
      order: payment.order,
      subscription: payment.subscription,
      keepCheckout: true,
    );
  });
  Future<void> checkStatus() => _run((current) async {
    final previous = _selectedPayment;
    if (previous == null) return;
    final result = CloudCommercialPayment.parse(
      await _call({
        'action': 'payment.status',
        'order': previous.order,
      }, current),
      scope,
    );
    if (!result.sameTerms(previous)) commercialBad();
    _selectedPayment = result;
    _lastCheckout = null;
    await _subscription(result.subscription, current);
    await _lists(current);
  });
  Future<void> reconcilePayment() => _run((current) async {
    if (!canManage || _selectedPayment == null) {
      throw StateError('Cloud action unavailable');
    }
    final previous = await _payment(_selectedPayment!.order, current);
    if (!previous.canReconcile) throw StateError('Cloud action unavailable');
    final result = CloudCommercialPayment.parse(
      await _call({
        'action': 'payment.reconcile',
        'order': previous.order,
      }, current),
      scope,
    );
    if (!result.sameTerms(previous)) commercialBad();
    _lastActionConfirmed = true;
    _selectedPayment = result;
    _lastCheckout = null;
    await _subscription(result.subscription, current);
    await _lists(current);
  });
  Future<void> mutateSubscription(
    String operation, {
    required bool acknowledged,
  }) => _run((current) async {
    if (!acknowledged ||
        !canManage ||
        _selectedSubscription == null ||
        !{
          'cancel_now',
          'cancel_at_period_end',
          'keep_active',
        }.contains(operation)) {
      throw StateError('Confirmation required');
    }
    final old = _selectedSubscription!;
    await _subscription(old.subscription, current, history: false);
    if (_selectedSubscription!.revision != old.revision) {
      throw StateError('Subscription changed');
    }
    await _write(
      {
        'action': 'subscription.mutate',
        'subscription': old.subscription,
        'expectedRevision': old.revision,
        'key': const Uuid().v4(),
        'operation': operation,
      },
      _subscriptionTarget(old),
      current,
    );
    await _afterWrite(
      current,
      subscription: old.subscription,
      order: _selectedPayment?.order,
    );
  });
  Future<void> retryIntent(
    CloudCommercialIntent intent, {
    required bool acknowledged,
  }) => _run((current) async {
    if (!acknowledged || !canManage || !scope.matches(intent.scope)) {
      throw StateError('Confirmation required');
    }
    final saved = await intents.list(scope);
    if (!current()) return;
    final matches =
        saved
            .where(
              (e) =>
                  e.id == intent.id &&
                  commercialSame(e.toStorage(), intent.toStorage()),
            )
            .toList();
    if (matches.length != 1) throw StateError('Recovery confirmation changed');
    final entry = matches.single,
        command = entry.command,
        action = command['action'];
    if (action == 'payment.checkout') {
      final payment = await _payment(command['order'] as String, current);
      if (!commercialSame(payment.target, entry.target)) commercialBad();
      if (payment.creation != 'not_started') {
        // Durable provider acceptance is recoverable without another create.
        // Unknown/claimed dispatches are never automatically resent.
        if (payment.canReconcile) {
          final result = CloudCommercialPayment.parse(
            await _call({
              'action': 'payment.reconcile',
              'order': payment.order,
            }, current),
            scope,
          );
          if (!result.sameTerms(payment)) commercialBad();
          _selectedPayment = result;
        }
        _lastActionConfirmed = true;
        await intents.resolve(scope, entry);
        await _loadRecovery(current);
        await _afterWrite(
          current,
          order: payment.order,
          subscription: payment.subscription,
        );
        return;
      }
    } else {
      await _subscription(
        command['subscription'] as String,
        current,
        history: false,
      );
      if (!commercialSame(
        _subscriptionTarget(_selectedSubscription!),
        Map.fromEntries(entry.target.entries.where((e) => e.key != 'order')),
      )) {
        commercialBad();
      }
    }
    await _write(command, entry.target, current, retry: entry);
    await _afterWrite(
      current,
      order: command['order'] as String?,
      subscription: entry.target['subscription'],
      keepCheckout: action == 'payment.checkout',
    );
  });
}
