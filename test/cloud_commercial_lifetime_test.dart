import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_journey.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_commercial_journey_card.dart';
import 'cloud_commercial_journey_card_test.dart' as fixture;

class HeldIntentStore implements CloudCommercialIntentStore {
  HeldIntentStore(this.inner);
  final CloudCommercialIntentStore inner;
  final entered = Completer<CloudCommercialIntent>(),
      release = Completer<void>();
  bool first = true;
  CloudCommercialIntent? saved;
  @override
  Future<List<CloudCommercialIntent>> list(CloudCommercialScope scope) =>
      inner.list(scope);
  @override
  Future<void> resolve(
    CloudCommercialScope scope,
    CloudCommercialIntent intent,
  ) => inner.resolve(scope, intent);
  @override
  Future<CloudCommercialIntent> prepare(
    CloudCommercialScope scope,
    Map<String, Object?> command,
    Map<String, String> target, {
    bool requireNew = true,
  }) async {
    final intent = await inner.prepare(
      scope,
      command,
      target,
      requireNew: requireNew,
    );
    if (first) {
      first = false;
      saved = intent;
      entered.complete(intent);
      await release.future;
    }
    return intent;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late fixture.Gateway gateway;
  late FileCloudCommercialIntentStore store;
  late CloudCommercialJourney journey;
  final scope = CloudCommercialScope(
    actor: 'owner',
    role: 'owner',
    organization: 'org',
    product: 'restaurants',
    instance: 'register',
  );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'commercial_view_lifetime_',
    );
    gateway = fixture.Gateway();
    store = FileCloudCommercialIntentStore(
      File('${directory.path}/intents.json'),
      now: () => fixture.at,
    );
    journey = CloudCommercialJourney(
      scope: scope,
      gateway: gateway,
      intents: store,
      now: () => fixture.at,
    );
  });
  tearDown(() async {
    journey.dispose();
    await directory.delete(recursive: true);
  });
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 1000 && journey.busy; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(
      journey.busy,
      isFalse,
      reason: 'bounded real I/O and widget microtask completion',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> mount(WidgetTester tester, {bool preserve = true}) async {
    await tester.pumpWidget(
      MaterialApp(
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloudCommercialJourneyCard(
              journey: journey,
              sessionGeneration: gateway.sessionGeneration,
              cancelOnDispose: !preserve,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await tester.ensureVisible(finder);
    await tester.runAsync(() => tester.tap(finder));
    await tester.pump(const Duration(milliseconds: 20));
  }

  Future<void> load(WidgetTester tester) async {
    await tap(tester, 'commercial-refresh');
    await settle(tester);
  }

  Future<void> select(WidgetTester tester) async {
    await tap(tester, 'commercial-subscription-sub');
    await settle(tester);
  }

  Future<void> confirm(WidgetTester tester, {bool wait = true}) async {
    await tap(tester, 'commercial-confirm-ack');
    if (find
        .byKey(const Key('commercial-confirm-local-ack'))
        .evaluate()
        .isNotEmpty) {
      await tap(tester, 'commercial-confirm-local-ack');
    }
    await tap(tester, 'commercial-confirm-submit');
    if (wait) await settle(tester);
  }

  testWidgets(
    'app-owned workspace reopens with the same session and fresh lists without rediscovery or automatic writes',
    (tester) async {
      await mount(tester);
      await load(tester);
      await select(tester);
      final calls = gateway.calls.length;
      await tester.pumpWidget(const SizedBox.shrink());
      expect(journey.connected, isTrue);
      expect(journey.selectedSubscription, isNull);
      expect(journey.subscriptions, isEmpty);
      await mount(tester);
      expect(gateway.calls.length, calls);
      await load(tester);
      await select(tester);
      await tap(tester, 'commercial-prepare');
      await confirm(tester);
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.prepare'),
        hasLength(1),
      );
      expect(journey.connected, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'view close stops a late durable prepare before HTTP and reopening exposes the same exact saved recovery',
    (tester) async {
      journey.dispose();
      final held = HeldIntentStore(store);
      journey = CloudCommercialJourney(
        scope: scope,
        gateway: gateway,
        intents: held,
        now: () => fixture.at,
      );
      await mount(tester);
      await load(tester);
      await select(tester);
      await tap(tester, 'commercial-prepare');
      await confirm(tester, wait: false);
      for (var i = 0; i < 1000 && held.saved == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      final retained = held.saved;
      expect(retained, isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(journey.connected, isTrue);
      held.release.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.prepare'),
        isEmpty,
      );
      final saved = await tester.runAsync(() => store.list(scope));
      expect(saved!.single.command, retained!.command);
      await mount(tester);
      await load(tester);
      expect(find.text('Unconfirmed saved request'), findsOneWidget);
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.prepare'),
        isEmpty,
      );
      await tap(tester, 'commercial-recover-${saved.single.id}');
      await confirm(tester);
      final sends =
          gateway.calls.where((c) => c['action'] == 'payment.prepare').toList();
      expect(sends, hasLength(1));
      expect(sends.single, retained.command);
      expect((await tester.runAsync(() => store.list(scope)))!, isEmpty);
      expect(gateway.payments.keys.single, retained.command['order']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'late read completion after view close cannot repopulate the app-owned journey',
    (tester) async {
      await mount(tester);
      gateway.hold = Completer<void>();
      await tap(tester, 'commercial-refresh');
      await tester.pumpWidget(const SizedBox.shrink());
      expect(journey.connected, isTrue);
      gateway.hold!.complete();
      gateway.hold = null;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      expect(journey.subscriptions, isEmpty);
      expect(journey.payments, isEmpty);
      await mount(tester);
      await load(tester);
      expect(journey.subscriptions, hasLength(1));
      expect(journey.connected, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'interrupting the view retains a definitive accepted write outcome and immutable canonical payment',
    (tester) async {
      await mount(tester);
      await load(tester);
      await select(tester);
      await tap(tester, 'commercial-prepare');
      await confirm(tester);
      expect(journey.lastActionConfirmed, isTrue);
      expect(journey.uncertain, isFalse);
      final order = gateway.payments.keys.single;
      await tester.pumpWidget(const SizedBox.shrink());
      expect(journey.lastActionConfirmed, isTrue);
      expect(journey.uncertain, isFalse);
      expect(journey.connected, isTrue);
      expect(gateway.payments.keys.single, order);
      expect((await tester.runAsync(() => store.list(scope)))!, isEmpty);
    },
  );
  testWidgets(
    'default borrowed view disposal and actual scope cancellation remain terminal',
    (tester) async {
      await mount(tester, preserve: false);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(journey.connected, isFalse);
      journey.interruptPending();
      expect(journey.connected, isFalse);
    },
  );
}
