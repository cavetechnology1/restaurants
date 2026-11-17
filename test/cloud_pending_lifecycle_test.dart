import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_plan_journey.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_plan_http_gateway.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_commercial_status.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_status_http_transport.dart';
// ignore: avoid_relative_lib_imports
import '../lib/features/settings/widgets/cloud_plan_journey_card.dart';

class Sessions implements CloudSessionProvider {
  @override
  String? currentSessionKey = 'session';
  @override
  Future<CloudSessionLease> lease() async => CloudSessionLease(
    token: 'fake',
    issuer: HttpCloudPlanGateway.accountsIssuer,
    audience: 'https://cloud.cave.technology',
    clientId: 'fake',
    sessionKey: currentSessionKey!,
    expiresAt: DateTime.fromMillisecondsSinceEpoch(9000),
  );
}

void main() {
  final wire =
      jsonDecode(
            File('tool/cloud_native_status_fixture.json').readAsStringSync(),
          )
          as Map;
  final b = wire['binding'];
  final binding = CloudProductBinding(
    organization: b['organization'],
    product: b['product'],
    instance: b['instance'],
    subscription: b['subscription'],
  );
  late Sessions sessions;
  late CloudPlanJourney journey;
  late List<Map> calls;
  late bool denyCancel, badPayment;
  Completer<http.Response>? wait;
  late String status;
  setUp(() {
    sessions = Sessions();
    calls = [];
    denyCancel = false;
    badPayment = false;
    wait = null;
    status = 'pending';
    final gateway = HttpCloudPlanGateway(
      prepareEnrollmentAttempt: (binding, plan, revision, load) async => 0,
      origin: Uri.parse('https://cloud.cave.technology'),
      accountsAudience: 'https://cloud.cave.technology',
      accountsClientId: 'fake',
      sessions: sessions,
      now: () => DateTime.fromMillisecondsSinceEpoch(1000),
      httpClient: MockClient((r) async {
        final body = jsonDecode(r.body) as Map;
        calls.add(body);
        final action = body['action'];
        final name =
            r.url.path.endsWith('/entitlement')
                ? status
                : action == 'catalog.cancelPending'
                ? 'cancelPending'
                : action == 'catalog.accept'
                ? 'accepted'
                : 'plans';
        final data = Map<String, dynamic>.from(wire[name]['body']);
        if (action == 'catalog.cancelPending') {
          expect(body['expectedRevision'], 0);
          if (badPayment) data['paymentChanged'] = true;
        }
        return wait?.future ??
            http.Response(
              jsonEncode(data),
              action == 'catalog.cancelPending' && denyCancel ? 503 : 200,
              headers: {
                'content-type': 'application/json',
                'cache-control': 'no-store',
              },
            );
      }),
    );
    journey = CloudPlanJourney(binding: binding, gateway: gateway);
  });
  tearDown(() => journey.dispose());
  test(
    'actual status reconciles pending; cancellation creates no payment or fresh acceptance',
    () async {
      await journey.refreshEnrollment();
      expect(journey.pending, true);
      await journey.cancelPendingEnrollment();
      expect(journey.canceled, true);
      expect(journey.pending, false);
      expect(journey.offlineAvailable, true);
      final count = calls.length;
      await journey.requestPending('standard');
      expect(calls.length, count);
      expect(calls.last['action'], 'catalog.cancelPending');
      expect((calls.last['key'] as String).length, 71);
    },
  );
  test(
    'uncertain cancellation retries exact immutable key and scope',
    () async {
      await journey.refreshEnrollment();
      denyCancel = true;
      await journey.cancelPendingEnrollment();
      expect(journey.cancellationUncertain, true);
      final first = Map.of(calls.last);
      denyCancel = false;
      await journey.cancelPendingEnrollment();
      expect(calls.last, first);
      expect(journey.canceled, true);
    },
  );
  test('paid-effect or malformed cancellation result fails closed', () async {
    await journey.refreshEnrollment();
    badPayment = true;
    await journey.cancelPendingEnrollment();
    expect(journey.canceled, false);
    expect(journey.cancellationUncertain, true);
  });
  test(
    'canceled status after restart cannot re-enroll same immutable request',
    () async {
      status = 'canceled';
      await journey.refreshEnrollment();
      expect(journey.canceled, true);
      final before = calls.length;
      await journey.cancelPendingEnrollment();
      await journey.requestPending('standard');
      expect(calls.length, before);
    },
  );
  test(
    'session loss during cancellation cannot restore canceled state',
    () async {
      await journey.refreshEnrollment();
      wait = Completer<http.Response>();
      final pending = journey.cancelPendingEnrollment();
      await Future<void>.delayed(Duration.zero);
      sessions.currentSessionKey = 'replacement';
      journey.cancel();
      wait!.complete(
        http.Response(
          jsonEncode(wire['cancelPending']['body']),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        ),
      );
      await pending;
      expect(journey.canceled, false);
      expect(journey.pending, false);
      expect(journey.offlineAvailable, true);
    },
  );
  testWidgets(
    'cancel pending requires explicit confirmation and labels exact tenant',
    (tester) async {
      await journey.refreshEnrollment();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudPlanJourneyCard(
                journey: journey,
                sessionGeneration: 'session',
              ),
            ),
          ),
        ),
      );
      final before = calls.length;
      await tester.tap(find.byKey(const Key('cloud-cancel-pending')));
      await tester.pumpAndSettle();
      expect(calls.length, before);
      expect(
        find.textContaining(
          '${binding.organization} / ${binding.product} / ${binding.subscription}',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('cloud-confirm-cancel-pending')));
      await tester.pumpAndSettle();
      expect(journey.canceled, true);
      expect(
        find.textContaining('No payment or refund was performed.'),
        findsOneWidget,
      );
    },
  );
  testWidgets('signout while confirmation is open never sends cancellation', (
    tester,
  ) async {
    await journey.refreshEnrollment();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloudPlanJourneyCard(
              journey: journey,
              sessionGeneration: 'session',
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('cloud-cancel-pending')));
    await tester.pumpAndSettle();
    final before = calls.length;
    sessions.currentSessionKey = null;
    await tester.tap(find.byKey(const Key('cloud-confirm-cancel-pending')));
    await tester.pumpAndSettle();
    expect(calls.length, before);
  });
  testWidgets(
    'actual request confirmation reaches pending then allows cancellation',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudPlanJourneyCard(
                journey: journey,
                sessionGeneration: 'session',
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('cloud-load-plans')));
      await tester.pumpAndSettle();
      final request = find.byKey(const Key('cloud-request-standard'));
      await tester.ensureVisible(request);
      await tester.tap(request);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Request plan'));
      await tester.pumpAndSettle();
      expect(journey.pending, true);
      await tester.ensureVisible(find.byKey(const Key('cloud-cancel-pending')));
      await tester.tap(find.byKey(const Key('cloud-cancel-pending')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('cloud-confirm-cancel-pending')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('cloud-confirm-cancel-pending')));
      await tester.pumpAndSettle();
      expect(journey.canceled, true);
      expect(calls.where((c) => c['action'] == 'catalog.accept').length, 1);
      expect(
        calls.where((c) => c['action'] == 'catalog.cancelPending').length,
        1,
      );
    },
  );
  testWidgets(
    'declining request allows reopening and confirming the same plan',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudPlanJourneyCard(
                journey: journey,
                sessionGeneration: 'session',
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('cloud-load-plans')));
      await tester.pumpAndSettle();
      final request = find.byKey(const Key('cloud-request-standard'));
      await tester.ensureVisible(request);
      await tester.tap(request);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(calls.where((c) => c['action'] == 'catalog.accept'), isEmpty);
      await tester.tap(request);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, 'Request plan'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Request plan'));
      await tester.pumpAndSettle();
      expect(journey.pending, true);
    },
  );
}
