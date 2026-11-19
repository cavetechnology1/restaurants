import 'cloud_commercial_models.dart';
import 'cloud_paid_device_store.dart';
import 'cloud_paid_gateway.dart';
import 'cloud_paid_lease_v3.dart';
import 'cloud_paid_management_models.dart';
import 'cloud_paid_management_journal.dart';
import 'cloud_workspace_access.dart';

class CloudPaidLocalDevice {
  const CloudPaidLocalDevice({this.device, this.unavailable = false});
  final String? device;
  final bool unavailable;
}

class CloudPaidManagementStatus {
  const CloudPaidManagementStatus({
    this.pendingIntent,
    this.pendingScope,
    this.pendingActor,
    this.receipt,
    this.heldForAnotherScope = false,
    this.unavailable = false,
  });
  final Map<String, Object?>? pendingIntent, receipt;
  final CloudPaidScope? pendingScope;
  final String? pendingActor;
  final bool heldForAnotherScope, unavailable;
}

class CloudPaidDirectoryReconciliation {
  CloudPaidDirectoryReconciliation._(this.revision, this.changed);
  final int revision;
  final bool changed;
  factory CloudPaidDirectoryReconciliation.parse(
    Object? value, {
    required String targetBinding,
    required String organization,
    required String product,
  }) {
    final p = paidMap(
      value,
      'changed,coverage,organization,product,revision,schema,targetBinding',
    );
    if (p['schema'] is! int ||
        p['schema'] != 1 ||
        p['targetBinding'] != targetBinding ||
        p['organization'] != organization ||
        p['product'] != product ||
        p['coverage'] != 'known_registered_installations_only' ||
        p['changed'] is! bool) {
      paidContractError();
    }
    return CloudPaidDirectoryReconciliation._(
      paidInt(p['revision'], 1),
      p['changed'] as bool,
    );
  }
}

/// Authenticated management only; no employee allowance, signing, key creation,
/// local reset, invoice creation or operational-data transfer is available here.
class CloudPaidManagement {
  CloudPaidManagement({
    required this.targetBinding,
    required this.product,
    required this.access,
    required this.gateway,
    required this.store,
    required this.journal,
  });
  final String targetBinding, product;
  final CloudWorkspaceAccess access;
  final CloudPaidDirectoryGateway gateway;
  final CloudPaidDeviceStore store;
  final Future<CloudPaidManagementJournal> Function(CloudCommercialScope)
  journal;
  bool _busy = false;
  bool get busy => _busy;
  CloudPaidScope _scope(CloudCommercialScope scope) {
    if (scope.targetBinding != targetBinding ||
        scope.product != product ||
        !{'owner', 'billing'}.contains(scope.role)) {
      paidContractError();
    }
    return CloudPaidScope(
      targetBinding: targetBinding,
      organization: scope.organization,
      product: product,
      instance: scope.instance,
    );
  }

  bool _member(String org) =>
      access.currentWorkspace &&
      access.organizations.any(
        (e) =>
            e['organization'] == org &&
            {'owner', 'billing'}.contains(e['role']),
      );
  Future<CloudPaidInstallationsPage?> installations(
    String organization, {
    CloudPaidDirectoryCursor? cursor,
    required bool Function() isCurrent,
  }) async {
    if (_busy || !_member(organization) || !isCurrent()) return null;
    final session = gateway.sessionGeneration;
    bool current() =>
        isCurrent() &&
        access.currentWorkspace &&
        session != null &&
        session == gateway.sessionGeneration;
    try {
      final raw = await gateway.directoryCommand(product, {
        'action': 'workspace.installations',
        'organization': organization,
        'revision': cursor?.revision,
        'offset': cursor?.offset ?? 0,
      }, isCurrent: current);
      if (!current()) return null;
      return CloudPaidInstallationsPage.parse(
        raw,
        targetBinding: targetBinding,
        organization: organization,
        product: product,
        cursor: cursor,
      );
    } catch (_) {
      return null;
    }
  }

