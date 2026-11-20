import 'cloud_paid_lease_v3.dart';
import 'cloud_paid_device_store.dart';

enum CloudPaidAccessState {
  disabled,
  unsupported,
  undelivered,
  active,
  expired,
  refreshRequired,
  revoked,
  paused,
  unavailable,
}

/// Presentation only. This value is never accepted by employee mutation APIs.
/// Free capacity remains one; paidTotal is a finite TOTAL, never additive.
class CloudPaidStatus {
  const CloudPaidStatus(
    this.state, {
    this.paidTotal,
    this.revision,
    this.expiresAt,
    this.offlineUntil,
    this.fullOffline = false,
    this.refreshDue = false,
    this.validForMs,
  });
  final CloudPaidAccessState state;
  final int? paidTotal, revision, expiresAt, offlineUntil, validForMs;
  final bool fullOffline, refreshDue;
  int get freeTotal => 1;
  int get effectiveTotal =>
      state == CloudPaidAccessState.active &&
              paidTotal != null &&
              paidTotal! > 1
          ? paidTotal!
          : 1;
}

/// A fresh decision at the employee mutation boundary, not a reusable paid flag.
abstract interface class CloudEmployeeAllowance {
  Future<bool> allowsEmployeeAddition(int currentActiveEmployees);
}

/// App-wide authority. No timers, network, SQLite, native IO or enrollment in a
/// constructor. Default/beta composition uses disabled. Online delivery is
/// explicit; a cached unsigned status can never install an authority.
class CloudPaidAuthority implements CloudEmployeeAllowance {
  CloudPaidAuthority.disabled() : trust = null, store = null, product = null;
  CloudPaidAuthority({
    required CloudPaidTrust this.trust,
    required CloudPaidDeviceStore this.store,
    required String product,
  }) : product = product {
    if (!{'pos', 'restaurants'}.contains(product)) paidContractError();
  }
  final CloudPaidTrust? trust;
  final CloudPaidDeviceStore? store;
  final String? product;
  bool _busy = false;
  int _outstanding = 0;
  bool _closed = false;
  bool _pausedLocally = false;
  bool _revokedLocally = false;
  int _epoch = 0;
  static const _timeout = Duration(seconds: 3);
  Future<T> _bounded<T>(Future<T> Function() operation) {
    _outstanding++;
    return Future<T>.sync(
      operation,
    ).whenComplete(() => _outstanding--).timeout(_timeout);
  }

  bool get enabled => trust != null && !_closed;
  void close() {
    _closed = true;
  }

  @override
  Future<bool> allowsEmployeeAddition(int currentActiveEmployees) async {
    if (currentActiveEmployees < 0 ||
        currentActiveEmployees > 9007199254740991) {
      return false;
    }
    // Permanent free employee allowance: no store, authentication, key or clock IO.
    if (currentActiveEmployees < 1) return true;
    return _allowsPaid((lease) => currentActiveEmployees < lease.cashiers);
  }

  /// A fresh scoped decision for a full offline action. Cached online status
  /// and catalog data are never accepted as authority.
  Future<bool> allowsFullOffline() => _allowsPaid((lease) => lease.fullOffline);

  Future<bool> _allowsPaid(bool Function(CloudPaidLeaseV3) includes) async {
    if (!enabled || _pausedLocally || _busy || _outstanding != 0) return false;
    _busy = true;
    final epoch = _epoch;
    try {
      final record = await _bounded(
        () => store!.readActive(trust!.targetBinding, product!),
      );
      if (record == null ||
          record.scope.targetBinding != trust!.targetBinding ||
          record.scope.product != product) {
        return false;
      }
      final state = _state(record.state);
      if (state['paused'] == true || state['revoked'] == true) return false;
      final lease = await _bounded(
        () => trust!.lease(state['envelope'], record.scope, record.device),
      );
      final anchor = await _bounded(
        () => trust!.anchor(state['timeAnchor'], record.scope, record.device),
      );
      if (anchor.revoked ||
          lease.revision != state['revision'] ||
          anchor.revision != lease.revision ||
          lease.payloadDigest != state['payloadDigest'] ||
          anchor.payloadDigest != lease.payloadDigest ||
          anchor.observedAt > (state['serverAt'] as int) ||
          anchor.observedAt < lease.issuedAt) {
        return false;
      }
      final clock = await _bounded(store!.clock);
      final stamp = _effective(state, clock);
      if (stamp == null ||
          stamp < lease.issuedAt ||
          stamp >= lease.offlineUntil ||
          !includes(lease)) {
        return false;
      }
      final next = {
        ...state,
        'lastContinuousMs': clock.continuousMs,
        'lastEffectiveAt': stamp,
      };
      if (!enabled ||
          _pausedLocally ||
          epoch != _epoch ||
          !await _bounded(
            () => store!.compareAndSwap(record, next, select: false),
          )) {
        return false;
      }
      final after = await _bounded(store!.clock),
          finalStamp = _effective(next, after);
      return enabled &&
          !_pausedLocally &&
          epoch == _epoch &&
          finalStamp != null &&
          finalStamp < lease.offlineUntil;
    } catch (_) {
      return false;
    } finally {
      _busy = false;
    }
  }

