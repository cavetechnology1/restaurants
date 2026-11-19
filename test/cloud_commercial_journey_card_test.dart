import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_journey.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_commercial_journey_card.dart';

Map<String, Object?> copy(Map<String, Object?> value) =>
    Map<String, Object?>.from(jsonDecode(jsonEncode(value)) as Map);
final at = DateTime.utc(2026, 11, 18, 23, 50, 35, 117);
final price = <String, Object?>{
  'amount': 12345,
  'currency': 'USD',
  'exponent': 2,
};

class Gateway implements CloudCommercialGateway {
  @override
  String? sessionGeneration = 'session_A';
  final calls = <Map<String, Object?>>[],
      payments = <String, Map<String, Object?>>{};
  final events = <Map<String, Object?>>[];
  String? lose;
  bool failRefresh = false;
  Completer<void>? hold;
  int revision = 0;
  String control = 'open';
  int? cancelAt;
  bool active = false;
  Map<String, Object?> subscription() => {
    'organization': 'org',
    'product': 'restaurants',
    'instance': 'register',
    'subscription': 'sub',
    'releaseRevision': 1,
    'revision': revision,
    'state':
        control == 'canceled'
            ? 'canceled'
            : active
            ? 'active'
            : 'pending',
    'cancellationDue': false,
    'fundsTransferred': false,
    'capabilities': <Object?>[],
    'plan': {
      'id': 'standard',
      'name': 'Fictional Standard',
      'audience': {'kind': 'public'},
      'price': price,
      'billing': 'monthly',
      'features': <String>[],
      'limits': <String, Object?>{},
    },
    'control': {
      'schema': 2,
      'revision': revision,
      'state': control,
      'cancelAt': cancelAt,
    },
    'payment': {
      'availability': active ? 'verified' : 'not_settled',
      'status': active ? 'settled' : 'unverified',
      'order': active ? 'paid_order' : null,
      'start': active ? at.millisecondsSinceEpoch - 86400000 : null,
      'end': active ? at.millisecondsSinceEpoch + 86400000 : null,
    },
    'entitlement': {
      'schemaVersion': 1,
      'organization': 'org',
      'product': 'restaurants',
      'instance': 'register',
      'revision': revision,
      'offlineCore': true,
      'features': <String>[],
      'limits': <String, Object?>{},
      'reason':
          control == 'canceled'
              ? 'canceled'
              : active
              ? 'active'
              : 'pending',
      'paidUntil': active ? at.millisecondsSinceEpoch + 86400000 : null,
      'evaluatedAt': at.millisecondsSinceEpoch,
      'proof': 'unsigned-online-snapshot',
    },
  };
  Map<String, Object?> payment(
    String order, {
    String? previousOrder,
    bool paid = false,
  }) => {
    'order': order,
    'organization': 'org',
    'product': 'restaurants',
    'instance': 'register',
    'subscription': 'sub',
    'plan': {
      'id': 'standard',
      'name': 'Fictional Standard',
      'billing': 'monthly',
    },
    'price': price,
    'coverageStart':
        at.millisecondsSinceEpoch + (previousOrder == null ? 0 : 86400000),
    'coverageEnd':
        at.millisecondsSinceEpoch +
        (previousOrder == null ? 86400000 : 2592000000),
    'createdAt': at.millisecondsSinceEpoch,
    'checkoutExpiresAt': at.millisecondsSinceEpoch + 1800000,
    'invoice': 'Fictional invoice',
    'previousOrder': previousOrder,
    'provider': {
      'name': 'whish',
      'environment': paid ? 'production' : 'sandbox',
      'creation': paid ? 'ready' : 'not_started',
      'status': paid ? 'success' : 'unknown',
      'paymentVerified': paid,
      'settlementQualified': paid,
    },
    'paymentState': paid ? 'settled' : 'unverified',
    'canCheckout': !paid,
    'canReconcile': paid,
  };
  @override
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    calls.add(copy(command));
    if (hold != null) await hold!.future;
    if (!isCurrent()) throw StateError('session changed');
    final action = command['action'];
    Map<String, Object?> result;
    switch (action) {
      case 'subscription.list':
        if (failRefresh) throw StateError('followup unavailable');
        result = {
          'availability': 'indexed',
          'coverage': 'known_enrollments_only',
          'revision': 1,
          'subscriptions': [subscription()],
          'next': null,
        };
      case 'subscription.detail':
        result = subscription();
      case 'subscription.history':
        result = {
          'availability': 'indexed',
          'organization': 'org',
          'subscription': 'sub',
          'revision': revision,
          'events': events.reversed.toList(),
          'next': null,
        };
      case 'payment.list':
        result = {
          'availability': 'indexed',
          'coverage': 'known_orders_only',
          'revision': payments.length + 1,
          'orders': payments.values.map(copy).toList(),
          'next': null,
        };
      case 'payment.detail':
      case 'payment.status':
        result = copy(payments[command['order']]!);
      case 'payment.prepare':
      case 'payment.prepareRenewal':
        final order = command['order'] as String;
        payments.putIfAbsent(
          order,
          () => payment(
            order,
            previousOrder: command['previousOrder'] as String?,
          ),
        );
        result = copy(payments[order]!);
      case 'payment.checkout':
        final p = payments[command['order']]!;
        (p['provider'] as Map)['creation'] = 'ready';
        p['canReconcile'] = true;
        result = {
          'order': command['order'],
          'checkoutUrl': 'https://pay.whish.money/checkout/fictional',
          'creation': 'ready',
          'status': 'unknown',
          'paymentVerified': false,
          'settlementQualified': false,
          'entitlementActivated': false,
        };
      case 'payment.reconcile':
        final p = payments[command['order']]!;
        (p['provider'] as Map)['status'] = 'success';
        p['canCheckout'] = false;
        result = copy(p);
      case 'subscription.mutate':
        final previous = {
          'schema': 2,
          'revision': revision,
          'state': control,
          'cancelAt': cancelAt,
        };
        revision++;
        if (command['operation'] == 'cancel_now') {
          control = 'canceled';
          cancelAt = null;
        }
        if (command['operation'] == 'cancel_at_period_end') {
          cancelAt = at.millisecondsSinceEpoch + 86400000;
        }
        if (command['operation'] == 'keep_active') cancelAt = null;
        final next = {
          'schema': 2,
          'revision': revision,
          'state': control,
          'cancelAt': cancelAt,
        };
        events.add({
          'schema': 1,
          'organization': 'org',
          'subscription': 'sub',
          'actor': 'owner',
          'operation': command['operation'],
          'at': at.millisecondsSinceEpoch,
          'previous': previous,
          'next': next,
        });
        result = {
          'organization': 'org',
          'subscription': 'sub',
          'control': next,
          'entitlementActivated': false,
          'fundsTransferred': false,
          'replayed': false,
        };
      default:
        throw StateError('Unexpected action $action');
    }
    if (lose == action) {
      lose = null;
      throw StateError('reply lost');
    }
    return copy(result);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late Gateway gateway;
  late CloudCommercialJourney journey;
  late FileCloudCommercialIntentStore store;
  late DateTime clock;
  CloudCommercialScope scope([String role = 'owner']) => CloudCommercialScope(
    actor: 'owner',
    role: role,
    organization: 'org',
    product: 'restaurants',
    instance: 'register',
  );
  setUp(() async {
    clock = at;
    price['amount'] = 12345;
    price['currency'] = 'USD';
    price['exponent'] = 2;
    directory = await Directory.systemTemp.createTemp('pos_commercial_ui_');
    gateway = Gateway();
    store = FileCloudCommercialIntentStore(
      File('${directory.path}/intents.json'),
      now: () => clock,
    );
    journey = CloudCommercialJourney(
      scope: scope(),
      gateway: gateway,
      intents: store,
      now: () => clock,
    );
  });
  tearDown(() async {
    journey.dispose();
    await directory.delete(recursive: true);
  });
  Future<void> mount(
    WidgetTester tester, {
    bool configured = true,
    String locale = 'en',
    String session = 'session_A',
    Future<bool> Function(Uri)? open,
  }) {
    addTearDown(() async => tester.pumpWidget(const SizedBox.shrink()));
    return tester.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloudCommercialJourneyCard(
              journey: configured ? journey : null,
              sessionGeneration: session,
              openCheckout: open,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await tester.ensureVisible(finder);
    await tester.runAsync(() => tester.tap(finder));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (journey.busy) {
        if (DateTime.now().isAfter(deadline)) {
          throw StateError('commercial action did not finish');
        }
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    });
    await tester.pumpAndSettle();
  }

