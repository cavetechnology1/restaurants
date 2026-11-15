import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_commercial_status_card.dart';

class Fake implements CloudStatusTransport {
  final pending = Completer<Map<String, Object?>>();
  int calls = 0;
  @override
  Future<Map<String, Object?>> read(CloudProductBinding binding) {
    calls++;
    return pending.future;
  }
}

Map<String, Object?> data() => {
  'schemaVersion': 1,
  'product': 'restaurants',
  'organization': 'org',
  'instance': 'till',
  'revision': 1,
  'offlineCore': true,
  'features': ['reports'],
  'reason': 'active',
  'evaluatedAt': DateTime.now().millisecondsSinceEpoch,
  'paidUntil':
      DateTime.now().add(const Duration(minutes: 2)).millisecondsSinceEpoch,
  'proof': 'unsigned-online-snapshot',
};
void main() {
  final binding = CloudProductBinding(
    subscription: 'sub',
    organization: 'org',
    product: 'restaurants',
    instance: 'till',
  );
  Future<void> mount(
    WidgetTester tester, {
    CloudCommercialStatusClient? client,
    Object? session,
    bool ar = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(ar ? 'ar' : 'en'),
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloudCommercialStatusCard(
              client: client,
              binding: binding,
              sessionKey: session,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('disabled has no action or network', (tester) async {
    final fake = Fake();
    await mount(
      tester,
      client: CloudCommercialStatusClient(
        product: 'restaurants',
        transport: fake,
      ),
    );
    expect(
      find.text('Cloud connection is not configured yet.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('cloud-check-status')), findsNothing);
    expect(fake.calls, 0);
  });
  testWidgets('active status clears on account switch and signout', (
    tester,
  ) async {
    final fake = Fake(), session = Object();
    final client = CloudCommercialStatusClient(
      product: 'restaurants',
      transport: fake,
      enabled: true,
    );
    await mount(tester, client: client, session: session);
    await tester.tap(find.byKey(const Key('cloud-check-status')));
    await tester.pump();
    fake.pending.complete(data());
    await tester.pump();
    expect(find.text('Active subscription reported'), findsOneWidget);
    await mount(tester, client: client, session: Object());
    expect(find.text('Active subscription reported'), findsNothing);
    await mount(tester, client: client);
    expect(
      find.text('Cloud connection is not configured yet.'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('inflight result cannot cross account switch', (tester) async {
    final fake = Fake();
    final client = CloudCommercialStatusClient(
      product: 'restaurants',
      transport: fake,
      enabled: true,
    );
    await mount(tester, client: client, session: Object());
    await tester.tap(find.byKey(const Key('cloud-check-status')));
    await tester.pump();
    await mount(tester, client: client, session: Object());
    fake.pending.complete(data());
    await tester.pump();
    expect(find.text('Active subscription reported'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('failure and repeated taps stay safe', (tester) async {
    final fake = Fake();
    final client = CloudCommercialStatusClient(
      product: 'restaurants',
      transport: fake,
      enabled: true,
    );
    await mount(tester, client: client, session: Object());
    final button = find.byKey(const Key('cloud-check-status'));
    await tester.tap(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();
    expect(fake.calls, 1);
    fake.pending.complete({...data(), 'product': 'other'});
    await tester.pump();
    expect(find.text('Status unavailable. Continue offline.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('expires without another network read', (tester) async {
    final fake = Fake();
    final client = CloudCommercialStatusClient(
      product: 'restaurants',
      transport: fake,
      enabled: true,
    );
    await mount(tester, client: client, session: Object());
    await tester.tap(find.byKey(const Key('cloud-check-status')));
    await tester.pump();
    fake.pending.complete({
      ...data(),
      'paidUntil':
          DateTime.now().add(const Duration(seconds: 1)).millisecondsSinceEpoch,
    });
    await tester.pump();
    expect(find.text('Active subscription reported'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Active subscription reported'), findsNothing);
    expect(fake.calls, 1);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Arabic renders unconfigured state', (tester) async {
    await mount(tester, ar: true);
    expect(find.text('سحابة كهف'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
