import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_models.dart';
import 'package:cave_restaurants/core/services/cloud_paid_delivery.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management_models.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

class _Server implements CloudPaidGateway {
  _Server(this.fixture);
  final Fixture fixture;
  @override
  String? sessionGeneration = 'session1';
  bool registered = false,
      loseIssueReply = false,
      wrongReference = false,
      wrongRevision = false,
      replaceDuringChallenge = false;
  int revision = 0, grants = 0, proofs = 0;
  bool holdRefresh = false, rejectIssue = false, wrongResolutionDigest = false;
  Future<void> Function()? beforeResolution;
  final closures = <String>{};
  bool replayCachedChallenge = false;
  Map<String, Object?>? lastChallenge;
  String? issuance;
  final calls = <Map<String, Object?>>[],
      receipts = <String, Map<String, Object?>>{};
  String nonce = paidEncode(List.filled(32, 3));
  @override
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    validatePaidCommand(command);
    if (!isCurrent()) throw StateError('stale scope');
    calls.add(Map.unmodifiable(command));
    switch (command['action']) {
      case 'license.status':
        return {
          'schema': 1,
          'targetBinding': fixture.scope.targetBinding,
          'device': fixture.public.device,
          'registration': registered ? 'registered' : 'absent',
          'deviceRevision': registered ? 1 : null,
          'revision': revision,
          'issuance': issuance,
          'reason':
              registered
                  ? (issuance == null ? 'license_absent' : 'license_active')
                  : 'device_absent',
        };
      case 'license.eligibility':
        final issue = revision == 0 || command['order'] == 'newPaidOrder';
        return {
          'schema': 1,
          'targetBinding': fixture.scope.targetBinding,
          'device': fixture.public.device,
          'order': command['order'],
          'deviceRevision': registered ? 1 : null,
          'revision': revision,
          'issuance': issuance,
          'decision':
              !registered || holdRefresh
                  ? 'hold'
                  : issue
                  ? 'issue'
                  : 'refresh',
          'reason':
              !registered
                  ? 'device_not_registered'
                  : holdRefresh
                  ? 'refresh_not_due'
                  : issue
                  ? 'new_paid_period'
                  : 'refresh_ready',
          'refreshAt': registered && holdRefresh ? 20000 : null,
        };
      case 'license.resolve':
        final intent = Map<String, Object?>.from(command['intent'] as Map),
            request = intent['request'] as String;
        final response = receipts[request];
        if (response == null) closures.add(request);
        if (beforeResolution != null) await beforeResolution!();
        return {
          'schema': 1,
          'targetBinding': fixture.scope.targetBinding,
          'device': fixture.public.device,
          'request': request,
          'intentDigest':
              wrongResolutionDigest
                  ? 'f' * 64
                  : paidHash(
                    paidCanonicalJson({
                      'actor': scope.actor,
                      ...fixture.scope.toJson(),
                      'intent': intent,
                    }),
                  ),
          'status': response == null ? 'closed_without_commit' : 'committed',
          'response': response,
          'closedAt': response == null ? 10000 : null,
        };
      case 'license.challenge':
        if (replayCachedChallenge && lastChallenge != null) {
          return lastChallenge!;
        }
        final intent = Map<String, Object?>.from(command['intent'] as Map);
        proofs++;
        nonce = command['nonce'] as String;
        final message =
            'CaveCloudDeviceProof/v1\u0000${paidCanonicalJson({'schema': 1, ...fixture.scope.toJson(), 'actor': scope.actor, 'device': fixture.public.device, 'challenge': nonce, 'issuedAt': 10000, 'expiresAt': 11000, 'intentDigest': paidHash(paidCanonicalJson(intent))})}';
        if (replaceDuringChallenge) sessionGeneration = 'session2';
        return lastChallenge = {
          'schema': 1,
          'targetBinding': fixture.scope.targetBinding,
          'device': fixture.public.device,
          'challenge': nonce,
          'issuedAt': 10000,
          'expiresAt': 11000,
          'message': paidEncode(utf8.encode(message)),
        };
      case 'license.enroll':
        registered = true;
        return {
          'schema': 1,
          'targetBinding': fixture.scope.targetBinding,
          'device': fixture.public.device,
          'deviceRevision': 1,
          'registration': 'registered',
          'replayed': false,
        };
      case 'license.issue':
      case 'license.refresh':
        final request = command['request'] as String;
        if (rejectIssue || closures.contains(request)) {
          throw StateError('canonical uncommitted denial');
        }
        if (!receipts.containsKey(request)) {
          grants++;
          revision++;
          issuance = request;
          receipts[request] = {
            'schema': 1,
            'targetBinding': fixture.scope.targetBinding,
            'device': fixture.public.device,
            'issuance': request,
            'revision': revision,
            'replayed': false,
          };
        }
        if (loseIssueReply) {
          loseIssueReply = false;
          throw StateError('lost exact committed reply');
        }
        return {
          ...receipts[request]!,
          if (wrongReference) 'issuance': 'foreign',
          if (wrongRevision) 'revision': 999,
        };
      case 'license.deliver':
        return fixture.delivery(
          revision: revision,
          issuance: command['issuance'] as String,
          nonce: nonce,
        );
      default:
        throw StateError('unsupported fixture action');
    }
  }
}

