import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management_models.dart';

const product = 'restaurants';
CloudPaidScope scope({
  String organization = 'org',
  String? app,
  String instance = 'paid_install',
}) => CloudPaidScope(
  targetBinding: 'a' * 64,
  organization: organization,
  product: app ?? product,
  instance: instance,
);
String get device => paidEncode(List.filled(32, 7));
Map<String, Object?> issue({String operation = 'license.issue'}) => {
  'operation': operation,
  'request': 'request_1',
  'device': device,
  'order': 'paid_order',
  'expectedRevision': 4,
};
Map<String, Object?> eligibility() => {
  'schema': 1,
  'targetBinding': scope().targetBinding,
  'device': device,
  'order': 'paid_order',
  'deviceRevision': 1,
  'revision': 4,
  'issuance': 'older_paid_period',
  'decision': 'issue',
  'reason': 'new_paid_period',
  'refreshAt': null,
};
CloudPaidEligibility parseEligibility(Object? raw, {CloudPaidScope? binding}) =>
    CloudPaidEligibility.parse(
      raw,
      scope: binding ?? scope(),
      device: device,
      order: 'paid_order',
    );
Map<String, Object?> resolution(
  Map<String, Object?> intent, {
  bool closed = false,
}) {
  final operation = intent['operation'];
  final response = <String, Object?>{
    'schema': 1,
    'targetBinding': scope().targetBinding,
    'device': intent['device'],
    'replayed': false,
    if (operation == 'license.enroll' || operation == 'license.revoke') ...{
      'deviceRevision': (intent['expectedRevision'] as int) + 1,
      'registration': operation == 'license.enroll' ? 'registered' : 'revoked',
    },
    if (operation != 'license.enroll')
      'revision':
          operation == 'license.revoke'
              ? 7
              : (intent['expectedRevision'] as int) + 1,
    if (operation != 'license.enroll' && operation != 'license.revoke')
      'issuance': intent['request'],
  };
  return {
    'schema': 1,
    'targetBinding': scope().targetBinding,
    'request': intent['request'],
    'device': intent['device'],
    'intentDigest': paidHash(
      paidCanonicalJson({
        'actor': 'accounts:owner',
        ...scope().toJson(),
        'intent': intent,
      }),
    ),
    'status': closed ? 'closed_without_commit' : 'committed',
    'response': closed ? null : response,
    'closedAt': closed ? 1000 : null,
  };
}

CloudPaidResolution parseResolution(
  Object? raw,
  Map<String, Object?> intent, {
  String actor = 'accounts:owner',
  CloudPaidScope? binding,
}) => CloudPaidResolution.parse(
  raw,
  scope: binding ?? scope(),
  actor: actor,
  intent: intent,
);
Map<String, Object?> installation(int index) => {
  'instance': 'known_${index.toString().padLeft(2, '0')}',
  'state': 'bound',
  'revision': 1,
  'createdAt': 1000,
  'activeDeviceCount': 1,
};
Map<String, Object?> directory({int count = 0}) => {
  'schema': 1,
  'targetBinding': scope().targetBinding,
  'availability': 'indexed',
  'coverage': 'known_registered_installations_only',
  'organization': scope().organization,
  'product': product,
  'installations': List.generate(count, installation),
  'revision': 2,
  'next': null,
};
CloudPaidInstallationsPage parsePage(
  Object? raw, {
  CloudPaidDirectoryCursor? cursor,
}) => CloudPaidInstallationsPage.parse(
  raw,
  targetBinding: scope().targetBinding,
  organization: scope().organization,
  product: product,
  cursor: cursor,
);
Map<String, Object?> deviceRow({bool delivered = false}) => {
  'device': device,
  'deviceRevision': 1,
  'createdAt': 1000,
  'createdBy': 'accounts:owner',
  'revision': delivered ? 4 : 0,
  'issuance': delivered ? 'retained_issue' : null,
  'expiresAt': delivered ? 2000 : null,
  'offlineUntil': delivered ? 3000 : null,
};
Map<String, Object?> devices({bool delivered = false}) => {
  'schema': 1,
  ...scope().toJson(),
  'revision': 1,
  'coverage': 'active_registered_devices_only',
  'devices': [deviceRow(delivered: delivered)],
};