  int? _effective(Map<String, Object?> state, CloudPaidClockSample clock) {
    if (clock.boot != state['boot'] ||
        clock.continuousMs < (state['lastContinuousMs'] as int) ||
        clock.continuousMs < (state['anchorContinuousMs'] as int)) {
      return null;
    }
    final effective =
        (state['serverAt'] as int) +
        clock.continuousMs -
        (state['anchorContinuousMs'] as int);
    if (effective < (state['lastEffectiveAt'] as int) ||
        effective > 9007199254740991) {
      return null;
    }
    return effective;
  }

  Map<String, Object?> _state(Object? raw) {
    final p = paidMap(
      raw,
      'anchorContinuousMs,boot,envelope,lastContinuousMs,lastEffectiveAt,paused,payloadDigest,revision,revoked,serverAt,timeAnchor',
    );
    if (p['paused'] is! bool ||
        p['revoked'] is! bool ||
        p['boot'] is! String ||
        !RegExp(r'^[A-Fa-f0-9-]{36}$').hasMatch(p['boot'] as String)) {
      paidContractError();
    }
    for (final key in [
      'anchorContinuousMs',
      'lastContinuousMs',
      'lastEffectiveAt',
      'revision',
      'serverAt',
    ]) {
      paidInt(p[key]);
    }
    paidDigest(p['payloadDigest']);
    if ((p['lastContinuousMs'] as int) < (p['anchorContinuousMs'] as int) ||
        (p['lastEffectiveAt'] as int) < (p['serverAt'] as int)) {
      paidContractError();
    }
    return p;
  }

  /// Installs only a fresh signed delivery bound to the locally captured proof
  /// nonce and a bounded same-boot native roundtrip. State never initializes here:
  /// an explicit prepare/enroll must already have persisted the scoped key.
  Future<bool> acceptDelivery({
    required CloudPaidScope scope,
    required CloudPaidChallenge challenge,
    required CloudPaidClockSample started,
    required Object? delivery,
    required bool Function() isCurrent,
  }) async {
    if (!enabled ||
        !isCurrent() ||
        challenge.scopeKey != scope.key ||
        challenge.intent['operation'] != 'license.deliver' ||
        scope.targetBinding != trust!.targetBinding ||
        scope.product != product ||
        _busy ||
        _outstanding != 0) {
      return false;
    }
    _busy = true;
    final epoch = _epoch;
    try {
      final p = paidMap(
        delivery,
        'envelope,issuance,schema,targetBinding,timeAnchor',
      );
      if (p['schema'] is! int ||
          p['schema'] != 1 ||
          p['targetBinding'] != scope.targetBinding) {
        return false;
      }
      final record = await _bounded(() => store!.read(scope));
      if (record == null || record.device != challenge.device) return false;
      final anchor = await _bounded(
        () => trust!.anchor(p['timeAnchor'], scope, record.device),
      );
      if (anchor.issuance != p['issuance'] ||
          anchor.issuance != challenge.intent['issuance'] ||
          anchor.nonce != challenge.challenge ||
          anchor.observedAt < challenge.issuedAt ||
          anchor.observedAt >= challenge.expiresAt) {
        return false;
      }
      CloudPaidLeaseV3? lease;
      if (anchor.revoked) {
        if (p['envelope'] != null) return false;
      } else {
        lease = await _bounded<CloudPaidLeaseV3>(
          () => trust!.lease(p['envelope'], scope, record.device),
        );
        if (lease.revision != anchor.revision ||
            lease.payloadDigest != anchor.payloadDigest ||
            anchor.observedAt < lease.issuedAt ||
            anchor.observedAt >= lease.offlineUntil) {
          return false;
        }
      }
      final clock = await _bounded(store!.clock);
      if (clock.boot != started.boot ||
          clock.continuousMs < started.continuousMs) {
        return false;
      }
      final roundtrip = clock.continuousMs - started.continuousMs;
      if (roundtrip >= trust!.policy.challengeTtlMs ||
          roundtrip >= challenge.expiresAt - challenge.issuedAt) {
        return false;
      }
      // Count the whole measured roundtrip conservatively. Redelivery cannot
      // extend the immutable lease's offlineUntil or mint a new revision.
      var stamp = anchor.observedAt + roundtrip;
      if (stamp > 9007199254740991) return false;
      if (record.state != null) {
        final prior = _state(record.state);
        // Rebase conservatively: a smaller fresh RTT must not rewind time or
        // permanently strand refresh behind an earlier conservative offset.
        final derived = _effective(prior, clock);
        final highWater = prior['lastEffectiveAt'] as int;
        if (stamp < highWater) stamp = highWater;
        if (derived != null && stamp < derived) stamp = derived;
        if ((prior['revoked'] == true && !anchor.revoked) ||
            (anchor.revoked &&
                prior['revoked'] != true &&
                anchor.revision <= (prior['revision'] as int)) ||
            anchor.revision < (prior['revision'] as int) ||
            stamp < (prior['lastEffectiveAt'] as int) ||
            (anchor.revision == prior['revision'] &&
                anchor.payloadDigest != prior['payloadDigest'])) {
          return false;
        }
      }
      if (stamp > 9007199254740991 ||
          (lease != null && stamp >= lease.offlineUntil)) {
        return false;
      }
      final next = <String, Object?>{
        'envelope': p['envelope'],
        'timeAnchor': p['timeAnchor'],
        'boot': clock.boot,
        'anchorContinuousMs': clock.continuousMs,
        'lastContinuousMs': clock.continuousMs,
        'serverAt': stamp,
        'lastEffectiveAt': stamp,
        'paused': anchor.revoked,
        'revoked': anchor.revoked,
        'revision': anchor.revision,
        'payloadDigest': anchor.payloadDigest,
      };
      if (!enabled || epoch != _epoch || !isCurrent()) return false;
      final committed = await _bounded(
        () => store!.compareAndSwap(record, next, select: !anchor.revoked),
      );
      if (!committed || !enabled || epoch != _epoch || !isCurrent()) {
        return false;
      }
      _pausedLocally = anchor.revoked;
      _revokedLocally = anchor.revoked;
      return true;
    } catch (_) {
      return false;
    } finally {
      _busy = false;
    }
  }

