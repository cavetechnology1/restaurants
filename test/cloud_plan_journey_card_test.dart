import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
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
  bool unpublished = false, empty = false, restaurantPlans = false;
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
    if (restaurantPlans) {
      return {
        'product': b.product,
        'revision': 1,
        'name': 'Cave Restaurants',
        'capabilities': [
          {'id': 'full_offline', 'kind': 'feature', 'unit': null},
          {'id': 'online_sync', 'kind': 'feature', 'unit': null},
          {'id': 'cashiers', 'kind': 'quantity', 'unit': 'employee'},
        ],
        'plans': [
          for (final (id, name, features) in [
            ('offline', 'Restaurants Offline', ['full_offline']),
            ('sync', 'Restaurants Sync', ['full_offline', 'online_sync']),
            ('custom-sync', 'Private Sync', ['online_sync']),
          ])
            {
              'id': id,
              'name': name,
              'audience': {'kind': 'public'},
              'price': {'amount': 1200, 'currency': 'USD', 'exponent': 2},
              'billing': 'monthly',
              'features': features,
              'limits': {'cashiers': 4},
            },
        ],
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

class PaidGateway extends Fake implements CloudEnrollmentLifecycleGateway {
  PaidGateway(this.now);
  final DateTime Function() now;
  @override
  Future<CloudCommercialStatus> enrollmentStatus(
    CloudProductBinding b,
    CloudPlanOperation operation,
  ) async => CloudCommercialStatus.parse(
    {
      'schemaVersion': 2,
      ...b.toQuery(),
      'revision': 0,
      'offlineCore': true,
      'features': <String>[],
      'limits': <String, Object?>{},
      'reason': 'active',
      'evaluatedAt': now().millisecondsSinceEpoch,
      'paidUntil': now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
      'proof': 'unsigned-online-snapshot',
    },
    b,
    now(),
  );
  @override
  Future<Object?> cancelPendingEnrollment(
    CloudProductBinding b,
    String key,
    CloudPlanOperation operation,
  ) async =>
      throw StateError('Paid status cannot use legacy pending cancellation');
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
    bool readOnly = false,
    DateTime Function()? now,
    Locale locale = const Locale('en'),
  }) => t.pumpWidget(
    MaterialApp(
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(
        body: SingleChildScrollView(
          child: CloudPlanJourneyCard(
            journey: configured ? journey : null,
            sessionGeneration: session,
            readOnly: readOnly,
            now: now,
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
    expect(find.text('Local restaurant operations'), findsOneWidget);
    expect(find.byType(OutlinedButton), findsNothing);
    expect(gateway.lists + gateway.requests, 0);
  });
  for (final language in ['en', 'ar']) {
    testWidgets('Restaurants displays plans and holds sync in $language', (
      t,
    ) async {
      gateway.restaurantPlans = true;
      await mount(t, locale: Locale(language));
      await t.tap(find.byKey(const Key('cloud-load-plans')));
      await t.pumpAndSettle();

      expect(find.text('Restaurants Offline'), findsOneWidget);
      expect(find.textContaining('12.00 USD'), findsOneWidget);
      expect(find.byKey(const Key('cloud-request-offline')), findsOneWidget);
      for (final id in ['sync', 'custom-sync']) {
        expect(find.byKey(Key('cloud-unavailable-$id')), findsOneWidget);
        expect(find.byKey(Key('cloud-request-$id')), findsNothing);
        await expectLater(journey.requestPending(id), throwsArgumentError);
      }
      expect(
        find.text(
          language == 'ar' ? 'المزامنة قيد الإعداد' : 'Sync is in preparation',
        ),
        findsNWidgets(2),
      );
      expect(gateway.requests, 0);
    });
  }

  testWidgets(
    'schema-two active status uses commercial wording and expires without automatic reads',
    (t) async {
      var time = DateTime.utc(2026, 11, 18, 23, 50);
      final binding = journey.binding;
      journey.dispose();
      gateway = PaidGateway(() => time);
      journey = CloudPlanJourney(binding: binding, gateway: gateway);
      await journey.refreshEnrollment();
      await mount(t, now: () => time);
      await t.pumpAndSettle();
      expect(find.text('Online subscription active'), findsOneWidget);
      expect(
        find.textContaining('Manage this subscription and its payments below.'),
        findsOneWidget,
      );
      expect(
        find.text('Plan request pending. No payment or paid activation.'),
        findsNothing,
      );
      expect(find.byKey(const Key('cloud-cancel-pending')), findsNothing);
      final lists = gateway.lists;
      time = time.add(const Duration(minutes: 5));
      await t.pump(const Duration(minutes: 5));
      expect(find.text('Online subscription active'), findsNothing);
      expect(find.text('Online status needs refresh'), findsOneWidget);
      expect(gateway.lists, lists);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'viewer can read plans without enrollment or cancellation controls',
    (t) async {
      await mount(t, readOnly: true);
      await t.tap(find.byKey(const Key('cloud-load-plans')));
      await t.pumpAndSettle();
      expect(gateway.lists, 1);
      expect(find.text('1.00 USD · monthly'), findsOneWidget);
      expect(
        find.textContaining('Your current membership is read-only.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('cloud-request-standard')), findsNothing);
      expect(find.byKey(const Key('cloud-cancel-pending')), findsNothing);
      expect(find.byKey(const Key('cloud-new-request')), findsNothing);
      expect(gateway.requests, 0);
    },
  );
  testWidgets('a membership change while confirming cannot enroll', (t) async {
    await load(t);
    await t.tap(find.byKey(const Key('cloud-request-standard')));
    await t.pumpAndSettle();
    await mount(t, readOnly: true);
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
