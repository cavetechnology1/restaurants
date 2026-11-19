import 'dart:math';
import 'cloud_paid_authority.dart';
import 'cloud_paid_device_store.dart';
import 'cloud_paid_gateway.dart';
import 'cloud_paid_lease_v3.dart';
import 'cloud_paid_management_models.dart';
import 'cloud_commercial_models.dart';

enum CloudPaidDeviceRegistration { absent, registered, revoked }

/// Authenticated but unsigned online metadata. Useful for CAS/review only; this
/// type has no employee allowance API and never installs offline authority.
class CloudPaidRemoteDeviceStatus {
  const CloudPaidRemoteDeviceStatus._(
    this.registration,
    this.deviceRevision,
    this.revision,
    this.issuance,
    this.reason,
  );
  final CloudPaidDeviceRegistration registration;
  final int? deviceRevision;
  final int revision;
  final String? issuance;
  final String reason;
  bool get mayEnroll =>
      registration == CloudPaidDeviceRegistration.absent &&
      revision == 0 &&
      issuance == null;
  factory CloudPaidRemoteDeviceStatus.parse(
    Object? value,
    CloudPaidTrust trust,
    CloudPaidDeviceRecord record,
  ) {
    final p = paidMap(
      value,
      'device,deviceRevision,issuance,reason,registration,revision,schema,targetBinding',
    );
    if (p['schema'] is! int ||
        p['schema'] != 1 ||
        p['targetBinding'] != trust.targetBinding ||
        p['device'] != record.device ||
        !{'absent', 'registered', 'revoked'}.contains(p['registration']) ||
        !{
          'device_absent',
          'device_revoked',
          'license_absent',
          'lease_expired',
          'license_active',
          'license_unavailable',
        }.contains(p['reason'])) {
      paidContractError();
    }
    final registration = CloudPaidDeviceRegistration.values.byName(
          p['registration'] as String,
        ),
        revision = paidInt(p['revision']),
        deviceRevision =
            p['deviceRevision'] == null
                ? null
                : paidInt(p['deviceRevision'], 1),
        issuance = p['issuance'] == null ? null : paidId(p['issuance']);
    if ((registration == CloudPaidDeviceRegistration.absent) !=
            (deviceRevision == null) ||
        registration == CloudPaidDeviceRegistration.absent &&
            p['reason'] != 'device_absent' ||
        registration == CloudPaidDeviceRegistration.revoked &&
            p['reason'] != 'device_revoked' ||
        registration == CloudPaidDeviceRegistration.registered &&
            {'device_absent', 'device_revoked'}.contains(p['reason'])) {
      paidContractError();
    }
    return CloudPaidRemoteDeviceStatus._(
      registration,
      deviceRevision,
      revision,
      issuance,
      p['reason'] as String,
    );
  }
}

class CloudPaidDeliveryStatus {
  const CloudPaidDeliveryStatus({
    this.pendingIntent,
    this.receipt,
    this.unavailable = false,
    this.heldForAnotherActor = false,
  });
  final Map<String, Object?>? pendingIntent, receipt;
  final bool unavailable, heldForAnotherActor;
}

/// Explicit online delivery coordinator. Durable intent excludes ephemeral proof,
/// nonce and bearer. Unknown operation is retained; no automatic new request,
/// checkout, retry, key replacement or authority initialization occurs here.
class CloudPaidDelivery {
  CloudPaidDelivery({
    required this.trust,
    required this.store,
    required this.authority,
    required this.gateway,
  });
  final CloudPaidTrust trust;
  final CloudPaidDeviceStore store;
  final CloudPaidAuthority authority;
  final CloudPaidGateway gateway;
  bool _busy = false;
  bool get busy => _busy;
  bool unknown = false;
  CloudPaidScope _scope(CloudCommercialScope scope) {
    if (scope.targetBinding != trust.targetBinding) paidContractError();
    return CloudPaidScope(
      targetBinding: trust.targetBinding,
      organization: scope.organization,
      product: scope.product,
      instance: scope.instance,
    );
  }

  String _freshNonce() {
    final random = Random.secure();
    return paidEncode(List<int>.generate(32, (_) => random.nextInt(256)));
  }

  Future<bool> _within(
    CloudPaidClockSample started,
    CloudPaidChallenge challenge,
  ) async {
    final after = await store.clock(),
        elapsed = after.continuousMs - started.continuousMs;
    return after.boot == started.boot &&
        elapsed >= 0 &&
        elapsed < trust.policy.challengeTtlMs &&
        elapsed < challenge.expiresAt - challenge.issuedAt;
  }

