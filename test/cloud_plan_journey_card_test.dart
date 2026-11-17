import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_plan_journey.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_plan_journey_card.dart';

final wire =
    jsonDecode(File('tool/cloud_native_status_fixture.json').readAsStringSync())
        as Map;

class Fake implements CloudPlanGateway {
  @override
  String? sessionGeneration = 'A';
  int requests = 0, lists = 0;
  bool unpublished = false, empty = false;
  @override
  Future<Object?> plans(CloudProductBinding b, CloudPlanOperation op) async {
    lists++;
    if (unpublished) {
      return {
        'product': b.product,
        'revision': null,
        'plans': <Object?>[],
        'availability': 'not_published',
      };
    }
    return {
      ...Map<String, dynamic>.from(wire['plans']['body']),
      if (empty) 'plans': <Object?>[],
    };
  }

  @override
  Future<Object?> requestPending(
    CloudProductBinding b,
    String plan,
    int revision,
    CloudPlanOperation op,
  ) async {
    requests++;
    return wire['accepted']['body'];
  }
}

void main() {
  late Fake gateway;
  late CloudPlanJourney journey;
  setUp(() {
    gateway = Fake();
    final b = wire['binding'] as Map;
    journey = CloudPlanJourney(
      binding: CloudProductBinding(
        subscription: b['subscription'],
        organization: b['organization'],
        product: b['product'],
        instance: b['instance'],
      ),
      gateway: gateway,
    );
  });
  tearDown(() => journey.dispose());
  Future<void> mount(
    WidgetTester t, {
    bool configured = true,
    String session = 'A',
  }) => t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: CloudPlanJourneyCard(
            journey: configured ? journey : null,
            sessionGeneration: session,
          ),
        ),
      ),
    ),
  );
  Future<void> load(WidgetTester t) async {
    await mount(t);
    await t.tap(find.byKey(const Key('cloud-load-plans')));
    await t.pumpAndSettle();
  }

  testWidgets('default is free offline with no login or request', (t) async {
    await mount(t, configured: false);
    expect(
      find.text('Free offline • No Cave account required'),
      findsOneWidget,
    );
    expect(find.byType(OutlinedButton), findsNothing);
    expect(gateway.lists + gateway.requests, 0);
  });
  testWidgets('view then confirm sends one pending request, no activation', (
    t,
  ) async {
    await load(t);
    expect(find.text('1.00 USD · monthly'), findsOneWidget);
    expect(find.text('registers: 2 register'), findsOneWidget);
    await t.tap(find.byKey(const Key('cloud-request-standard')));
    await t.pumpAndSettle();
    expect(gateway.requests, 0);
    expect(
      find.textContaining('Organization: ${journey.binding.organization}'),
      findsOneWidget,
    );
    expect(find.textContaining('Catalog version: 1'), findsOneWidget);
    expect(find.textContaining('Plan reference: standard'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Request plan'));
    await t.pumpAndSettle();
    expect(gateway.requests, 1);
    expect(
      find.text('Plan request pending. No payment or paid activation.'),
      findsOneWidget,
    );
  });
  testWidgets('cancel confirmation does not enroll', (t) async {
    await load(t);
    await t.tap(find.byKey(const Key('cloud-request-standard')));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(gateway.requests, 0);
  });
  testWidgets('account change while confirming cannot enroll', (t) async {
    await load(t);
    await t.tap(find.byKey(const Key('cloud-request-standard')));
    await t.pumpAndSettle();
    gateway.sessionGeneration = 'B';
    await mount(t, session: 'B');
    await t.pumpAndSettle();
    if (find
        .widgetWithText(FilledButton, 'Request plan')
        .evaluate()
        .isNotEmpty) {
      await t.tap(find.widgetWithText(FilledButton, 'Request plan'));
      await t.pumpAndSettle();
    }
    expect(gateway.requests, 0);
  });
  testWidgets('unnotified session change invalidates confirmation', (t) async {
    await load(t);
    await t.tap(find.byKey(const Key('cloud-request-standard')));
    await t.pumpAndSettle();
    gateway.sessionGeneration = 'B';
    await t.tap(find.widgetWithText(FilledButton, 'Request plan'));
    await t.pumpAndSettle();
    expect(gateway.requests, 0);
  });
  testWidgets('catalog replacement invalidates confirmation', (t) async {
    await load(t);
    await t.tap(find.byKey(const Key('cloud-request-standard')));
    await t.pumpAndSettle();
    await journey.load();
    await t.tap(find.widgetWithText(FilledButton, 'Request plan'));
    await t.pumpAndSettle();
    expect(gateway.requests, 0);
  });
  testWidgets('rapid repeated selection opens only one confirmation', (
    t,
  ) async {
    await load(t);
    final button = t.widget<OutlinedButton>(
      find.byKey(const Key('cloud-request-standard')),
    );
    button.onPressed!();
    button.onPressed!();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Request plan'));
    await t.pumpAndSettle();
    expect(gateway.requests, 1);
  });
  testWidgets(
    'published empty catalog gives honest next step without enrollment',
    (t) async {
      gateway.empty = true;
      await load(t);
      expect(
        find.textContaining('No plans are available for this organization'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('cloud-request-standard')), findsNothing);
      expect(gateway.requests, 0);
    },
  );
  testWidgets('unpublished catalog stays offline with no request button', (
    t,
  ) async {
    gateway.unpublished = true;
    await load(t);
    expect(
      find.text(
        'No online plans are published yet. Free offline remains available.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('cloud-request-standard')), findsNothing);
    expect(gateway.requests, 0);
  });
}
