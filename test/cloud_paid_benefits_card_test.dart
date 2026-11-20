import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_journey.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_authority.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_delivery.dart';
import 'package:cave_restaurants/core/services/cloud_paid_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_paid_benefits_card.dart';
import 'fixtures/cloud_paid_native_fixture.dart';
import 'cloud_commercial_journey_card_test.dart' as commercial;

class UnsupportedStore extends PaidFixtureStore {
  @override
  Future<CloudPaidDeviceRecord?> readActive(
    String targetBinding,
    String product,
  ) async => throw UnsupportedError('No qualified native signing profile');
}

class BillingGateway extends commercial.Gateway {
  BillingGateway() {
    active = true;
    payments['paid_order'] = payment('paid_order', paid: true);
  }
  bool mismatchPrice = false, fullOffline = false;
  int start = 0, end = 100000, at = 10010;
  String paidOrder = 'paid_order';
  @override
  Map<String, Object?> subscription() {
    final row = super.subscription();
    row['capabilities'] = [
      {'id': 'cashiers', 'kind': 'quantity', 'unit': 'employees'},
      if (fullOffline)
        {'id': cloudFullOfflineCapability, 'kind': 'feature', 'unit': null},
    ];
    if (fullOffline) {
      (row['plan'] as Map)['features'] = [cloudFullOfflineCapability];
      (row['entitlement'] as Map)['features'] = [cloudFullOfflineCapability];
    }
    (row['plan'] as Map)['limits'] = {'cashiers': 2};
    (row['payment'] as Map).addAll(<String, Object?>{
      'start': start,
      'end': end,
      'order': paidOrder,
    });
    (row['entitlement'] as Map).addAll(<String, Object?>{
      'limits': {'cashiers': 2},
      'paidUntil': end,
      'evaluatedAt': at,
    });
    return row;
  }

  @override
  Map<String, Object?> payment(
    String order, {
    String? previousOrder,
    bool paid = false,
  }) {
    final row = super.payment(order, previousOrder: previousOrder, paid: paid);
    row.addAll(<String, Object?>{
      'coverageStart': start,
      'coverageEnd': end,
      'createdAt': 0,
      'checkoutExpiresAt': 100000,
    });
    return row;
  }

  @override
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    final row = await super.command(scope, command, isCurrent: isCurrent);
    if (mismatchPrice && command['action'] == 'payment.detail') {
      (row['price'] as Map)['amount'] = 999;
    }
    return row;
  }
}