  Future<Map<String, Object?>> _proof(
    CloudCommercialScope scope,
    CloudPaidDeviceRecord record,
    Map<String, Object?> intent,
    bool Function() current,
  ) async {
    validatePaidIntent(intent);
    if (!current()) paidContractError();
    final nonce = _freshNonce(), started = await store.clock();
    if (!current()) paidContractError();
    final raw = await gateway.command(scope, {
      'action': 'license.challenge',
      'intent': intent,
      'nonce': nonce,
    }, isCurrent: current);
    if (!current()) paidContractError();
    final challenge = CloudPaidChallenge.parse(
      raw,
      trust: trust,
      scope: record.scope,
      actor: scope.actor,
      device: record.device,
      expectedNonce: nonce,
      intent: intent,
    );
    if (!current() || !await _within(started, challenge)) paidContractError();
    final signature = await store.sign(record.scope, challenge.message);
    if (!current() || !await _within(started, challenge)) paidContractError();
    return {'challenge': challenge.challenge, 'signature': signature};
  }

  Map<String, Object?> _response(
    Object? value,
    CloudPaidDeviceRecord record,
    String operation,
    Map<String, Object?> intent,
  ) {
    final enrolled = operation == 'license.enroll',
        p = paidMap(
          value,
          enrolled
              ? 'device,deviceRevision,registration,replayed,schema,targetBinding'
              : 'device,issuance,replayed,revision,schema,targetBinding',
        );
    if (p['schema'] is! int ||
        p['schema'] != 1 ||
        p['targetBinding'] != trust.targetBinding ||
        p['device'] != record.device ||
        p['replayed'] is! bool) {
      paidContractError();
    }
    if (enrolled) {
      if (p['registration'] != 'registered') paidContractError();
      if (paidInt(p['deviceRevision'], 1) != 1) paidContractError();
    } else {
      if (paidId(p['issuance']) != intent['request'] ||
          paidInt(p['revision'], 1) !=
              (intent['expectedRevision'] as int) + 1) {
        paidContractError();
      }
    }
    return p;
  }

  Future<Map<String, Object?>?> enroll(
    CloudCommercialScope scope, {
    required String request,
    required bool Function() isCurrent,
  }) async => _operation(
    scope,
    request: request,
    operation: 'license.enroll',
    expectedRevision: 0,
    isCurrent: isCurrent,
  );
  Future<Map<String, Object?>?> issue(
    CloudCommercialScope scope, {
    required String request,
    required String order,
    required int expectedRevision,
    bool refresh = false,
    required bool Function() isCurrent,
  }) async => _operation(
    scope,
    request: request,
    operation: refresh ? 'license.refresh' : 'license.issue',
    order: order,
    expectedRevision: expectedRevision,
    isCurrent: isCurrent,
  );
  Future<Map<String, Object?>?> _operation(
    CloudCommercialScope scope, {
    required String request,
    required String operation,
    String? order,
    required int expectedRevision,
    required bool Function() isCurrent,
  }) async {
    if (_busy || !authority.enabled || !isCurrent()) return null;
    if (operation == 'license.enroll'
        ? !{'owner', 'billing'}.contains(scope.role)
        : !trust.policy.consumerRoles.contains(scope.role)) {
      return null;
    }
    paidId(request);
    paidInt(expectedRevision);
    if (order != null) paidId(order);
    _busy = true;
    unknown = false;
    final session = gateway.sessionGeneration;
    bool current() =>
        session != null && session == gateway.sessionGeneration && isCurrent();
    try {
      final nativeScope = _scope(scope);
      CloudPaidDeviceRecord? prepared =
          operation == 'license.enroll'
              ? await store.prepare(nativeScope)
              : await store.read(nativeScope);
      if (prepared == null || !current()) return null;
      var record = prepared;
      final wireIntent = <String, Object?>{
        'operation': operation,
        'request': request,
        'device': record.device,
        if (operation == 'license.enroll') 'publicKey': record.publicKey.jwk,
        if (order != null) 'order': order,
        'expectedRevision': expectedRevision,
      };
      validatePaidIntent(wireIntent);
      final intent = <String, Object?>{'actor': scope.actor, ...wireIntent};
      if (record.attempt == null &&
          paidCanonicalJson(record.receipt?['intent']) !=
              paidCanonicalJson(intent)) {
        // Preflight cannot grant access. It prevents persisting a new impossible
        // operation before registration/current CAS context is known. Exact
        // retained retry intentionally bypasses this newer-head comparison.
        if (operation == 'license.enroll') {
          final status = CloudPaidRemoteDeviceStatus.parse(
            await gateway.command(scope, {
              'action': 'license.status',
              'device': record.device,
            }, isCurrent: current),
            trust,
            record,
          );
          if (!current() || !status.mayEnroll) return null;
        } else {
          final eligible = CloudPaidEligibility.parse(
            await gateway.command(scope, {
              'action': 'license.eligibility',
              'device': record.device,
              'order': order,
            }, isCurrent: current),
            scope: nativeScope,
            device: record.device,
            order: order!,
          );
          if (!current() ||
              eligible.revision != expectedRevision ||
              eligible.decision !=
                  (operation == 'license.issue'
                      ? CloudPaidEligibilityDecision.issue
                      : CloudPaidEligibilityDecision.refresh)) {
            return null;
          }
        }
      }
      record = await store.prepareOperation(record, intent);
      if (!current()) return null;
      final receipt = record.receipt;
      if (receipt != null &&
          paidCanonicalJson(receipt['intent']) == paidCanonicalJson(intent)) {
        return _response(receipt['response'], record, operation, intent);
      }
      if (paidCanonicalJson(record.attempt) != paidCanonicalJson(intent)) {
        paidContractError();
      }
      final proof = await _proof(scope, record, wireIntent, current);
      if (!current()) return null;
      // Once sent, only an exact response/retained same-request replay can
      // resolve this attempt. A timeout never clears or replaces the intent.
      unknown = true;
      final command = {...wireIntent}..remove('operation');
      command['action'] = operation;
      command['proof'] = proof;
      final response = _response(
        await gateway.command(scope, command, isCurrent: current),
        record,
        operation,
        intent,
      );
      if (!current()) return null;
      final latest = await store.read(nativeScope);
      if (latest == null ||
          !current() ||
          paidCanonicalJson(latest.attempt) != paidCanonicalJson(intent) ||
          !await store.finishOperation(latest, intent, response) ||
          !current()) {
        return null;
      }
      unknown = false;
      return Map.unmodifiable(response);
    } catch (_) {
      return null;
    } finally {
      _busy = false;
    }
  }

