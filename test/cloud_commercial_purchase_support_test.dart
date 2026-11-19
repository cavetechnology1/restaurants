import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_journey.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_paid_runtime.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_commercial_journey_card.dart';
import 'fixtures/cloud_paid_native_fixture.dart';
import 'cloud_commercial_journey_card_test.dart' as fixture;

class _UnavailableStore extends PaidFixtureStore {
  _UnavailableStore(this.unsupported);
  final bool unsupported;
  @override
  Future<CloudPaidDeviceRecord?> readActive(
    String targetBinding,
    String product,
  ) async {
    calls++;
    if (unsupported) {
      throw UnsupportedError('Fictional unqualified signing profile');
    }
    throw StateError('Fictional readonly custody unavailable');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late fixture.Gateway gateway;
  late FileCloudCommercialIntentStore store;
  late CloudCommercialJourney journey;
  late Fixture f;
  late CloudPaidRuntime runtime;
  late CloudCommercialScope scope;
  late CloudBackendTarget target;
  Object localKey = Object();
  int supportReads = 0;
  Future<CloudPaidCapability> Function()? overrideSupport;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'purchase_local_qualification_',
    );
    target = CloudBackendTarget(
      project: 'fictional-cloud',
      database: '(default)',
      namespace: 'cloud_tenant_sets/purchase_fixture',
      publicOrigin: 'https://cloud.example.test',
      accountsOrigin: 'https://accounts.example.test',
      accountsAudience: 'https://receiver.example.test',
    );
    f = Fixture(
      scope: CloudPaidScope(
        targetBinding: target.binding,
        organization: 'org',
        product: 'restaurants',
        instance: 'register',
      ),
    );
    await f.init();
    gateway = fixture.Gateway();
    fixture.price['amount'] = 12345;
    scope = CloudCommercialScope(
      actor: 'owner',
      role: 'owner',
      organization: 'org',
      product: 'restaurants',
      instance: 'register',
      targetBinding: target.binding,
    );
    store = FileCloudCommercialIntentStore(
      File('${directory.path}/intents.json'),
      targetBinding: target.binding,
      now: () => fixture.at,
    );
    journey = CloudCommercialJourney(
      scope: scope,
      gateway: gateway,
      intents: store,
      now: () => fixture.at,
    );
    runtime = CloudPaidRuntime.disabled();
    localKey = Object();
    supportReads = 0;
    overrideSupport = null;
  });
  tearDown(() async {
    journey.dispose();
    runtime.dispose();
    await directory.delete(recursive: true);
  });
  void capability(CloudPaidCapability value) {
    runtime.dispose();
    if (value == CloudPaidCapability.disabled) {
      runtime = CloudPaidRuntime.disabled();
      return;
    }
    runtime = CloudPaidRuntime.configured(
      profile: CloudNativeProfile.qualifiedRelease(
        target: target,
        qualificationSha256: 'b' * 64,
        targetBinding: target.binding,
      ),
      trust: f.trust,
      store:
          value == CloudPaidCapability.unqualified
              ? f.store
              : _UnavailableStore(value == CloudPaidCapability.unsupported),
      product: 'restaurants',
    );
  }

  Future<void> until(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 1000 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(ready(), isTrue);
    expect(tester.takeException(), isNull);
  }

  Future<void> mount(WidgetTester tester, String language) async {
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
            child: CloudCommercialJourneyCard(
              journey: journey,
              sessionGeneration: gateway.sessionGeneration,
              localContextKey: localKey,
              localContextCurrent: () => true,
              employeeActivationSupport: () {
                supportReads++;
                return overrideSupport?.call() ?? runtime.support();
              },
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
    await until(tester, () => !journey.busy);
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester) async {
    await tap(tester, 'commercial-subscription-sub');
    await until(tester, () => !journey.busy);
    await tester.pumpAndSettle();
  }

  Future<void> dialog(WidgetTester tester, String key) async {
    await tap(tester, key);
    await until(tester, () => find.byType(AlertDialog).evaluate().isNotEmpty);
  }

  Future<void> confirm(WidgetTester tester) async {
    await tap(tester, 'commercial-confirm-ack');
    if (find
        .byKey(const Key('commercial-confirm-local-ack'))
        .evaluate()
        .isNotEmpty) {
      await tap(tester, 'commercial-confirm-local-ack');
    }
    await tap(tester, 'commercial-confirm-submit');
    await until(tester, () => !journey.busy);
    await tester.pumpAndSettle();
  }

  for (final language in ['en', 'ar']) {
    for (final state in CloudPaidCapability.values) {
      testWidgets(
        '$language ${state.name} native support needs separate explicit consent before a new payment and checkout',
        (tester) async {
          capability(state);
          await mount(tester, language);
          await load(tester);
          await select(tester);
          expect(supportReads, 0);
          await dialog(tester, 'commercial-prepare');
          expect(supportReads, 1);
          final notice =
              tester
                  .widget<Text>(
                    find.byKey(const Key('commercial-local-activation-notice')),
                  )
                  .data!;
          final messages =
              language == 'en'
                  ? [
                    'disabled in this edition',
                    'unsupported on this computer',
                    'has not been qualified',
                    'could not be checked',
                  ]
                  : [
                    'غير مفعّل في هذا الإصدار',
                    'غير مدعوم على هذا الكمبيوتر',
                    'لم تُعتمد',
                    'تعذّر التحقق',
                  ];
          expect(notice, contains(messages[state.index]));
          expect(
            find.textContaining(
              language == 'en' ? 'Installation: register' : 'التثبيت: register',
            ),
            findsOneWidget,
          );
          expect(
            tester
                .widget<CheckboxListTile>(
                  find.byKey(const Key('commercial-confirm-local-ack')),
                )
                .value,
            isFalse,
          );
          await tap(tester, 'commercial-confirm-ack');
          expect(
            tester
                .widget<FilledButton>(
                  find.byKey(const Key('commercial-confirm-submit')),
                )
                .onPressed,
            isNull,
          );
          expect(
            gateway.calls.where((c) => c['action'] == 'payment.prepare'),
            isEmpty,
          );
          await tap(tester, 'commercial-confirm-local-ack');
          await tap(tester, 'commercial-confirm-submit');
          await until(tester, () => !journey.busy);
          await tester.pumpAndSettle();
          expect(
            gateway.calls.where((c) => c['action'] == 'payment.prepare'),
            hasLength(1),
          );
          await dialog(tester, 'commercial-checkout');
          expect(supportReads, 2);
          expect(
            tester
                .widget<CheckboxListTile>(
                  find.byKey(const Key('commercial-confirm-local-ack')),
                )
                .value,
            isFalse,
          );
          expect(
            gateway.calls.where((c) => c['action'] == 'payment.checkout'),
            isEmpty,
          );
          await tester.runAsync(
            () => tester.tap(find.text(language == 'en' ? 'Back' : 'رجوع')),
          );
          await until(
            tester,
            () =>
                find.byType(AlertDialog).evaluate().isEmpty &&
                find.byType(LinearProgressIndicator).evaluate().isEmpty,
          );
          await tester.pumpAndSettle();
          expect(
            gateway.calls.where((c) => c['action'] == 'payment.checkout'),
            isEmpty,
          );
          if (state == CloudPaidCapability.disabled) expect(f.store.calls, 0);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
  testWidgets(
    'renewal in an activation-disabled edition also needs new explicit qualification consent',
    (tester) async {
      gateway.active = true;
      gateway.payments['paid_order'] = gateway.payment(
        'paid_order',
        paid: true,
      );
      await mount(tester, 'en');
      await load(tester);
      await tap(tester, 'commercial-tab-payments');
      await tap(tester, 'commercial-payment-paid_order');
      await until(tester, () => !journey.busy);
      await tester.pumpAndSettle();
      await dialog(tester, 'commercial-renew');
      await tap(tester, 'commercial-confirm-ack');
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('commercial-confirm-submit')),
            )
            .onPressed,
        isNull,
      );
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.prepareRenewal'),
        isEmpty,
      );
      await tap(tester, 'commercial-confirm-local-ack');
      await tap(tester, 'commercial-confirm-submit');
      await until(tester, () => !journey.busy);
      await tester.pumpAndSettle();
      expect(
        gateway.calls
            .where((c) => c['action'] == 'payment.prepareRenewal')
            .single['previousOrder'],
        'paid_order',
      );
      expect(f.store.calls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'same-ID local owner replacement during support await never opens old confirmation or persists a new commercial intent',
    (tester) async {
      final waiting = Completer<CloudPaidCapability>();
      overrideSupport = () => waiting.future;
      await mount(tester, 'en');
      await load(tester);
      await select(tester);
      await tap(tester, 'commercial-prepare');
      expect(supportReads, 1);
      expect(find.byType(AlertDialog), findsNothing);
      localKey = Object();
      await mount(tester, 'en');
      waiting.complete(CloudPaidCapability.unqualified);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.prepare'),
        isEmpty,
      );
      expect((await tester.runAsync(() => store.list(scope)))!, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'existing exact saved-request recovery does not demand a new native qualification or payment identity',
    (tester) async {
      final intent = await tester.runAsync(
        () => store.prepare(
          scope,
          {
            'action': 'payment.prepare',
            'subscription': 'sub',
            'order': 'retained_order',
            'acknowledged': true,
          },
          {
            ...scope.toQuery(),
            'subscription': 'sub',
            'order': 'retained_order',
          },
        ),
      );
      overrideSupport =
          () async =>
              throw StateError('Recovery must not perform a new support probe');
      await mount(tester, 'en');
      await load(tester);
      await dialog(tester, 'commercial-recover-${intent!.id}');
      expect(
        find.byKey(const Key('commercial-confirm-local-ack')),
        findsNothing,
      );
      await confirm(tester);
      expect(supportReads, 0);
      expect(
        gateway.calls
            .where((c) => c['action'] == 'payment.prepare')
            .single['order'],
        'retained_order',
      );
      expect((await tester.runAsync(() => store.list(scope)))!, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