  Future<void> load(WidgetTester tester) async {
    await tap(tester, 'commercial-refresh');
    await settle(tester);
  }

  Future<void> acknowledge(WidgetTester tester) async {
    await tap(tester, 'commercial-confirm-ack');
    if (find
        .byKey(const Key('commercial-confirm-local-ack'))
        .evaluate()
        .isNotEmpty) {
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('commercial-confirm-submit')),
            )
            .onPressed,
        isNull,
      );
      await tap(tester, 'commercial-confirm-local-ack');
    }
  }

  Future<void> confirm(WidgetTester tester) async {
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('commercial-confirm-submit')),
    );
    expect(button.onPressed, isNull);
    await acknowledge(tester);
    await tap(tester, 'commercial-confirm-submit');
    await settle(tester);
  }

  testWidgets(
    'default and connected construction perform no network and preserve free offline choice',
    (tester) async {
      await mount(tester, configured: false);
      expect(
        find.textContaining('Free offline POS stays available'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('commercial-refresh')), findsNothing);
      expect(gateway.calls, isEmpty);
      await mount(tester);
      expect(gateway.calls, isEmpty);
      expect(find.byKey(const Key('commercial-prepare')), findsNothing);
    },
  );
  testWidgets(
    'actual journey prepares exact terms and requires separate checkout and external open choices',
    (tester) async {
      final opened = <Uri>[];
      await mount(
        tester,
        open: (url) async {
          opened.add(url);
          return true;
        },
      );
      await load(tester);
      await tap(tester, 'commercial-subscription-sub');
      await settle(tester);
      await tap(tester, 'commercial-prepare');
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.prepare'),
        isEmpty,
      );
      expect(find.textContaining('Organization: org'), findsOneWidget);
      await confirm(tester);
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.prepare'),
        hasLength(1),
      );
      expect(opened, isEmpty);
      expect(find.text('123.45 USD · Monthly'), findsWidgets);
      expect(find.text('18 Nov 2026, 23:50 UTC'), findsWidgets);
      expect(find.byKey(const Key('commercial-checkout')), findsOneWidget);
      await tap(tester, 'commercial-checkout');
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.checkout'),
        isEmpty,
      );
      await confirm(tester);
      expect(opened, isEmpty);
      await tap(tester, 'commercial-open-whish');
      expect(
        opened.single.toString(),
        'https://pay.whish.money/checkout/fictional',
      );
      await tap(tester, 'commercial-reconcile');
      await settle(tester);
      expect(
        find.textContaining('Whish reported success, but verified settlement'),
        findsOneWidget,
      );
      expect(find.text('Payment verified'), findsNothing);
      expect(journey.offlineAvailable, true);
    },
  );
  testWidgets(
    'viewer reads current status and history without mutation controls',
    (tester) async {
      journey.dispose();
      journey = CloudCommercialJourney(
        scope: scope('viewer'),
        gateway: gateway,
        intents: store,
        now: () => at,
      );
      await mount(tester);
      await load(tester);
      await tap(tester, 'commercial-subscription-sub');
      await settle(tester);
      expect(
        find.textContaining('Your current membership allows viewing'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('commercial-prepare')), findsNothing);
      expect(find.byKey(const Key('commercial-cancel-now')), findsNothing);
      await tap(tester, 'commercial-tab-history');
      expect(
        find.text('No recorded changes for this subscription.'),
        findsOneWidget,
      );
      expect(
        gateway.calls.where(
          (c) =>
              ['payment.prepare', 'subscription.mutate'].contains(c['action']),
        ),
        isEmpty,
      );
    },
  );
  testWidgets(
    'a session change while confirmation is open cannot prepare a payment',
    (tester) async {
      await mount(tester);
      await load(tester);
      await tap(tester, 'commercial-subscription-sub');
      await settle(tester);
      await tap(tester, 'commercial-prepare');
      gateway.sessionGeneration = 'session_B';
      await mount(tester, session: 'session_B');
      await tester.pumpAndSettle();
      await acknowledge(tester);
      await tap(tester, 'commercial-confirm-submit');
      await settle(tester);
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.prepare'),
        isEmpty,
      );
      expect(find.byKey(const Key('commercial-prepare')), findsNothing);
    },
  );
  testWidgets(
    'a lost checkout survives reconstruction and recovery reconciles only the saved order',
    (tester) async {
      gateway.payments['existing'] = gateway.payment('existing');
      await mount(tester);
      await load(tester);
      await tap(tester, 'commercial-tab-payments');
      await tap(tester, 'commercial-payment-existing');
      await settle(tester);
      gateway.lose = 'payment.checkout';
      await tap(tester, 'commercial-checkout');
      await confirm(tester);
      expect(journey.recovery, hasLength(1));
      final original = journey.recovery.single;
      journey.dispose();
      journey = CloudCommercialJourney(
        scope: scope(),
        gateway: gateway,
        intents: store,
        now: () => at,
      );
      await mount(tester);
      await load(tester);
      expect(find.text('Unconfirmed saved request'), findsOneWidget);
      await tap(tester, 'commercial-recover-${original.id}');
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('Payment request: existing'),
        ),
        findsOneWidget,
      );
      await confirm(tester);
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.checkout'),
        hasLength(1),
      );
      expect(
        gateway.calls.where(
          (c) => c['action'] == 'payment.reconcile' && c['order'] == 'existing',
        ),
        hasLength(1),
      );
      expect(await tester.runAsync(() => store.list(scope())), isEmpty);
    },
  );
  testWidgets(
    'end-period cancellation refreshes current controls and keep-active uses the next revision',
    (tester) async {
      gateway.active = true;
      gateway.payments['paid_order'] = gateway.payment(
        'paid_order',
        paid: true,
      );
      await mount(tester);
      await load(tester);
      await tap(tester, 'commercial-subscription-sub');
      await settle(tester);
      await tap(tester, 'commercial-cancel-end');
      await confirm(tester);
      expect(find.byKey(const Key('commercial-keep-active')), findsOneWidget);
      expect(find.text('Cancellation scheduled'), findsOneWidget);
      await tap(tester, 'commercial-keep-active');
      await confirm(tester);
      expect(find.byKey(const Key('commercial-cancel-end')), findsOneWidget);
      final writes =
          gateway.calls
              .where((c) => c['action'] == 'subscription.mutate')
              .toList();
      expect(writes.map((c) => c['expectedRevision']).toList(), [0, 1]);
      await tap(tester, 'commercial-tab-history');
      expect(find.textContaining('Revision: 2'), findsOneWidget);
    },
  );
  testWidgets(
    'explicit next period references a verified prior payment without opening Whish',
    (tester) async {
      gateway.active = true;
      gateway.payments['paid_order'] = gateway.payment(
        'paid_order',
        paid: true,
      );
      await mount(tester);
      await load(tester);
      await tap(tester, 'commercial-tab-payments');
      await tap(tester, 'commercial-payment-paid_order');
      await settle(tester);
      await tap(tester, 'commercial-renew');
      await confirm(tester);
      final request = gateway.calls.singleWhere(
        (c) => c['action'] == 'payment.prepareRenewal',
      );
      expect(request['previousOrder'], 'paid_order');
      expect(journey.selectedPayment!.previousOrder, 'paid_order');
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.checkout'),
        isEmpty,
      );
    },
  );
  testWidgets(
    'Arabic uses translated controls, exact minor units and readable UTC coverage',
    (tester) async {
      gateway.payments['existing'] = gateway.payment('existing');
      await mount(tester, locale: 'ar');
      await load(tester);
      await tap(tester, 'commercial-tab-payments');
      await tap(tester, 'commercial-payment-existing');
      await settle(tester);
      expect(find.text('توثيق الدفع'), findsOneWidget);
      expect(find.text('بانتظار التحقق'), findsWidgets);
      expect(find.text('123.45 USD · شهري'), findsWidgets);
      expect(find.textContaining('UTC'), findsWidgets);
      expect(find.textContaining('.117Z'), findsNothing);
    },
  );
  testWidgets(
    'a confirmed payment with failed followup remains recorded rather than unknown',
    (tester) async {
      await mount(tester);
      await load(tester);
      await tap(tester, 'commercial-subscription-sub');
      await settle(tester);
      await tap(tester, 'commercial-prepare');
      gateway.failRefresh = true;
      await confirm(tester);
      expect(journey.lastActionConfirmed, true);
      expect(
        find.textContaining('The change was recorded, but current details'),
        findsOneWidget,
      );
      expect(journey.uncertain, false);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('commercial-checkout')))
            .onPressed,
        isNull,
      );
      expect(await tester.runAsync(() => store.list(scope())), isEmpty);
    },
  );
  testWidgets(
    'expired online snapshots lose active language and write controls without network or offline lock',
    (tester) async {
      gateway.active = true;
      await mount(tester);
      await load(tester);
      await tap(tester, 'commercial-subscription-sub');
      await settle(tester);
      expect(find.text('Active'), findsOneWidget);
      final calls = gateway.calls.length;
      clock = at.add(const Duration(minutes: 5));
      await tester.pump(const Duration(minutes: 5));
      expect(find.text('Active'), findsNothing);
      expect(find.text('Status needs refresh'), findsWidgets);
      expect(
        find.textContaining('The online status is out of date.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const Key('commercial-cancel-end')),
            )
            .onPressed,
        isNull,
      );
      expect(gateway.calls.length, calls);
      expect(journey.offlineAvailable, true);
    },
  );
  testWidgets(
    'minor unit amounts retain large integer precision and currency exponent',
    (tester) async {
      price['amount'] = 9007199254740991;
      gateway.payments['exact'] = gateway.payment('exact');
      await mount(tester);
      await load(tester);
      await tap(tester, 'commercial-tab-payments');
      await tap(tester, 'commercial-payment-exact');
      await settle(tester);
      expect(find.text('90,071,992,547,409.91 USD · Monthly'), findsOneWidget);
      expect(
        gateway.calls.where((c) => c['action'] == 'payment.checkout'),
        isEmpty,
      );
    },
  );
}
