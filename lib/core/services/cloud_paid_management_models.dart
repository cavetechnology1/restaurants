import 'cloud_paid_lease_v3.dart';

/// Authenticated management metadata only. None of these types grants offline
/// employee capacity; only the separately verified signed delivery can do that.
enum CloudPaidEligibilityDecision { issue, refresh, hold }

enum CloudPaidResolutionStatus { committed, closedWithoutCommit }

enum CloudPaidDirectoryAvailability { indexed, notIndexed, repairNeeded }

void _schema(Map<String, Object?> p, String targetBinding) {
  paidDigest(targetBinding);
  if (p['schema'] is! int ||
      p['schema'] != 1 ||
      p['targetBinding'] != targetBinding) {
    paidContractError();
  }
}

String _device(Object? value) {
  paidDecode(value, maximum: 43, length: 32);
  return value as String;
}

int? _nullableInt(Object? value, [int minimum = 0]) =>
    value == null ? null : paidInt(value, minimum);
String? _nullableId(Object? value) => value == null ? null : paidId(value);

/// Exact stable wire intent. Local actor/common scope, proof, nonce, bearer,
/// delivery and replacement requests cannot be smuggled into a resolution.
Map<String, Object?> normalizePaidManagementIntent(Object? value) {
  if (value is! Map) paidContractError();
  final operation = value['operation'];
  const shapes = {
    'license.enroll': 'device,expectedRevision,operation,publicKey,request',
    'license.issue': 'device,expectedRevision,operation,order,request',
    'license.refresh': 'device,expectedRevision,operation,order,request',
    'license.revoke': 'acknowledged,device,expectedRevision,operation,request',
  };
  final shape = shapes[operation];
  if (shape == null) paidContractError();
  final p = paidMap(value, shape);
  _device(p['device']);
  paidId(p['request']);
  paidInt(p['expectedRevision'], operation == 'license.revoke' ? 1 : 0);
  if (operation == 'license.enroll') {
    final key = CloudPaidDevicePublicKey(p['publicKey']);
    if (p['expectedRevision'] != 0 || key.device != p['device']) {
      paidContractError();
    }
    p['publicKey'] = Map<String, Object?>.unmodifiable(
      paidMap(p['publicKey'], 'crv,kty,x,y'),
    );
  } else if (operation == 'license.revoke') {
    if (p['acknowledged'] != true) paidContractError();
  } else {
    paidId(p['order']);
  }
  return Map<String, Object?>.unmodifiable(p);
}

class CloudPaidEligibility {
  CloudPaidEligibility._(
    this.device,
    this.order,
    this.deviceRevision,
    this.revision,
    this.issuance,
    this.decision,
    this.reason,
    this.refreshAt,
  );
  final String device, order, reason;
  final int? deviceRevision, refreshAt;
  final int revision;
  final String? issuance;
  final CloudPaidEligibilityDecision decision;

  factory CloudPaidEligibility.parse(
    Object? value, {
    required CloudPaidScope scope,
    required String device,
    required String order,
  }) {
    _device(device);
    paidId(order);
    final p = paidMap(
      value,
      'decision,device,deviceRevision,issuance,order,reason,refreshAt,revision,schema,targetBinding',
    );
    _schema(p, scope.targetBinding);
    const holds = {
      'refresh_not_due',
      'device_not_registered',
      'device_revoked',
      'device_slots_unavailable',
      'payment_unavailable',
      'unsupported_plan',
      'coverage_superseded',
      'license_unavailable',
    };
    final decision = switch (p['decision']) {
      'issue' => CloudPaidEligibilityDecision.issue,
      'refresh' => CloudPaidEligibilityDecision.refresh,
      'hold' => CloudPaidEligibilityDecision.hold,
      _ => paidContractError(),
    };
    final reason = p['reason'];
    if (p['device'] != device ||
        p['order'] != order ||
        reason is! String ||
        (decision == CloudPaidEligibilityDecision.issue &&
            reason != 'new_paid_period') ||
        (decision == CloudPaidEligibilityDecision.refresh &&
            reason != 'refresh_ready') ||
        (decision == CloudPaidEligibilityDecision.hold &&
            !holds.contains(reason))) {
      paidContractError();
    }
    final deviceRevision = _nullableInt(p['deviceRevision'], 1),
        revision = paidInt(p['revision']),
        issuance = _nullableId(p['issuance']),
        refreshAt = _nullableInt(p['refreshAt']);
    if ((reason == 'refresh_not_due') != (refreshAt != null) ||
        (reason == 'device_not_registered') != (deviceRevision == null) ||
        (deviceRevision == null && (revision != 0 || issuance != null)) ||
        (revision == 0 && issuance != null) ||
        (decision == CloudPaidEligibilityDecision.issue &&
            (revision == 0) != (issuance == null)) ||
        (decision == CloudPaidEligibilityDecision.refresh &&
            (revision == 0 || issuance == null)) ||
        (reason == 'refresh_not_due' && (revision == 0 || issuance == null)) ||
        (reason == 'device_revoked' && revision == 0)) {
      paidContractError();
    }
    return CloudPaidEligibility._(
      device,
      order,
      deviceRevision,
      revision,
      issuance,
      decision,
      reason,
      refreshAt,
    );
  }
}