void main() {
  late Fixture f;
  late _Server server;
  late CloudPaidDelivery delivery;
  late CloudCommercialScope scope;
  setUp(() async {
    f = Fixture();
    await f.init();
    server = _Server(f);
    scope = CloudCommercialScope(
      actor: 'accounts:owner',
      role: 'owner',
      organization: f.scope.organization,
      product: f.scope.product,
      instance: f.scope.instance,
      targetBinding: f.scope.targetBinding,
    );
    delivery = CloudPaidDelivery(
      trust: f.trust,
      store: f.store,
      authority: f.authority,
      gateway: server,
    );
  });
  test(
    'explicit enroll, issue and fresh deliver activate only after signed receipt',
    () async {
      expect(
        await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true),
        isNotNull,
      );
      expect(f.store.record!.attempt, isNull);
      expect(
        await delivery.issue(
          scope,
          request: 'issue1',
          order: 'paidOrder',
          expectedRevision: 0,
          isCurrent: () => true,
        ),
        isNotNull,
      );
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect(
        await delivery.deliver(
          scope,
          issuance: 'issue1',
          isCurrent: () => true,
        ),
        isTrue,
      );
      expect(await f.authority.allowsEmployeeAddition(1), isTrue);
      expect(server.grants, 1);
      expect(
        (await delivery.status(scope, isCurrent: () => true))!.revision,
        1,
      );
      expect((await delivery.inspect(scope)).pendingIntent, isNull);
    },
  );
  test(
    'issue before enrollment never prepares a key or poisons durable enrollment',
    () async {
      final before = f.store.record!.version;
      expect(
        await delivery.issue(
          scope,
          request: 'issue1',
          order: 'paidOrder',
          expectedRevision: 0,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(f.store.record!.version, before);
      expect(f.store.record!.attempt, isNull);
      expect(server.grants, 0);
      expect(
        await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true),
        isNotNull,
      );
    },
  );
  test(
    'unknown committed issue resumes identical intent with fresh proof, once',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      server.loseIssueReply = true;
      expect(
        await delivery.issue(
          scope,
          request: 'issue1',
          order: 'paidOrder',
          expectedRevision: 0,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(delivery.unknown, isTrue);
      expect(server.grants, 1);
      final prior = paidCanonicalJson(f.store.record!.attempt),
          firstProof = server.proofs;
      expect(
        await delivery.issue(
          scope,
          request: 'replacement',
          order: 'paidOrder',
          expectedRevision: 1,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(paidCanonicalJson(f.store.record!.attempt), prior);
      final reopened = CloudPaidDelivery(
        trust: f.trust,
        store: f.store,
        authority: f.authority,
        gateway: server,
      );
      expect(await reopened.resume(scope, isCurrent: () => true), isNotNull);
      expect(server.grants, 1);
      expect(server.proofs, firstProof + 1);
      expect(f.store.record!.attempt, isNull);
      final posted =
          server.calls.where((c) => c['action'] == 'license.issue').toList();
      expect(posted.map((c) => c['request']).toSet(), {'issue1'});
      expect(
        posted.every(
          (c) => c['expectedRevision'] == 0 && c['order'] == 'paidOrder',
        ),
        isTrue,
      );
      expect(jsonEncode(f.store.record!.receipt), isNot(contains('signature')));
      expect(jsonEncode(f.store.record!.receipt), isNot(contains('challenge')));
    },
  );
  for (final wrong in ['reference', 'revision']) {
    test(
      'wrong immutable $wrong leaves same request held and grants no local access',
      () async {
        await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
        server.wrongReference = wrong == 'reference';
        server.wrongRevision = wrong == 'revision';
        expect(
          await delivery.issue(
            scope,
            request: 'issue1',
            order: 'paidOrder',
            expectedRevision: 0,
            isCurrent: () => true,
          ),
          isNull,
        );
        expect(delivery.unknown, isTrue);
        expect(f.store.record!.attempt!['request'], 'issue1');
        expect(await f.authority.allowsEmployeeAddition(1), isFalse);
        server.wrongReference = false;
        server.wrongRevision = false;
        expect(await delivery.resume(scope, isCurrent: () => true), isNotNull);
        expect(server.grants, 1);
      },
    );
  }
  test(
    'known current revision conflict is rejected before retaining a new intent',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      server.revision = 5;
      server.issuance = 'other';
      expect(
        await delivery.issue(
          scope,
          request: 'issue1',
          order: 'paidOrder',
          expectedRevision: 0,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(f.store.record!.attempt, isNull);
      expect(server.grants, 0);
    },
  );
  test(
    'session replacement after challenge cannot dispatch the operation',
    () async {
      server.replaceDuringChallenge = true;
      expect(
        await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true),
        isNull,
      );
      expect(server.calls.any((c) => c['action'] == 'license.enroll'), isFalse);
      expect(f.store.record!.attempt!['request'], 'enroll1');
    },
  );
  test(
    'another actor cannot consume retained unknown request or create a replacement',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      server.loseIssueReply = true;
      await delivery.issue(
        scope,
        request: 'issue1',
        order: 'paidOrder',
        expectedRevision: 0,
        isCurrent: () => true,
      );
      final another = CloudCommercialScope(
            actor: 'accounts:other',
            role: 'owner',
            organization: scope.organization,
            product: scope.product,
            instance: scope.instance,
            targetBinding: scope.targetBinding,
          ),
          before = server.calls.length;
      expect((await delivery.inspect(another)).heldForAnotherActor, isTrue);
      expect(await delivery.resume(another, isCurrent: () => true), isNull);
      expect(
        await delivery.issue(
          another,
          request: 'other',
          order: 'paidOrder',
          expectedRevision: 1,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(server.calls.length, before);
      expect(f.store.record!.attempt!['actor'], scope.actor);
    },
  );
  test(
    'read-only status and inspection never create a key or grant authority',
    () async {
      final before = f.store.record!.version;
      final status = await delivery.status(scope, isCurrent: () => true);
      expect(status!.registration, CloudPaidDeviceRegistration.absent);
      expect(status.mayEnroll, isTrue);
      expect(f.store.record!.version, before);
      expect(f.store.record!.attempt, isNull);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      f.store.record = null;
      expect(await delivery.status(scope, isCurrent: () => true), isNull);
      expect(f.store.record, isNull);
    },
  );
  test(
    'configured consumer role does not grant enrollment authority to viewer',
    () async {
      final viewer = CloudCommercialScope(
        actor: scope.actor,
        role: 'viewer',
        organization: scope.organization,
        product: scope.product,
        instance: scope.instance,
        targetBinding: scope.targetBinding,
      );
      expect(
        await delivery.enroll(
          viewer,
          request: 'enroll1',
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(server.calls, isEmpty);
    },
  );
  test(
    'old challenge and signed delivery cannot establish freshness after reboot',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      await delivery.issue(
        scope,
        request: 'issue1',
        order: 'paidOrder',
        expectedRevision: 0,
        isCurrent: () => true,
      );
      expect(
        await delivery.deliver(
          scope,
          issuance: 'issue1',
          isCurrent: () => true,
        ),
        isTrue,
      );
      final version = f.store.record!.version,
          posted =
              server.calls
                  .where((c) => c['action'] == 'license.deliver')
                  .length;
      f.store.sample = CloudPaidClockSample(
        boot: '11234567-89ab-cdef-0123-456789abcdef',
        continuousMs: 5,
      );
      server.replayCachedChallenge = true;
      expect(
        await delivery.deliver(
          scope,
          issuance: 'issue1',
          isCurrent: () => true,
        ),
        isFalse,
      );
      expect(f.store.record!.version, version);
      expect(
        server.calls.where((c) => c['action'] == 'license.deliver').length,
        posted,
      );
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      server.replayCachedChallenge = false;
      expect(
        await delivery.deliver(
          scope,
          issuance: 'issue1',
          isCurrent: () => true,
        ),
        isTrue,
      );
      expect(await f.authority.allowsEmployeeAddition(1), isTrue);
    },
  );
  test(
    'new paid period uses authoritative issue while retained old head does not imply refresh',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      await delivery.issue(
        scope,
        request: 'old1',
        order: 'paidOrder',
        expectedRevision: 0,
        isCurrent: () => true,
      );
      final eligible = await delivery.eligibility(
        scope,
        order: 'newPaidOrder',
        isCurrent: () => true,
      );
      expect(eligible!.decision, CloudPaidEligibilityDecision.issue);
      expect(eligible.revision, 1);
      final before = f.store.record!.version;
      expect(
        await delivery.issue(
          scope,
          request: 'wrongRefresh',
          order: 'newPaidOrder',
          expectedRevision: 1,
          refresh: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(f.store.record!.version, before);
      expect(f.store.record!.attempt, isNull);
      expect(
        await delivery.issue(
          scope,
          request: 'new1',
          order: 'newPaidOrder',
          expectedRevision: 1,
          isCurrent: () => true,
        ),
        isNotNull,
      );
      expect(server.grants, 2);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
    },
  );
  test(
    'early refresh hold is read-only and does not poison the saved request',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      await delivery.issue(
        scope,
        request: 'issue1',
        order: 'paidOrder',
        expectedRevision: 0,
        isCurrent: () => true,
      );
      server.holdRefresh = true;
      final before = f.store.record!.version, proofs = server.proofs;
      final eligible = await delivery.eligibility(
        scope,
        order: 'paidOrder',
        isCurrent: () => true,
      );
      expect(eligible!.reason, 'refresh_not_due');
      expect(eligible.refreshAt, 20000);
      expect(
        await delivery.issue(
          scope,
          request: 'refresh1',
          order: 'paidOrder',
          expectedRevision: 1,
          refresh: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(f.store.record!.version, before);
      expect(f.store.record!.attempt, isNull);
      expect(server.proofs, proofs);
    },
  );
  test(
    'canonical closure durably resolves only original saved attempt and rejects a late old finish',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      server.rejectIssue = true;
      expect(
        await delivery.issue(
          scope,
          request: 'closed1',
          order: 'paidOrder',
          expectedRevision: 0,
          isCurrent: () => true,
        ),
        isNull,
      );
      final old = f.store.record!,
          intent = Map<String, Object?>.from(old.attempt!);
      final resolution = await delivery.resolveSaved(
        scope,
        acknowledged: true,
        isCurrent: () => true,
      );
      expect(resolution!.status, CloudPaidResolutionStatus.closedWithoutCommit);
      expect(f.store.record!.attempt, isNull);
      expect(f.store.record!.receipt!['response'], isNull);
      expect(f.store.record!.receipt!['resolution'], resolution.toJson());
      expect(
        await f.store.finishOperation(old, intent, {'forged': 'late'}),
        isFalse,
      );
      server.rejectIssue = false;
      final calls = server.calls.length;
      expect(
        await delivery.issue(
          scope,
          request: 'closed1',
          order: 'paidOrder',
          expectedRevision: 0,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(
        server.calls.length,
        calls,
        reason: 'same closed request cannot be redispatched',
      );
      expect(
        await delivery.issue(
          scope,
          request: 'explicitNew1',
          order: 'paidOrder',
          expectedRevision: 0,
          isCurrent: () => true,
        ),
        isNotNull,
      );
      expect(server.grants, 1);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
    },
  );
  test(
    'known committed lost reply resolves original result without another grant or automatic delivery',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      server.loseIssueReply = true;
      await delivery.issue(
        scope,
        request: 'issue1',
        order: 'paidOrder',
        expectedRevision: 0,
        isCurrent: () => true,
      );
      final result = await delivery.resolveSaved(
        scope,
        acknowledged: true,
        isCurrent: () => true,
      );
      expect(result!.status, CloudPaidResolutionStatus.committed);
      expect(result.response!['issuance'], 'issue1');
      expect(server.grants, 1);
      expect(f.store.record!.attempt, isNull);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
    },
  );
  test(
    'wrong resolution binding or replaced actor cannot erase uncertainty',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      server.rejectIssue = true;
      await delivery.issue(
        scope,
        request: 'closed1',
        order: 'paidOrder',
        expectedRevision: 0,
        isCurrent: () => true,
      );
      final original = paidCanonicalJson(f.store.record!.attempt);
      server.wrongResolutionDigest = true;
      expect(
        await delivery.resolveSaved(
          scope,
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(paidCanonicalJson(f.store.record!.attempt), original);
      final calls = server.calls.length;
      final other = CloudCommercialScope(
        actor: 'accounts:other',
        role: 'owner',
        organization: scope.organization,
        product: scope.product,
        instance: scope.instance,
        targetBinding: scope.targetBinding,
      );
      expect(
        await delivery.resolveSaved(
          other,
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(server.calls.length, calls);
      expect(paidCanonicalJson(f.store.record!.attempt), original);
    },
  );
  test(
    'root epoch change during resolution holds the exact pending request',
    () async {
      await delivery.enroll(scope, request: 'enroll1', isCurrent: () => true);
      server.rejectIssue = true;
      await delivery.issue(
        scope,
        request: 'closed1',
        order: 'paidOrder',
        expectedRevision: 0,
        isCurrent: () => true,
      );
      server.beforeResolution = () => f.authority.pause();
      expect(
        await delivery.resolveSaved(
          scope,
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(f.store.record!.attempt!['request'], 'closed1');
      server.beforeResolution = null;
      expect(
        await delivery.resolveSaved(
          scope,
          acknowledged: true,
          isCurrent: () => true,
        ),
        isNotNull,
      );
      expect(f.store.record!.attempt, isNull);
    },
  );
}