  /// Current per-paid-period metadata. It is never local employee authority.
  Future<CloudPaidEligibility?> eligibility(
    CloudCommercialScope scope, {
    required String order,
    required bool Function() isCurrent,
  }) async {
    if (_busy ||
        !authority.enabled ||
        !isCurrent() ||
        !trust.policy.consumerRoles.contains(scope.role)) {
      return null;
    }
    paidId(order);
    final session = gateway.sessionGeneration;
    bool current() =>
        session != null && session == gateway.sessionGeneration && isCurrent();
    try {
      final nativeScope = _scope(scope),
          record = await store.read(_scope(scope));
      if (record == null || !current()) return null;
      final raw = await gateway.command(scope, {
        'action': 'license.eligibility',
        'device': record.device,
        'order': order,
      }, isCurrent: current);
      if (!current()) return null;
      return CloudPaidEligibility.parse(
        raw,
        scope: nativeScope,
        device: record.device,
        order: order,
      );
    } catch (_) {
      return null;
    }
  }

  /// Only an authenticated canonical committed/terminal response may resolve an
  /// exact saved attempt. The native CAS preserves that resolution permanently;
  /// a timeout/absence/local clear never permits a replacement operation.
  Future<CloudPaidResolution?> resolveSaved(
    CloudCommercialScope scope, {
    required bool acknowledged,
    required bool Function() isCurrent,
  }) async {
    final resolvable = store;
    if (_busy ||
        !acknowledged ||
        !authority.enabled ||
        !isCurrent() ||
        resolvable is! CloudPaidResolvableDeviceStore) {
      return null;
    }
    _busy = true;
    final session = gateway.sessionGeneration;
    bool current() =>
        session != null && session == gateway.sessionGeneration && isCurrent();
    try {
      final nativeScope = _scope(scope),
          record = await store.read(_scope(scope));
      if (record == null ||
          record.attempt == null ||
          record.attempt!['actor'] != scope.actor ||
          !current()) {
        return null;
      }
      final saved = Map<String, Object?>.from(record.attempt!),
          wire = {...saved}..remove('actor');
      final intent = normalizePaidManagementIntent(wire);
      if (intent['operation'] == 'license.enroll'
          ? !{'owner', 'billing'}.contains(scope.role)
          : !trust.policy.consumerRoles.contains(scope.role)) {
        return null;
      }
      final raw = await gateway.command(scope, {
        'action': 'license.resolve',
        'intent': intent,
        'acknowledged': true,
      }, isCurrent: current);
      if (!current()) return null;
      final resolution = CloudPaidResolution.parse(
        raw,
        scope: nativeScope,
        actor: scope.actor,
        intent: intent,
      );
      if (!await (resolvable as CloudPaidResolvableDeviceStore)
              .finishResolution(record, saved, resolution.toJson()) ||
          !current()) {
        return null;
      }
      unknown = false;
      return resolution;
    } catch (_) {
      return null;
    } finally {
      _busy = false;
    }
  }