class PaidServer implements CloudPaidGateway {
  PaidServer(this.fixture);
  final Fixture fixture;
  @override
  String? sessionGeneration = 'session1';
  bool registered = false,
      loseIssueReply = false,
      wrongReference = false,
      wrongRevision = false,
      replaceDuringChallenge = false,
      rejectIssue = false,
      fullOffline = false;
  int revision = 0, grants = 0, proofs = 0, now = 10000;
  final seriesOrders = <String>{};
  final issuedAtByOrder = <String, int>{}, closures = <String, String>{};
  String? headOrder;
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
        final order = command['order'] as String;
        final known = seriesOrders.contains(order),
            refreshAt = (issuedAtByOrder[order] ?? now) + 9000;
        final decision =
            !registered
                ? 'hold'
                : !known
                ? 'issue'
                : headOrder != order
                ? 'hold'
                : now < refreshAt
                ? 'hold'
                : 'refresh';
        final reason =
            !registered
                ? 'device_not_registered'
                : !known
                ? 'new_paid_period'
                : headOrder != order
                ? 'coverage_superseded'
                : now < refreshAt
                ? 'refresh_not_due'
                : 'refresh_ready';
        return {
          'schema': 1,
          'targetBinding': fixture.scope.targetBinding,
          'device': fixture.public.device,
          'order': order,
          'deviceRevision': registered ? 1 : null,
          'revision': registered ? revision : 0,
          'issuance': registered ? issuance : null,
          'decision': decision,
          'reason': reason,
          'refreshAt': reason == 'refresh_not_due' ? refreshAt : null,
        };
      case 'license.resolve':
        final intent = Map<String, Object?>.from(command['intent'] as Map),
            key = intent['request'] as String;
        final digest = paidHash(
          paidCanonicalJson({
            'actor': scope.actor,
            ...fixture.scope.toJson(),
            'intent': intent,
          }),
        );
        final response = receipts[key];
        if (response == null) {
          final old = closures[key];
          if (old != null && old != digest) {
            throw StateError('Conflicting exact resolution');
          }
          closures[key] = digest;
        }
        return {
          'schema': 1,
          'targetBinding': fixture.scope.targetBinding,
          'request': key,
          'device': fixture.public.device,
          'intentDigest': digest,
          'status': response == null ? 'closed_without_commit' : 'committed',
          'response': response,
          'closedAt': response == null ? now : null,
        };
      case 'license.challenge':
        final intent = Map<String, Object?>.from(command['intent'] as Map);
        proofs++;
        nonce = command['nonce'] as String;
        final message =
            'CaveCloudDeviceProof/v1\u0000${paidCanonicalJson({'schema': 1, ...fixture.scope.toJson(), 'actor': scope.actor, 'device': fixture.public.device, 'challenge': nonce, 'issuedAt': now, 'expiresAt': now + 1000, 'intentDigest': paidHash(paidCanonicalJson(intent))})}';
        if (replaceDuringChallenge) sessionGeneration = 'session2';
        return {
          'schema': 1,
          'targetBinding': fixture.scope.targetBinding,
          'device': fixture.public.device,
          'challenge': nonce,
          'issuedAt': now,
          'expiresAt': now + 1000,
          'message': paidEncode(utf8.encode(message)),
        };
      case 'license.enroll':
        if (closures.containsKey(command['request'])) {
          throw StateError('Closed exact request');
        }
        registered = true;
        return receipts[command['request'] as String] = {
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
        if (closures.containsKey(request) || rejectIssue) {
          throw StateError('Fictional rejected exact issuance');
        }
        if (command['action'] == 'license.refresh' &&
            !seriesOrders.contains(command['order'])) {
          throw StateError('No issuance for selected paid period');
        }
        if (!receipts.containsKey(request)) {
          seriesOrders.add(command['order'] as String);
          headOrder = command['order'] as String;
          issuedAtByOrder[headOrder!] = now;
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
          observedAt: now + 10,
          leasePayload: fixture.payload(
            revision: revision,
            issuedAt: now,
            expiresAt: now + 10000,
            offlineUntil: now + 20000,
          )..['features'] = [if (fullOffline) cloudFullOfflineCapability],
        );
      default:
        throw StateError('unsupported fixture action');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Fixture f;
  late PaidServer server;
  late BillingGateway billing;
  late CloudCommercialJourney journey;
  late CloudPaidDelivery delivery;
  late Directory directory;
  bool localCurrent = true;
  CloudCommercialScope scope([
    String actor = 'accounts:owner',
    String role = 'owner',
  ]) => CloudCommercialScope(
    actor: actor,
    role: role,
    organization: 'org',
    product: 'restaurants',
    instance: 'register',
    targetBinding: 'a' * 64,
  );
  setUp(() async {
    f = Fixture(
      scope: CloudPaidScope(
        targetBinding: 'a' * 64,
        organization: 'org',
        product: 'restaurants',
        instance: 'register',
      ),
    );
    await f.init();
    server = PaidServer(f);
    billing = BillingGateway();
    directory = await Directory.systemTemp.createTemp('paid_ui_');
    journey = CloudCommercialJourney(
      scope: scope(),
      gateway: billing,
      intents: FileCloudCommercialIntentStore(
        File('${directory.path}/billing.json'),
        targetBinding: 'a' * 64,
      ),
      now: () => DateTime.fromMillisecondsSinceEpoch(billing.at, isUtc: true),
    );
    delivery = CloudPaidDelivery(
      trust: f.trust,
      store: f.store,
      authority: f.authority,
      gateway: server,
    );
    localCurrent = true;
    CloudCommercialSubscription.parse(
      billing.subscription(),
      scope(),
      journey.now(),
    );
    CloudCommercialPayment.parse(billing.payments['paid_order'], scope());
    await journey.refresh();
    expect(journey.failed, isFalse);
  });
  tearDown(() async {
    journey.dispose();
    await directory.delete(recursive: true);
  });
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump();
      if (find.byType(LinearProgressIndicator).evaluate().isEmpty) {
        await tester.pumpAndSettle();
        return;
      }
    }
    throw StateError('Paid UI action did not complete');
  }

  Future<void> mount(
    WidgetTester tester, {
    String language = 'en',
    CloudPaidAuthority? authority,
    CloudCommercialJourney? workflow,
    Key? key,
    Object? contextKey,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloudPaidBenefitsCard(
              key: key,
              authority: authority ?? f.authority,
              delivery: delivery,
              journey: workflow ?? journey,
              sessionGeneration: (workflow ?? journey).sessionGeneration,
              organizationName: 'Fictional Cave Team',
              employeeCount: () async => 1,
              localContextCurrent: () => localCurrent,
              localContextKey: contextKey,
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pump(const Duration(milliseconds: 20));
    await settle(tester);
  }

  Future<void> confirm(WidgetTester tester) async {
    await tap(tester, 'paid-access-confirm');
  }

  Future<void> enroll(WidgetTester tester) async {
    await tap(tester, 'paid-access-enroll');
    expect(find.byType(AlertDialog), findsOneWidget);
    await confirm(tester);
    expect(server.registered, isTrue);
  }

  Future<void> selectPayment(WidgetTester tester) async {
    final picker = find.byWidgetPredicate(
      (w) => w is DropdownButtonFormField<String>,
    );
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fictional Standard · paid_order').last);
    await tester.pumpAndSettle();
    await tap(tester, 'paid-access-eligibility');
  }

  testWidgets(
    'disabled composition keeps permanent free allowance and performs no native or payment calls',
    (tester) async {
      final before = f.store.calls;
      await mount(tester, authority: CloudPaidAuthority.disabled());
      expect(f.store.calls, before);
      expect(server.calls, isEmpty);
      expect(find.textContaining('1 permanent free employee'), findsOneWidget);
      expect(find.byKey(const Key('paid-access-enroll')), findsNothing);
      expect(
        find.textContaining('not enabled in this edition'),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'unqualified native custody shows unavailable activation and offers no write dispatch',
    (tester) async {
      final authority = CloudPaidAuthority(
        trust: f.trust,
        store: UnsupportedStore(),
        product: f.scope.product,
      );
      await mount(tester, authority: authority);
      expect(
        find.text('Additional employee activation unavailable'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('paid-access-enroll')))
            .onPressed,
        isNull,
      );
      expect(server.calls, isEmpty);
    },
  );
  testWidgets(
    'explicit reviewed settled plan grants no seats until actual signed installation; freshness expires without IO',
    (tester) async {
      await mount(tester);
      expect(server.calls, isEmpty);
      await enroll(tester);
      await selectPayment(tester);
      await tap(tester, 'paid-access-issue');
      expect(find.text('123.45 USD'), findsOneWidget);
      expect(find.textContaining('2 total employees'), findsOneWidget);
      expect(find.textContaining('UTC'), findsOneWidget);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      await confirm(tester);
      expect(server.grants, 1);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      await tap(tester, 'paid-access-install');
      await confirm(tester);
      expect(find.text('Employee allowance active'), findsOneWidget);
      expect(find.text('1 / 2 active employees'), findsOneWidget);
      expect(await f.authority.allowsEmployeeAddition(1), isTrue);
      final nativeCalls = f.store.calls, wireCalls = server.calls.length;
      await tester.pump(const Duration(seconds: 21));
      expect(find.text('Check employee allowance'), findsOneWidget);
      expect(find.text('Employee allowance active'), findsNothing);
      expect(f.store.calls, nativeCalls);
      expect(server.calls.length, wireCalls);
    },
  );

  testWidgets(
    'full offline plan can issue and deliver the signed feature through the real Settings flow',
    (tester) async {
      billing.fullOffline = true;
      server.fullOffline = true;
      await tester.runAsync(journey.refresh);
      await mount(tester);
      await enroll(tester);
      await selectPayment(tester);
      await tap(tester, 'paid-access-issue');
      expect(
        find.textContaining('Includes lifetime analytics'),
        findsOneWidget,
      );
      expect(await f.authority.allowsFullOffline(), isFalse);
      await confirm(tester);
      expect(server.grants, 1);
      expect(await f.authority.allowsFullOffline(), isFalse);
      await tap(tester, 'paid-access-install');
      await confirm(tester);
      expect(
        find.byKey(const Key('paid-full-offline-benefits')),
        findsOneWidget,
      );
      expect(await f.authority.allowsFullOffline(), isTrue);
    },
  );

  testWidgets(
    'new paid coverage can prepare a second issuance while the previous device head remains retained',
    (tester) async {
      await mount(tester);
      await enroll(tester);
      await selectPayment(tester);
      await tap(tester, 'paid-access-issue');
      await confirm(tester);
      await tap(tester, 'paid-access-install');
      await confirm(tester);
      expect(server.grants, 1);
      final previousIssuance = server.issuance;
      billing.start = 100000;
      billing.end = 200000;
      billing.at = 100010;
      billing.paidOrder = 'renewed_order';
      server.now = 100000;
      billing.payments['renewed_order'] = billing.payment(
        'renewed_order',
        paid: true,
      );
      await tester.runAsync(journey.refresh);
      await tap(tester, 'paid-access-check');
      expect(server.issuance, previousIssuance);
      final picker = find.byWidgetPredicate(
        (w) => w is DropdownButtonFormField<String>,
      );
      await tester.ensureVisible(picker);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fictional Standard · renewed_order').last);
      await tester.pumpAndSettle();
      await tap(tester, 'paid-access-eligibility');
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('paid-access-issue')))
            .onPressed,
        isNotNull,
      );
      await tap(tester, 'paid-access-issue');
      await confirm(tester);
      expect(server.grants, 2);
      final issue = server.calls.lastWhere(
        (call) => call['action'] == 'license.issue',
      );
      expect(issue['order'], 'renewed_order');
      expect(issue['expectedRevision'], 1);
      expect(
        server.calls.where((call) => call['action'] == 'license.refresh'),
        isEmpty,
      );
      await tap(tester, 'paid-access-install');
      await confirm(tester);
      expect(find.text('Employee allowance active'), findsOneWidget);
      expect(f.store.record!.state!['revision'], 2);
    },
  );
  testWidgets(
    'unverified provider success is excluded and cannot issue an allowance',
    (tester) async {
      final raw = billing.payments['paid_order']!;
      raw['paymentState'] = 'unverified';
      (raw['provider'] as Map)['paymentVerified'] = false;
      (raw['provider'] as Map)['settlementQualified'] = false;
      await tester.runAsync(journey.refresh);
      await mount(tester);
      await enroll(tester);
      expect(find.textContaining('No current settled payment'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('paid-access-issue')))
            .onPressed,
        isNull,
      );
      expect(server.grants, 0);
    },
  );
  testWidgets(
    'lost issue reply survives remount and explicit exact retry confirms one immutable grant',
    (tester) async {
      await mount(tester);
      await enroll(tester);
      await selectPayment(tester);
      server.loseIssueReply = true;
      await tap(tester, 'paid-access-issue');
      await confirm(tester);
      expect(server.grants, 1);
      final saved = paidCanonicalJson(f.store.record!.attempt);
      expect(find.textContaining('saved request needs review'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      delivery = CloudPaidDelivery(
        trust: f.trust,
        store: f.store,
        authority: f.authority,
        gateway: server,
      );
      await mount(tester, key: const Key('reopened'));
      expect(server.grants, 1);
      expect(paidCanonicalJson(f.store.record!.attempt), saved);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('paid-access-issue')))
            .onPressed,
        isNull,
      );
      await tap(tester, 'paid-access-retry');
      expect(
        find.textContaining(f.store.record!.attempt!['request'] as String),
        findsOneWidget,
      );
      await confirm(tester);
      expect(server.grants, 1);
      expect(f.store.record!.attempt, isNull);
      final issues =
          server.calls.where((c) => c['action'] == 'license.issue').toList();
      expect(issues.length, 2);
      expect(issues[0]['request'], issues[1]['request']);
      expect(issues[0]['expectedRevision'], issues[1]['expectedRevision']);
    },
  );
  testWidgets(
    'early refresh is held until authoritative eligibility permits the same paid period refresh',
    (tester) async {
      await mount(tester);
      await enroll(tester);
      await selectPayment(tester);
      await tap(tester, 'paid-access-issue');
      await confirm(tester);
      await tap(tester, 'paid-access-eligibility');
      expect(find.textContaining('A refresh is not due yet'), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const Key('paid-access-refresh')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('paid-access-issue')))
            .onPressed,
        isNull,
      );
      server.now = 19000;
      await tap(tester, 'paid-access-eligibility');
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const Key('paid-access-refresh')),
            )
            .onPressed,
        isNotNull,
      );
      await tap(tester, 'paid-access-refresh');
      await confirm(tester);
      expect(server.grants, 2);
      expect(
        server.calls.where((c) => c['action'] == 'license.refresh'),
        hasLength(1),
      );
      expect(
        billing.calls.where(
          (c) => [
            'payment.prepare',
            'payment.prepareRenewal',
            'payment.checkout',
          ].contains(c['action']),
        ),
        isEmpty,
      );
    },
  );
  testWidgets(
    'committed unknown request resolves durably without retrying issuance or granting capacity',
    (tester) async {
      await mount(tester);
      await enroll(tester);
      await selectPayment(tester);
      server.loseIssueReply = true;
      await tap(tester, 'paid-access-issue');
      await confirm(tester);
      final request = f.store.record!.attempt!['request'];
      expect(server.grants, 1);
      await tap(tester, 'paid-access-resolve');
      expect(find.textContaining('$request'), findsOneWidget);
      await confirm(tester);
      expect(
        find.textContaining('server confirmed the original request'),
        findsOneWidget,
      );
      expect(
        server.calls.where((c) => c['action'] == 'license.issue'),
        hasLength(1),
      );
      expect(f.store.record!.attempt, isNull);
      expect(server.grants, 1);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
    },
  );
  testWidgets(
    'rejected saved request closes only by authenticated terminal resolution; a new explicit attempt gets a different key',
    (tester) async {
      await mount(tester);
      await enroll(tester);
      await selectPayment(tester);
      server.rejectIssue = true;
      await tap(tester, 'paid-access-issue');
      await confirm(tester);
      final original = Map<String, Object?>.from(f.store.record!.attempt!);
      expect(server.grants, 0);
      await tap(tester, 'paid-access-resolve');
      await confirm(tester);
      expect(
        find.textContaining('closed without being applied'),
        findsOneWidget,
      );
      expect(f.store.record!.attempt, isNull);
      expect(server.closures.containsKey(original['request']), isTrue);
      expect(server.grants, 0);
      server.rejectIssue = false;
      await tap(tester, 'paid-access-eligibility');
      await tap(tester, 'paid-access-issue');
      await confirm(tester);
      expect(server.grants, 1);
      final sends =
          server.calls.where((c) => c['action'] == 'license.issue').toList();
      expect(sends, hasLength(2));
      expect(sends[1]['request'], isNot(sends[0]['request']));
      expect(sends[1]['order'], original['order']);
      expect(sends[1]['expectedRevision'], original['expectedRevision']);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
    },
  );
  testWidgets(
    'another Cave account cannot retry or replace the saved request',
    (tester) async {
      await delivery.enroll(scope(), request: 'enroll1', isCurrent: () => true);
      server.loseIssueReply = true;
      await delivery.issue(
        scope(),
        request: 'issue1',
        order: 'paid_order',
        expectedRevision: 0,
        isCurrent: () => true,
      );
      final saved = paidCanonicalJson(f.store.record!.attempt),
          count = server.calls.length;
      final other = CloudCommercialJourney(
        scope: scope('accounts:other'),
        gateway: billing,
        intents: FileCloudCommercialIntentStore(
          File('${directory.path}/other.json'),
          targetBinding: 'a' * 64,
        ),
        now: journey.now,
      );
      addTearDown(other.dispose);
      await mount(tester, workflow: other);
      expect(
        find.textContaining('belongs to another Cave account'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('paid-access-retry')))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('paid-access-enroll')))
            .onPressed,
        isNull,
      );
      expect(paidCanonicalJson(f.store.record!.attempt), saved);
      expect(server.calls.length, count);
    },
  );
  testWidgets(
    'local actor context changed during confirmation causes zero dispatch',
    (tester) async {
      await mount(tester);
      await tap(tester, 'paid-access-enroll');
      localCurrent = false;
      await confirm(tester);
      expect(server.calls, isEmpty);
      expect(f.store.record!.attempt, isNull);
      expect(server.registered, isFalse);
    },
  );
  testWidgets(
    'same-ID replacement local session invalidates an old confirmation even when the new owner is allowed',
    (tester) async {
      final prior = Object(), replacement = Object();
      await mount(tester, contextKey: prior);
      await tap(tester, 'paid-access-enroll');
      expect(find.byType(AlertDialog), findsOneWidget);
      await mount(tester, contextKey: replacement);
      await confirm(tester);
      expect(server.calls, isEmpty);
      expect(f.store.record!.attempt, isNull);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'fresh billing terms mismatch cannot display confirmation or dispatch issuance',
    (tester) async {
      await mount(tester);
      await enroll(tester);
      await selectPayment(tester);
      billing.mismatchPrice = true;
      await tap(tester, 'paid-access-issue');
      expect(find.byType(AlertDialog), findsNothing);
      expect(server.grants, 0);
      expect(find.textContaining('cannot currently activate'), findsOneWidget);
    },
  );
  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language narrow layout keeps finite total separate from primary owner and never labels zero unlimited',
      (tester) async {
        tester.view.physicalSize = const Size(380, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            supportedLocales: const [Locale('en'), Locale('ar')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: const Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: CloudEmployeeAllowanceSummary(
                    status: CloudPaidStatus(
                      CloudPaidAccessState.active,
                      paidTotal: 0,
                      expiresAt: 20000,
                      offlineUntil: 30000,
                      validForMs: 100,
                    ),
                    used: 3,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(
          find.textContaining(
            language == 'ar' ? 'الموظفون النشطون: 3 من 1' : '3 / 1',
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            language == 'ar'
                ? 'المالك المحلي الأساسي منفصل'
                : 'primary local owner is separate',
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final operation in ['license.enroll', 'license.issue']) {
    testWidgets(
      'saved $operation cannot offer retry or resolution after the same actor becomes a non-consumer viewer',
      (tester) async {
        if (operation == 'license.issue') {
          await delivery.enroll(
            scope(),
            request: 'enroll1',
            isCurrent: () => true,
          );
          server.loseIssueReply = true;
          await delivery.issue(
            scope(),
            request: 'issue1',
            order: 'paid_order',
            expectedRevision: 0,
            isCurrent: () => true,
          );
        } else {
          server.replaceDuringChallenge = true;
          await delivery.enroll(
            scope(),
            request: 'enroll1',
            isCurrent: () => true,
          );
          server.replaceDuringChallenge = false;
        }
        final retained = paidCanonicalJson(f.store.record!.attempt),
            calls = server.calls.length;
        final viewer = CloudCommercialJourney(
          scope: scope('accounts:owner', 'viewer'),
          gateway: billing,
          intents: FileCloudCommercialIntentStore(
            File('${directory.path}/viewer.json'),
            targetBinding: 'a' * 64,
          ),
          now: journey.now,
        );
        addTearDown(viewer.dispose);
        await mount(tester, workflow: viewer);
        for (final key in ['paid-access-retry', 'paid-access-resolve']) {
          expect(
            tester.widget<OutlinedButton>(find.byKey(Key(key))).onPressed,
            isNull,
          );
        }
        expect(server.calls.length, calls);
        expect(paidCanonicalJson(f.store.record!.attempt), retained);
      },
    );
  }
  testWidgets(
    'reviewed viewer consumer policy keeps exact saved issue recovery available',
    (tester) async {
      await delivery.enroll(scope(), request: 'enroll1', isCurrent: () => true);
      server.loseIssueReply = true;
      await delivery.issue(
        scope(),
        request: 'issue1',
        order: 'paid_order',
        expectedRevision: 0,
        isCurrent: () => true,
      );
      final p = f.trust.policy;
      final viewerTrust = CloudPaidTrust.parse({
        'schema': 1,
        'enabled': true,
        'targetBinding': f.trust.targetBinding,
        'issuer': f.trust.issuer,
        'activeKeyId': f.trust.activeKeyId,
        'keys': [
          for (final e in f.trust.keys.entries)
            {
              'keyId': e.key,
              'algorithm': 'Ed25519',
              'publicKey': paidEncode(e.value),
              'state': 'active',
            },
        ],
        'policy': {
          'revision': p.revision,
          'maxLeaseMs': p.maxLeaseMs,
          'maxOfflineMs': p.maxOfflineMs,
          'refreshBeforeMs': p.refreshBeforeMs,
          'challengeTtlMs': p.challengeTtlMs,
          'maxDevicesPerInstallation': p.maxDevicesPerInstallation,
          'consumerRoles': ['owner', 'billing', 'viewer'],
        },
      });
      delivery = CloudPaidDelivery(
        trust: viewerTrust,
        store: f.store,
        authority: f.authority,
        gateway: server,
      );
      final viewer = CloudCommercialJourney(
        scope: scope('accounts:owner', 'viewer'),
        gateway: billing,
        intents: FileCloudCommercialIntentStore(
          File('${directory.path}/viewer.json'),
          targetBinding: 'a' * 64,
        ),
        now: journey.now,
      );
      addTearDown(viewer.dispose);
      await mount(tester, workflow: viewer);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const Key('paid-access-resolve')),
            )
            .onPressed,
        isNotNull,
      );
      final before =
          server.calls.where((c) => c['action'] == 'license.issue').length;
      await tap(tester, 'paid-access-resolve');
      await confirm(tester);
      expect(f.store.record!.attempt, isNull);
      expect(
        server.calls.where((c) => c['action'] == 'license.issue').length,
        before,
      );
      expect(
        find.textContaining('server confirmed the original request'),
        findsOneWidget,
      );
    },
  );
  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language safe integer lease dates outside DateTime display range do not break the allowance card',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            supportedLocales: const [Locale('en'), Locale('ar')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: const Scaffold(
              body: SingleChildScrollView(
                child: CloudEmployeeAllowanceSummary(
                  status: CloudPaidStatus(
                    CloudPaidAccessState.active,
                    paidTotal: 5,
                    expiresAt: 9007199254740991,
                    offlineUntil: 9007199254740991,
                    validForMs: 100,
                  ),
                  used: 2,
                ),
              ),
            ),
          ),
        );
        expect(
          find.textContaining(
            language == 'en'
                ? 'Date cannot be displayed'
                : 'لا يمكن عرض التاريخ',
          ),
          findsNWidgets(2),
        );
        expect(
          find.textContaining(
            language == 'ar' ? 'الموظفون النشطون: 2 من 5' : '2 / 5',
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