  /// A fresh native/signature/time read for UI copy only. It cannot authorize a
  /// creation; that path independently commits a new CAS at its SQL boundary.
  Future<CloudPaidStatus> inspect({CloudPaidScope? scope}) async {
    if (!enabled) return const CloudPaidStatus(CloudPaidAccessState.disabled);
    if (_pausedLocally && scope == null) {
      return CloudPaidStatus(
        _revokedLocally
            ? CloudPaidAccessState.revoked
            : CloudPaidAccessState.paused,
      );
    }
    if (_busy || _outstanding != 0) {
      return const CloudPaidStatus(CloudPaidAccessState.unavailable);
    }
    _busy = true;
    final epoch = _epoch;
    try {
      final active = await _bounded(
        () => store!.readActive(trust!.targetBinding, product!),
      );
      final record =
          scope == null ? active : await _bounded(() => store!.read(scope));
      if (record == null || record.state == null) {
        return const CloudPaidStatus(CloudPaidAccessState.undelivered);
      }
      if (record.scope.targetBinding != trust!.targetBinding ||
          record.scope.product != product) {
        paidContractError();
      }
      final state = _state(record.state);
      final anchor = await _bounded(
        () => trust!.anchor(state['timeAnchor'], record.scope, record.device),
      );
      if (anchor.revision != state['revision'] ||
          anchor.payloadDigest != state['payloadDigest']) {
        paidContractError();
      }
      if (anchor.revoked && state['revoked'] == true) {
        return const CloudPaidStatus(CloudPaidAccessState.revoked);
      }
      if (state['paused'] == true || active?.scope.key != record.scope.key) {
        return const CloudPaidStatus(CloudPaidAccessState.paused);
      }
      final lease = await _bounded(
        () => trust!.lease(state['envelope'], record.scope, record.device),
      );
      if (anchor.revoked ||
          lease.revision != anchor.revision ||
          lease.payloadDigest != anchor.payloadDigest ||
          anchor.observedAt < lease.issuedAt ||
          anchor.observedAt > (state['serverAt'] as int)) {
        paidContractError();
      }
      final clock = await _bounded(store!.clock),
          stamp = _effective(state, clock);
      if (!enabled || _pausedLocally || epoch != _epoch) {
        return const CloudPaidStatus(CloudPaidAccessState.paused);
      }
      if (stamp == null || stamp < lease.issuedAt) {
        return const CloudPaidStatus(CloudPaidAccessState.refreshRequired);
      }
      if (stamp >= lease.offlineUntil) {
        return CloudPaidStatus(
          CloudPaidAccessState.expired,
          revision: lease.revision,
          expiresAt: lease.expiresAt,
          offlineUntil: lease.offlineUntil,
        );
      }
      return CloudPaidStatus(
        CloudPaidAccessState.active,
        paidTotal: lease.cashiers,
        fullOffline: lease.fullOffline,
        revision: lease.revision,
        expiresAt: lease.expiresAt,
        offlineUntil: lease.offlineUntil,
        validForMs: lease.offlineUntil - stamp,
        refreshDue:
            stamp >= lease.expiresAt - trust!.policy.refreshBeforeMs ||
            (state['envelope'] as Map)['keyId'] != trust!.activeKeyId,
      );
    } on UnsupportedError {
      return const CloudPaidStatus(CloudPaidAccessState.unsupported);
    } catch (_) {
      return const CloudPaidStatus(CloudPaidAccessState.unavailable);
    } finally {
      _busy = false;
    }
  }

  /// Explicit sign-out pauses locally without deleting keys, state or history.
  Future<void> pause() async {
    if (!enabled) return;
    _pausedLocally = true;
    _epoch++;
    await _bounded(() => store!.pause(trust!.targetBinding, product!));
  }
}