void main() {
  test(
    'initial issue and new paid-period issue can use different retained head revisions',
    () {
      var p = parseEligibility(eligibility());
      expect(p.decision, CloudPaidEligibilityDecision.issue);
      expect(p.revision, 4);
      expect(p.issuance, 'older_paid_period');
      final initial =
          eligibility()
            ..['revision'] = 0
            ..['issuance'] = null;
      p = parseEligibility(initial);
      expect(p.revision, 0);
      expect(p.issuance, isNull);
    },
  );
  test(
    'current paid-period refresh readiness is distinct from a timed hold',
    () {
      final ready =
          eligibility()
            ..['decision'] = 'refresh'
            ..['reason'] = 'refresh_ready';
      expect(
        parseEligibility(ready).decision,
        CloudPaidEligibilityDecision.refresh,
      );
      final held =
          eligibility()
            ..['decision'] = 'hold'
            ..['reason'] = 'refresh_not_due'
            ..['refreshAt'] = 1500;
      expect(parseEligibility(held).refreshAt, 1500);
      expect(
        parseEligibility(held).decision,
        CloudPaidEligibilityDecision.hold,
      );
    },
  );
  test(
    'absent and revoked registrations hold, including a revoked key that never received a lease',
    () {
      final absent =
          eligibility()
            ..['decision'] = 'hold'
            ..['reason'] = 'device_not_registered'
            ..['deviceRevision'] = null
            ..['revision'] = 0
            ..['issuance'] = null;
      expect(parseEligibility(absent).deviceRevision, isNull);
      final revoked =
          eligibility()
            ..['decision'] = 'hold'
            ..['reason'] = 'device_revoked'
            ..['deviceRevision'] = 2
            ..['revision'] = 1
            ..['issuance'] = null;
      expect(parseEligibility(revoked).reason, 'device_revoked');
    },
  );
  test(
    'eligibility rejects mismatched target, device, order and incoherent decisions before an action can be chosen',
    () {
      for (final change
          in <String, Object?>{
            'schema': true,
            'targetBinding': 'b' * 64,
            'device': paidEncode(List.filled(32, 8)),
            'order': 'different_period',
            'deviceRevision': null,
            'revision': -1,
            'issuance': 'unsafe/path',
            'decision': 'activate',
            'reason': 'refresh_ready',
            'refreshAt': 1500,
          }.entries) {
        final bad = eligibility()..[change.key] = change.value;
        expect(
          () => parseEligibility(bad),
          throwsFormatException,
          reason: change.key,
        );
      }
      expect(
        () => parseEligibility({...eligibility(), 'envelope': {}}),
        throwsFormatException,
      );
      for (final revision in [true, 1.0, 9007199254740992]) {
        expect(
          () => parseEligibility(eligibility()..['revision'] = revision),
          throwsFormatException,
        );
      }
      final noHead =
          eligibility()
            ..['decision'] = 'refresh'
            ..['reason'] = 'refresh_ready'
            ..['revision'] = 0
            ..['issuance'] = null;
      expect(() => parseEligibility(noHead), throwsFormatException);
    },
  );

  test(
    'stable intents accept all four writes and retain an immutable enrolled public key',
    () {
      final public = <String, Object?>{
        'crv': 'P-256',
        'kty': 'EC',
        'x': 'zjnhTtfynB-CflTOcp3FvKfTCExD7-cYeENKvJO94q8',
        'y': 'f6fwzYH3b3ihg95vviv5Ufi16esU313WIdvEucjBbf4',
      };
      final enrollment = <String, Object?>{
        'operation': 'license.enroll',
        'request': 'enroll',
        'device': CloudPaidDevicePublicKey(public).device,
        'publicKey': public,
        'expectedRevision': 0,
      };
      final normalized = normalizePaidManagementIntent(enrollment);
      public['x'] = 'changed_after_capture';
      expect(
        (normalized['publicKey'] as Map)['x'],
        isNot('changed_after_capture'),
      );
      expect(
        () => (normalized['publicKey'] as Map)['x'] = 'changed',
        throwsUnsupportedError,
      );
      expect(
        normalizePaidManagementIntent(issue())['operation'],
        'license.issue',
      );
      expect(
        normalizePaidManagementIntent(
          issue(operation: 'license.refresh'),
        )['operation'],
        'license.refresh',
      );
      expect(
        normalizePaidManagementIntent({
          'operation': 'license.revoke',
          'request': 'revoke',
          'device': device,
          'expectedRevision': 1,
          'acknowledged': true,
        })['acknowledged'],
        true,
      );
    },
  );
  test(
    'resolution intent cannot contain proof, nonce, bearer, actor or another common scope',
    () {
      for (final key in [
        'proof',
        'nonce',
        'bearer',
        'actor',
        'organization',
        'product',
        'instance',
        'targetBinding',
      ]) {
        expect(
          () => normalizePaidManagementIntent({...issue(), key: 'forbidden'}),
          throwsFormatException,
          reason: key,
        );
      }
      expect(
        () => normalizePaidManagementIntent({
          'operation': 'license.deliver',
          'device': device,
          'issuance': 'issue',
        }),
        throwsFormatException,
      );
      expect(
        () => normalizePaidManagementIntent({
          'operation': 'license.revoke',
          'request': 'r',
          'device': device,
          'expectedRevision': 0,
          'acknowledged': true,
        }),
        throwsFormatException,
      );
    },
  );
  test(
    'exact committed replies and terminal closures remain separate and serialize without inventing a clock anchor',
    () {
      final intents = [
        issue(),
        issue(operation: 'license.refresh'),
        <String, Object?>{
          'operation': 'license.revoke',
          'request': 'revocation',
          'device': device,
          'expectedRevision': 1,
          'acknowledged': true,
        },
        <String, Object?>{
          'operation': 'license.enroll',
          'request': 'enrollment',
          'publicKey': {
            'crv': 'P-256',
            'kty': 'EC',
            'x': paidEncode(List.filled(32, 3)),
            'y': paidEncode(List.filled(32, 4)),
          },
          'expectedRevision': 0,
        },
      ];
      intents.last['device'] =
          CloudPaidDevicePublicKey(intents.last['publicKey']).device;
      for (final intent in intents) {
        final committed = resolution(intent),
            closed = resolution(intent, closed: true);
        final c = parseResolution(committed, intent),
            x = parseResolution(closed, intent);
        expect(c.status, CloudPaidResolutionStatus.committed);
        expect(c.toJson(), committed);
        expect(x.status, CloudPaidResolutionStatus.closedWithoutCommit);
        expect(x.response, isNull);
        expect(x.toJson(), closed);
        expect(x.toJson().containsKey('timeAnchor'), isFalse);
      }
    },
  );
  test(
    'resolution digest binds original actor, target, organization, product, installation and immutable order',
    () {
      final intent = issue(), raw = resolution(intent, closed: true);
      expect(
        () => parseResolution(raw, intent, actor: 'accounts:other'),
        throwsFormatException,
      );
      for (final binding in [
        scope(organization: 'other'),
        scope(instance: 'other'),
        scope(app: product == 'pos' ? 'restaurants' : 'pos'),
      ]) {
        expect(
          () => parseResolution(raw, intent, binding: binding),
          throwsFormatException,
        );
      }
      expect(
        () => parseResolution(raw, {...intent, 'order': 'other'}),
        throwsFormatException,
      );
      expect(
        () => parseResolution({...raw, 'targetBinding': 'b' * 64}, intent),
        throwsFormatException,
      );
    },
  );
  test(
    'resolution rejects false success, substituted replies, unsafe timestamps and absent terminal proof',
    () {
      final intent = issue(),
          closed = resolution(intent, closed: true),
          committed = resolution(intent);
      for (final bad in [
        {...closed, 'response': committed['response']},
        {...closed, 'closedAt': null},
        {...closed, 'closedAt': true},
        {...closed, 'closedAt': 9007199254740992},
        {...closed, 'status': 'not_found'},
        {...closed, 'request': 'other'},
        {...closed, 'device': 'other'},
        {...closed, 'intentDigest': '0' * 64},
        {...committed, 'response': null},
        {...committed, 'closedAt': 1000},
        {
          ...committed,
          'response': {
            ...(committed['response'] as Map),
            'issuance': 'different',
          },
        },
        {
          ...committed,
          'response': {...(committed['response'] as Map), 'revision': 99},
        },
        {
          ...committed,
          'response': {...(committed['response'] as Map), 'replayed': true},
        },
        {
          ...committed,
          'response': {
            ...(committed['response'] as Map),
            'targetBinding': 'b' * 64,
          },
        },
        {...closed, 'nonce': 'forbidden'},
      ]) {
        expect(() => parseResolution(bad, intent), throwsFormatException);
      }
    },
  );

  test(
    'missing or repair-needed directory is distinct from an indexed empty organization',
    () {
      expect(
        parsePage(directory()).availability,
        CloudPaidDirectoryAvailability.indexed,
      );
      for (final availability in ['not_indexed', 'repair_needed']) {
        final raw =
            directory()
              ..['availability'] = availability
              ..['revision'] = null;
        expect(
          parsePage(raw).availability,
          availability == 'not_indexed'
              ? CloudPaidDirectoryAvailability.notIndexed
              : CloudPaidDirectoryAvailability.repairNeeded,
        );
        expect(
          () => parsePage({
            ...raw,
            'installations': [installation(0)],
          }),
          throwsFormatException,
        );
        expect(
          () => parsePage(
            raw,
            cursor: CloudPaidDirectoryCursor(revision: 1, offset: 25),
          ),
          throwsFormatException,
        );
      }
    },
  );
  test(
    'directory pagination is bounded, ordered and pinned to the exact returned cursor',
    () {
      final first = directory(count: 25)
        ..['next'] = {'revision': 2, 'offset': 25};
      final page = parsePage(first);
      expect(page.next!.toJson(), {'revision': 2, 'offset': 25});
      expect(page.installations.length, 25);
      final last = directory()..['installations'] = [installation(25)];
      expect(
        parsePage(last, cursor: page.next).installations.single.instance,
        'known_25',
      );
      for (final bad in [
        {
          ...first,
          'next': {'revision': 3, 'offset': 25},
        },
        {
          ...first,
          'next': {'revision': 2, 'offset': 50},
        },
        {
          ...first,
          'installations': [installation(0)],
        },
        {...first, 'installations': List.generate(26, installation)},
        {...first, 'installations': List.filled(25, installation(0))},
        {
          ...first,
          'installations': (first['installations'] as List).reversed.toList(),
        },
      ]) {
        expect(() => parsePage(bad), throwsFormatException);
      }
      expect(
        () => parsePage(
          last,
          cursor: CloudPaidDirectoryCursor(revision: 3, offset: 25),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'directory and device metadata reject foreign tenant/product/target and unknown authority claims',
    () {
      for (final key in [
        'organization',
        'product',
        'targetBinding',
        'coverage',
      ]) {
        expect(
          () => parsePage(directory()..[key] = 'foreign'),
          throwsFormatException,
        );
        expect(
          () => CloudPaidDevices.parse(
            devices()..[key] = 'foreign',
            scope: scope(),
          ),
          throwsFormatException,
        );
      }
      expect(
        () => CloudPaidDevices.parse(
          devices()..['instance'] = 'other',
          scope: scope(),
        ),
        throwsFormatException,
      );
      expect(
        () => parsePage({...directory(), 'entitlementActivated': true}),
        throwsFormatException,
      );
      expect(
        () => CloudPaidDevices.parse({
          ...devices(),
          'entitlementActivated': true,
        }, scope: scope()),
        throwsFormatException,
      );
    },
  );
  test(
    'active device list separates an enrollment from retained issued lease timing',
    () {
      var parsed = CloudPaidDevices.parse(devices(), scope: scope());
      expect(parsed.devices.single.revision, 0);
      expect(parsed.devices.single.issuance, isNull);
      parsed = CloudPaidDevices.parse(devices(delivered: true), scope: scope());
      expect(parsed.devices.single.revision, 4);
      expect(parsed.devices.single.offlineUntil, 3000);
      final empty =
          devices()
            ..['devices'] = []
            ..['revision'] = 0;
      expect(CloudPaidDevices.parse(empty, scope: scope()).devices, isEmpty);
    },
  );
  test(
    'device list holds on duplicate registrations, missing packet fields, malformed bounds or unsafe revisions',
    () {
      final delivered = deviceRow(delivered: true);
      for (final bad in [
        {...delivered, 'issuance': null},
        {...delivered, 'expiresAt': null},
        {...delivered, 'offlineUntil': 1999},
        {...delivered, 'device': 'malformed'},
        {...delivered, 'deviceRevision': 0},
        {...delivered, 'createdBy': 'unsafe/path'},
        {...delivered, 'revision': 0},
        {...delivered, 'revision': 9007199254740992},
        {...delivered, 'createdAt': true},
      ]) {
        expect(
          () => CloudPaidDevices.parse(
            devices()..['devices'] = [bad],
            scope: scope(),
          ),
          throwsFormatException,
        );
      }
      expect(
        () => CloudPaidDevices.parse(
          devices()..['devices'] = List.filled(2, delivered),
          scope: scope(),
        ),
        throwsFormatException,
      );
      expect(
        () => CloudPaidDevices.parse(
          devices()..['devices'] = List.filled(17, delivered),
          scope: scope(),
        ),
        throwsFormatException,
      );
      expect(
        () =>
            CloudPaidDevices.parse(devices()..['revision'] = 0, scope: scope()),
        throwsFormatException,
      );
      expect(
        () => CloudPaidInstallationRow.parse(
          installation(0)..['activeDeviceCount'] = 17,
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'parsed rows and canonical responses cannot change when source containers are mutated',
    () {
      final raw = directory(count: 1), page = parsePage(raw);
      (raw['installations'] as List).clear();
      expect(page.installations.single.instance, 'known_00');
      expect(() => page.installations.clear(), throwsUnsupportedError);
      final rawDevices = devices(),
          registered = CloudPaidDevices.parse(rawDevices, scope: scope());
      (rawDevices['devices'] as List).clear();
      expect(registered.devices.single.device, device);
      expect(() => registered.devices.clear(), throwsUnsupportedError);
      final intent = issue(),
          rawResolution = resolution(intent),
          committed = parseResolution(rawResolution, intent);
      (rawResolution['response'] as Map)['issuance'] = 'changed';
      expect(committed.response!['issuance'], intent['request']);
      expect(
        () => committed.response!['issuance'] = 'changed',
        throwsUnsupportedError,
      );
    },
  );
  test(
    'impossible positive head, empty continuation and pre-registration expiry hold',
    () {
      expect(
        () => parseEligibility(eligibility()..['issuance'] = null),
        throwsFormatException,
      );
      expect(
        () => CloudPaidDirectoryCursor(revision: 2, offset: 100),
        throwsFormatException,
      );
      expect(
        () => parsePage(
          directory(),
          cursor: CloudPaidDirectoryCursor(revision: 2, offset: 25),
        ),
        throwsFormatException,
      );
      expect(
        () => CloudPaidDeviceRow.parse(
          deviceRow(delivered: true)..['expiresAt'] = 1000,
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'actual qualified Cloud19d management bodies parse for both separate products',
    () {
      final fixture =
          jsonDecode(
                File(
                  'test/fixtures/cloud-paid-management-golden.json',
                ).readAsStringSync(),
              )
              as Map;
      expect(fixture['fixtureOnly'], true);
      expect(fixture['source'], '19d73c7efc57b1c4047e8ac90eeb9d56628d630f');
      expect(
        (fixture['cases'] as List).map((c) => (c as Map)['product']).toSet(),
        {'pos', 'restaurants'},
      );
      for (final item in fixture['cases'] as List) {
        final c = item as Map, binding = CloudPaidScope.parse(c['scope']);
        for (final field in [
          'eligibilityAbsent',
          'eligibilityIssue',
          'eligibilityHold',
        ]) {
          final parsed = CloudPaidEligibility.parse(
            c[field],
            scope: binding,
            device: c['device'] as String,
            order: c['order'] as String,
          );
          expect(parsed.order, c['order']);
        }
        for (final field in ['devicesBefore', 'devicesAfter']) {
          expect(
            CloudPaidDevices.parse(
              c[field],
              scope: binding,
            ).devices.single.device,
            c['device'],
          );
        }
        for (final field in ['directoryBefore', 'directoryAfter']) {
          CloudPaidInstallationsPage.parse(
            c[field],
            targetBinding: binding.targetBinding,
            organization: binding.organization,
            product: binding.product,
          );
        }
        for (final pair in [
          ['closedIntent', 'closedResolution'],
          ['issueIntent', 'committedResolution'],
          ['enrollIntent', 'enrollResolution'],
        ]) {
          final result = CloudPaidResolution.parse(
            c[pair[1]],
            scope: binding,
            actor: c['actor'] as String,
            intent: Map<String, Object?>.from(c[pair[0]] as Map),
          );
          expect(result.toJson(), c[pair[1]]);
        }
      }
    },
  );
}