class CloudPaidResolution {
  CloudPaidResolution._(
    this.targetBinding,
    this.request,
    this.device,
    this.intentDigest,
    this.status,
    this.response,
    this.closedAt,
  );
  final String targetBinding, request, device, intentDigest;
  final CloudPaidResolutionStatus status;
  final Map<String, Object?>? response;
  final int? closedAt;

  factory CloudPaidResolution.parse(
    Object? value, {
    required CloudPaidScope scope,
    required String actor,
    required Map<String, Object?> intent,
  }) {
    paidId(actor, actor: true);
    final stable = normalizePaidManagementIntent(intent),
        p = paidMap(
          value,
          'closedAt,device,intentDigest,request,response,schema,status,targetBinding',
        );
    _schema(p, scope.targetBinding);
    final digest = paidHash(
      paidCanonicalJson({'actor': actor, ...scope.toJson(), 'intent': stable}),
    );
    if (p['request'] != stable['request'] ||
        p['device'] != stable['device'] ||
        paidDigest(p['intentDigest']) != digest) {
      paidContractError();
    }
    final status = switch (p['status']) {
      'committed' => CloudPaidResolutionStatus.committed,
      'closed_without_commit' => CloudPaidResolutionStatus.closedWithoutCommit,
      _ => paidContractError(),
    };
    final closedAt = _nullableInt(p['closedAt']);
    Map<String, Object?>? response;
    if (status == CloudPaidResolutionStatus.closedWithoutCommit) {
      if (p['response'] != null || closedAt == null) paidContractError();
    } else {
      if (closedAt != null) paidContractError();
      final operation = stable['operation'],
          enrolled = operation == 'license.enroll',
          revoked = operation == 'license.revoke';
      final r = paidMap(
        p['response'],
        enrolled
            ? 'device,deviceRevision,registration,replayed,schema,targetBinding'
            : revoked
            ? 'device,deviceRevision,registration,replayed,revision,schema,targetBinding'
            : 'device,issuance,replayed,revision,schema,targetBinding',
      );
      _schema(r, scope.targetBinding);
      if (r['device'] != stable['device'] || r['replayed'] != false) {
        paidContractError();
      }
      if (enrolled || revoked) {
        if (r['registration'] != (enrolled ? 'registered' : 'revoked') ||
            paidInt(r['deviceRevision'], 1) !=
                (stable['expectedRevision'] as int) + 1) {
          paidContractError();
        }
      }
      if (!enrolled) {
        final revision = paidInt(r['revision'], 1);
        if (!revoked &&
            (r['issuance'] != stable['request'] ||
                revision != (stable['expectedRevision'] as int) + 1)) {
          paidContractError();
        }
      }
      response = Map<String, Object?>.unmodifiable(r);
    }
    return CloudPaidResolution._(
      scope.targetBinding,
      stable['request'] as String,
      stable['device'] as String,
      digest,
      status,
      response,
      closedAt,
    );
  }

  Map<String, Object?> toJson() => Map<String, Object?>.unmodifiable({
    'schema': 1,
    'targetBinding': targetBinding,
    'request': request,
    'device': device,
    'intentDigest': intentDigest,
    'status':
        status == CloudPaidResolutionStatus.committed
            ? 'committed'
            : 'closed_without_commit',
    'response': response,
    'closedAt': closedAt,
  });
}

class CloudPaidDirectoryCursor {
  CloudPaidDirectoryCursor({required this.revision, required this.offset}) {
    paidInt(revision, 1);
    paidInt(offset);
    if (offset >= 100 || offset % 25 != 0) paidContractError();
  }
  final int revision, offset;
  Map<String, Object?> toJson() => {'revision': revision, 'offset': offset};
}

class CloudPaidInstallationRow {
  CloudPaidInstallationRow._(
    this.instance,
    this.state,
    this.revision,
    this.createdAt,
    this.activeDeviceCount,
  );
  final String instance, state;
  final int revision, createdAt, activeDeviceCount;
  factory CloudPaidInstallationRow.parse(Object? value) {
    final p = paidMap(
          value,
          'activeDeviceCount,createdAt,instance,revision,state',
        ),
        state = p['state'],
        count = paidInt(p['activeDeviceCount']);
    if (!{'bound', 'revoked'}.contains(state) || count > 16) {
      paidContractError();
    }
    return CloudPaidInstallationRow._(
      paidId(p['instance']),
      state as String,
      paidInt(p['revision'], 1),
      paidInt(p['createdAt']),
      count,
    );
  }
}