  Future<CloudPaidDirectoryReconciliation?> reconcile(
    String organization, {
    required List<String> instances,
    required int? expectedRevision,
    required bool acknowledged,
    required bool Function() isCurrent,
  }) async {
    if (_busy || !acknowledged || !_member(organization) || !isCurrent()) {
      return null;
    }
    _busy = true;
    final session = gateway.sessionGeneration;
    bool current() =>
        isCurrent() &&
        access.currentWorkspace &&
        session != null &&
        session == gateway.sessionGeneration;
    try {
      final raw = await gateway.directoryCommand(product, {
        'action': 'workspace.installations.reconcile',
        'organization': organization,
        'instances': List<String>.unmodifiable(instances),
        'expectedRevision': expectedRevision,
        'acknowledged': true,
      }, isCurrent: current);
      if (!current()) return null;
      return CloudPaidDirectoryReconciliation.parse(
        raw,
        targetBinding: targetBinding,
        organization: organization,
        product: product,
      );
    } catch (_) {
      return null;
    } finally {
      _busy = false;
    }
  }

  Future<bool> openExisting(
    String organization,
    String instance, {
    required bool acknowledged,
    required bool Function() isCurrent,
  }) async {
    if (_busy || !acknowledged || !_member(organization) || !isCurrent()) {
      return false;
    }
    _busy = true;
    try {
      return await access.openExisting(
        organization,
        instance,
        acknowledged: true,
        isCurrent: isCurrent,
        persistSelection: (scope) async {
          final local = await journal(scope),
              snapshot = await local.read(scope);
          if (!isCurrent()) return false;
          return local.select(scope, snapshot.revision);
        },
      );
    } catch (_) {
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<CloudPaidDevices?> devices(
    CloudCommercialScope scope, {
    required bool Function() isCurrent,
  }) async {
    if (_busy || !isCurrent()) return null;
    final session = gateway.sessionGeneration;
    bool current() =>
        isCurrent() && session != null && session == gateway.sessionGeneration;
    try {
      final nativeScope = _scope(scope);
      final raw = await gateway.command(scope, {
        'action': 'license.devices',
      }, isCurrent: current);
      if (!current()) return null;
      return CloudPaidDevices.parse(raw, scope: nativeScope);
    } catch (_) {
      return null;
    }
  }

  Future<CloudPaidLocalDevice> localDevice(CloudCommercialScope scope) async {
    try {
      return CloudPaidLocalDevice(
        device: (await store.read(_scope(scope)))?.device,
      );
    } catch (_) {
      return const CloudPaidLocalDevice(unavailable: true);
    }
  }

  bool _sameScope(CloudCommercialScope scope, Object? value) =>
      paidCanonicalJson(value) ==
      paidCanonicalJson({'actor': scope.actor, ..._scope(scope).toJson()});
  Future<CloudPaidManagementStatus> inspect(CloudCommercialScope scope) async {
    try {
      _scope(scope);
      final local = await journal(scope),
          record = await local.read(scope),
          pending = record.pending;
      return CloudPaidManagementStatus(
        pendingScope:
            pending == null
                ? null
                : CloudPaidScope.parse(
                  Map<String, Object?>.from(pending['scope'] as Map)
                    ..remove('actor'),
                ),
        pendingActor:
            pending == null
                ? null
                : (pending['scope'] as Map)['actor'] as String,
        pendingIntent:
            pending == null
                ? null
                : Map<String, Object?>.from(pending['intent'] as Map),
        receipt:
            record.receipt != null &&
                    _sameScope(scope, record.receipt!['scope'])
                ? record.receipt
                : null,
        heldForAnotherScope:
            pending != null && !_sameScope(scope, pending['scope']),
      );
    } catch (_) {
      return const CloudPaidManagementStatus(unavailable: true);
    }
  }

  Map<String, Object?> _revokeResponse(
    Object? raw,
    CloudCommercialScope scope,
    Map<String, Object?> intent,
  ) {
    final p = paidMap(
      raw,
      'device,deviceRevision,registration,replayed,revision,schema,targetBinding',
    );
    if (p['schema'] is! int ||
        p['schema'] != 1 ||
        p['targetBinding'] != targetBinding ||
        p['device'] != intent['device'] ||
        p['registration'] != 'revoked' ||
        p['replayed'] is! bool ||
        paidInt(p['deviceRevision'], 1) !=
            (intent['expectedRevision'] as int) + 1) {
      paidContractError();
    }
    paidInt(p['revision'], 1);
    return commercialCopy(p);
  }

  Future<Map<String, Object?>?> revoke(
    CloudCommercialScope scope, {
    required String request,
    required String device,
    required int expectedRevision,
    required bool acknowledged,
    required bool Function() isCurrent,
  }) async {
    if (_busy || !acknowledged || !isCurrent()) return null;
    final intent = normalizePaidManagementIntent({
      'operation': 'license.revoke',
      'request': request,
      'device': device,
      'expectedRevision': expectedRevision,
      'acknowledged': true,
    });
    _busy = true;
    final session = gateway.sessionGeneration;
    bool current() =>
        isCurrent() && session != null && session == gateway.sessionGeneration;
    try {
      _scope(scope);
      final local = await journal(scope);
      if (!current()) return null;
      final record = await local.prepare(scope, intent);
      if (!current()) return null;
      final receipt = record.receipt;
      if (record.pending == null &&
          receipt != null &&
          _sameScope(scope, receipt['scope']) &&
          paidCanonicalJson(receipt['intent']) == paidCanonicalJson(intent)) {
        if (receipt['resolution'] != null) {
          final resolved = CloudPaidResolution.parse(
            receipt['resolution'],
            scope: _scope(scope),
            actor: scope.actor,
            intent: intent,
          );
          if (resolved.status ==
              CloudPaidResolutionStatus.closedWithoutCommit) {
            return null;
          }
        }
        return _revokeResponse(receipt['response'], scope, intent);
      }
      final command = {...intent}..remove('operation');
      command['action'] = 'license.revoke';
      final response = _revokeResponse(
        await gateway.command(scope, command, isCurrent: current),
        scope,
        intent,
      );
      if (!current() ||
          !await local.finish(scope, record.revision, intent, response) ||
          !current()) {
        return null;
      }
      return response;
    } catch (_) {
      return null;
    } finally {
      _busy = false;
    }
  }

  Future<Map<String, Object?>?> resume(
    CloudCommercialScope scope, {
    required bool Function() isCurrent,
  }) async {
    final status = await inspect(scope), intent = status.pendingIntent;
    if (status.unavailable ||
        status.heldForAnotherScope ||
        intent == null ||
        !isCurrent()) {
      return null;
    }
    return revoke(
      scope,
      request: intent['request'] as String,
      device: intent['device'] as String,
      expectedRevision: intent['expectedRevision'] as int,
      acknowledged: true,
      isCurrent: isCurrent,
    );
  }

  Future<CloudPaidResolution?> resolveSaved(
    CloudCommercialScope scope, {
    required bool acknowledged,
    required bool Function() isCurrent,
  }) async {
    if (_busy || !acknowledged || !isCurrent()) return null;
    _busy = true;
    final session = gateway.sessionGeneration;
    bool current() =>
        isCurrent() && session != null && session == gateway.sessionGeneration;
    try {
      final nativeScope = _scope(scope),
          local = await journal(scope),
          record = await local.read(scope),
          entry = record.pending;
      if (entry == null || !_sameScope(scope, entry['scope']) || !current()) {
        return null;
      }
      final intent = normalizePaidManagementIntent(entry['intent']);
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
      final response =
          resolution.status == CloudPaidResolutionStatus.committed
              ? _revokeResponse(resolution.response, scope, intent)
              : <String, Object?>{};
      if (!current() ||
          !await local.finish(
            scope,
            record.revision,
            intent,
            response,
            resolution: resolution.toJson(),
          ) ||
          !current()) {
        return null;
      }
      return resolution;
    } catch (_) {
      return null;
    } finally {
      _busy = false;
    }
  }
}