  Future<CloudPaidRemoteDeviceStatus?> status(
    CloudCommercialScope scope, {
    required bool Function() isCurrent,
  }) async {
    if (_busy || !authority.enabled || !isCurrent()) return null;
    final session = gateway.sessionGeneration;
    bool current() =>
        session != null && session == gateway.sessionGeneration && isCurrent();
    try {
      final record = await store.read(_scope(scope));
      if (record == null || !current()) return null;
      final raw = await gateway.command(scope, {
        'action': 'license.status',
        'device': record.device,
      }, isCurrent: current);
      if (!current()) return null;
      return CloudPaidRemoteDeviceStatus.parse(raw, trust, record);
    } catch (_) {
      return null;
    }
  }

  Future<CloudPaidDeliveryStatus> inspect(CloudCommercialScope scope) async {
    try {
      final record = await store.read(_scope(scope));
      if (record == null) return const CloudPaidDeliveryStatus();
      if (record.attempt != null) {
        final wire = {...record.attempt!}..remove('actor');
        paidId(record.attempt!['actor'], actor: true);
        validatePaidIntent(wire);
      }
      return CloudPaidDeliveryStatus(
        heldForAnotherActor:
            record.attempt != null && record.attempt!['actor'] != scope.actor,
        pendingIntent:
            record.attempt == null ? null : Map.unmodifiable(record.attempt!),
        receipt:
            record.receipt == null ? null : Map.unmodifiable(record.receipt!),
      );
    } catch (_) {
      return const CloudPaidDeliveryStatus(unavailable: true);
    }
  }

  Future<Map<String, Object?>?> resume(
    CloudCommercialScope scope, {
    required bool Function() isCurrent,
  }) async {
    if (_busy || !isCurrent()) return null;
    final snapshot = await inspect(scope), intent = snapshot.pendingIntent;
    if (snapshot.unavailable ||
        snapshot.heldForAnotherActor ||
        intent == null ||
        intent['actor'] != scope.actor ||
        !isCurrent()) {
      return null;
    }
    return _operation(
      scope,
      request: intent['request'] as String,
      operation: intent['operation'] as String,
      order: intent['order'] as String?,
      expectedRevision: intent['expectedRevision'] as int,
      isCurrent: isCurrent,
    );
  }

  Future<bool> deliver(
    CloudCommercialScope scope, {
    required String issuance,
    required bool Function() isCurrent,
  }) async {
    if (_busy ||
        !authority.enabled ||
        !trust.policy.consumerRoles.contains(scope.role) ||
        !isCurrent()) {
      return false;
    }
    paidId(issuance);
    _busy = true;
    final session = gateway.sessionGeneration;
    bool current() =>
        session != null && session == gateway.sessionGeneration && isCurrent();
    try {
      final nativeScope = _scope(scope),
          record = await store.read(_scope(scope));
      if (record == null || !current()) return false;
      final started = await store.clock(), nonce = _freshNonce();
      final intent = <String, Object?>{
        'operation': 'license.deliver',
        'device': record.device,
        'issuance': issuance,
      };
      final raw = await gateway.command(scope, {
        'action': 'license.challenge',
        'intent': intent,
        'nonce': nonce,
      }, isCurrent: current);
      if (!current()) return false;
      final challenge = CloudPaidChallenge.parse(
        raw,
        trust: trust,
        scope: nativeScope,
        actor: scope.actor,
        device: record.device,
        expectedNonce: nonce,
        intent: intent,
      );
      if (!current() || !await _within(started, challenge)) return false;
      final signature = await store.sign(nativeScope, challenge.message);
      if (!current() || !await _within(started, challenge)) return false;
      final response = await gateway.command(scope, {
        'action': 'license.deliver',
        'device': record.device,
        'issuance': issuance,
        'proof': {'challenge': challenge.challenge, 'signature': signature},
      }, isCurrent: current);
      if (!current()) return false;
      return await authority.acceptDelivery(
        scope: nativeScope,
        challenge: challenge,
        started: started,
        delivery: response,
        isCurrent: current,
      );
    } catch (_) {
      return false;
    } finally {
      _busy = false;
    }
  }
}