class CloudPaidInstallationsPage {
  CloudPaidInstallationsPage._(
    this.availability,
    this.installations,
    this.revision,
    this.next,
  );
  final CloudPaidDirectoryAvailability availability;
  final List<CloudPaidInstallationRow> installations;
  final int? revision;
  final CloudPaidDirectoryCursor? next;
  factory CloudPaidInstallationsPage.parse(
    Object? value, {
    required String targetBinding,
    required String organization,
    required String product,
    CloudPaidDirectoryCursor? cursor,
  }) {
    paidId(organization);
    if (!{'pos', 'restaurants'}.contains(product)) paidContractError();
    final p = paidMap(
      value,
      'availability,coverage,installations,next,organization,product,revision,schema,targetBinding',
    );
    _schema(p, targetBinding);
    if (p['organization'] != organization ||
        p['product'] != product ||
        p['coverage'] != 'known_registered_installations_only') {
      paidContractError();
    }
    final availability = switch (p['availability']) {
      'indexed' => CloudPaidDirectoryAvailability.indexed,
      'not_indexed' => CloudPaidDirectoryAvailability.notIndexed,
      'repair_needed' => CloudPaidDirectoryAvailability.repairNeeded,
      _ => paidContractError(),
    };
    final raw = p['installations'];
    if (raw is! List || raw.length > 25) paidContractError();
    final rows = raw.map(CloudPaidInstallationRow.parse).toList(),
        ids = rows.map((r) => r.instance).toList(),
        sorted = [...ids]..sort();
    if (ids.toSet().length != ids.length ||
        paidCanonicalJson(ids) != paidCanonicalJson(sorted)) {
      paidContractError();
    }
    final revision = _nullableInt(p['revision'], 1);
    CloudPaidDirectoryCursor? next;
    if (availability != CloudPaidDirectoryAvailability.indexed) {
      if (rows.isNotEmpty ||
          revision != null ||
          p['next'] != null ||
          cursor != null) {
        paidContractError();
      }
    } else {
      if (revision == null ||
          cursor != null &&
              (revision != cursor.revision ||
                  cursor.offset > 0 && rows.isEmpty)) {
        paidContractError();
      }
      if (p['next'] != null) {
        final n = paidMap(p['next'], 'offset,revision');
        next = CloudPaidDirectoryCursor(
          revision: paidInt(n['revision'], 1),
          offset: paidInt(n['offset'], 25),
        );
        if (next.revision != revision ||
            next.offset != (cursor?.offset ?? 0) + 25 ||
            next.offset > 75 ||
            rows.length != 25) {
          paidContractError();
        }
      }
    }
    return CloudPaidInstallationsPage._(
      availability,
      List.unmodifiable(rows),
      revision,
      next,
    );
  }
}

class CloudPaidDeviceRow {
  CloudPaidDeviceRow._(
    this.device,
    this.deviceRevision,
    this.createdAt,
    this.createdBy,
    this.revision,
    this.issuance,
    this.expiresAt,
    this.offlineUntil,
  );
  final String device, createdBy;
  final int deviceRevision, createdAt, revision;
  final String? issuance;
  final int? expiresAt, offlineUntil;
  factory CloudPaidDeviceRow.parse(Object? value) {
    final p = paidMap(
          value,
          'createdAt,createdBy,device,deviceRevision,expiresAt,issuance,offlineUntil,revision',
        ),
        revision = paidInt(p['revision']),
        createdAt = paidInt(p['createdAt']),
        issuance = _nullableId(p['issuance']),
        expiresAt = _nullableInt(p['expiresAt']),
        offlineUntil = _nullableInt(p['offlineUntil']);
    if (issuance == null
        ? revision != 0 || expiresAt != null || offlineUntil != null
        : revision == 0 ||
            expiresAt == null ||
            offlineUntil == null ||
            offlineUntil < expiresAt ||
            expiresAt <= createdAt) {
      paidContractError();
    }
    return CloudPaidDeviceRow._(
      _device(p['device']),
      paidInt(p['deviceRevision'], 1),
      createdAt,
      paidId(p['createdBy'], actor: true),
      revision,
      issuance,
      expiresAt,
      offlineUntil,
    );
  }
}

class CloudPaidDevices {
  CloudPaidDevices._(this.revision, this.devices);
  final int revision;
  final List<CloudPaidDeviceRow> devices;
  factory CloudPaidDevices.parse(
    Object? value, {
    required CloudPaidScope scope,
  }) {
    final p = paidMap(
      value,
      'coverage,devices,instance,organization,product,revision,schema,targetBinding',
    );
    _schema(p, scope.targetBinding);
    if (!scope.matches(p) ||
        p['coverage'] != 'active_registered_devices_only') {
      paidContractError();
    }
    final raw = p['devices'];
    if (raw is! List || raw.length > 16) paidContractError();
    final rows = raw.map(CloudPaidDeviceRow.parse).toList(),
        revision = paidInt(p['revision']);
    if (rows.map((r) => r.device).toSet().length != rows.length ||
        revision == 0 && rows.isNotEmpty) {
      paidContractError();
    }
    return CloudPaidDevices._(revision, List.unmodifiable(rows));
  }
}
