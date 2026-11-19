import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_journey.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';

final now = DateTime.utc(2026, 11, 18), at = now.millisecondsSinceEpoch;
CloudCommercialScope scope({
  String actor = 'owner',
  String role = 'owner',
  String organization = 'org',
  String product = 'restaurants',
  String instance = 'till',
}) => CloudCommercialScope(
  actor: actor,
  role: role,
  organization: organization,
  product: product,
  instance: instance,
);
final price = {'amount': 900, 'currency': 'USD', 'exponent': 2};
Map<String, Object?> subscription({
  String state = 'pending',
  int revision = 0,
  String control = 'open',
  String? order,
  int? start,
  int? end,
  int? cancelAt,
}) => {
  'organization': 'org',
  'product': 'restaurants',
  'instance': 'till',
  'subscription': 'sub',
  'releaseRevision': 1,
  'revision': revision,
  'state': state,
  'fundsTransferred': false,
  'cancellationDue': cancelAt != null && cancelAt <= at,
  'plan': {
    'id': 'standard',
    'name': 'Standard',
    'audience': {'kind': 'public'},
    'price': price,
    'billing': 'monthly',
    'features': ['reports'],
    'limits': {'installations': 1},
  },
  'capabilities': [
    {'id': 'reports', 'kind': 'feature', 'unit': null},
    {'id': 'installations', 'kind': 'quantity', 'unit': 'installation'},
  ],
  'control': {
    'schema': 2,
    'revision': revision,
    'state': control,
    'cancelAt': cancelAt,
  },
  'payment': {
    'availability': order == null ? 'not_settled' : 'verified',
    'status': order == null ? 'unverified' : 'settled',
    'order': order,
    'start': start,
    'end': end,
  },
  'entitlement': {
    'schemaVersion': 1,
    'product': 'restaurants',
    'organization': 'org',
    'instance': 'till',
    'revision': revision,
    'offlineCore': true,
    'features': state == 'active' ? ['reports'] : [],
    'limits': state == 'active' ? {'installations': 1} : {},
    'reason': state,
    'paidUntil': end,
    'evaluatedAt': at,
    'proof': 'unsigned-online-snapshot',
  },
};
Map<String, Object?> payment(
  String order, {
  String creation = 'not_started',
  String status = 'unknown',
  String state = 'unverified',
  String? previous,
}) => {
  'order': order,
  'organization': 'org',
  'product': 'restaurants',
  'instance': 'till',
  'subscription': 'sub',
  'plan': {'id': 'standard', 'name': 'Standard', 'billing': 'monthly'},
  'price': price,
  'invoice': 'Fictional invoice $order',
  'createdAt': at,
  'checkoutExpiresAt': at + 1800000,
  'coverageStart': at,
  'coverageEnd': at + 2592000000,
  'previousOrder': previous,
  'provider': {
    'name': 'whish',
    'environment': 'production',
    'creation': creation,
    'status': status,
    'paymentVerified': state != 'unverified',
    'settlementQualified': state != 'unverified',
  },
  'paymentState': state,
  'canCheckout':
      state == 'unverified' &&
      {'not_started', 'ready'}.contains(creation) &&
      !{'success', 'failed'}.contains(status),
  'canReconcile': creation != 'not_started',
};
Map<String, Object?> page(String key, List<Object?> items) => {
  'availability': 'indexed',
  'coverage': key == 'orders' ? 'known_orders_only' : 'known_enrollments_only',
  key: items,
  'revision': 1,
  'next': null,
};
Map<String, Object?> history() => {
  'availability': 'indexed',
  'organization': 'org',
  'subscription': 'sub',
  'revision': 0,
  'events': [],
  'next': null,
};
Map<String, String> target(String order) => {
  ...scope().toQuery(),
  'subscription': 'sub',
  'order': order,
};

class Sessions implements CloudSessionProvider {
  @override
  String? currentSessionKey = 'sessionA';
  Future<CloudSessionLease>? held;
  @override
  Future<CloudSessionLease> lease() async =>
      held ??
      CloudSessionLease(
        token: 'synthetic-token',
        issuer: HttpCloudStatusTransport.accountsIssuer,
        audience: 'https://cloud.example.test',
        clientId: 'cave-restaurants-native',
        sessionKey: currentSessionKey!,
        expiresAt: now.add(const Duration(hours: 1)),
      );
}

class Gateway implements CloudCommercialGateway {
  Gateway(this.handle);
  final Future<Map<String, Object?>> Function(Map<String, Object?>) handle;
  @override
  String? sessionGeneration = 'sessionA';
  @override
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) throw const CloudStatusUnavailable();
    return handle(Map<String, Object?>.from(command));
  }
}

class Client extends http.BaseClient {
  Client(this.handle);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handle;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handle(request);
}

class HeldStore implements CloudCommercialIntentStore {
  HeldStore(this.inner);
  final CloudCommercialIntentStore inner;
  final gate = Completer<void>();
  Future<CloudCommercialIntent>? completion;
  @override
  Future<List<CloudCommercialIntent>> list(CloudCommercialScope scope) =>
      inner.list(scope);
  @override
  Future<CloudCommercialIntent> prepare(
    CloudCommercialScope scope,
    Map<String, Object?> command,
    Map<String, String> target, {
    bool requireNew = true,
  }) =>
      completion =
          (() async {
            await gate.future;
            return inner.prepare(
              scope,
              command,
              target,
              requireNew: requireNew,
            );
          })();
  @override
  Future<void> resolve(
    CloudCommercialScope scope,
    CloudCommercialIntent intent,
  ) => inner.resolve(scope, intent);
}

void main() {
  late Directory directory;
  late File file;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fictional-commercial-');
    file = File('${directory.path}/intents.json');
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });
  test(
    'strict subscription/payment models correlate paid rights and immutable exact scope',
    () {
      final active = subscription(
        state: 'active',
        order: 'order',
        start: at,
        end: at + 100000,
      );
      final parsed = CloudCommercialSubscription.parse(active, scope(), now);
      expect(parsed.state, 'active');
      expect(parsed.price.amount, 900);
      for (final patch in [
        {'instance': 'other'},
        {'product': 'pos'},
        {'state': 'pending'},
        {'revision': 1},
        {'unknown': true},
        {'fundsTransferred': true},
      ]) {
        expect(
          () => CloudCommercialSubscription.parse(
            {...active, ...patch},
            scope(),
            now,
          ),
          throwsFormatException,
        );
      }
      final forged = subscription(state: 'active');
      expect(
        () => CloudCommercialSubscription.parse(forged, scope(), now),
        throwsFormatException,
      );
      final p = payment('order');
      expect(CloudCommercialPayment.parse(p, scope()).canCheckout, true);
      expect(
        () => CloudCommercialPayment.parse({
          ...p,
          'paymentState': 'settled',
        }, scope()),
        throwsFormatException,
      );
      expect(
        () => CloudCommercialPayment.parse({
          ...p,
          'instance': 'foreign',
        }, scope()),
        throwsFormatException,
      );
      expect(
        () => CloudCommercialPayment.parse(p, scope(role: 'viewer')),
        throwsFormatException,
      );
    },
  );
  test(
    'schema2 online snapshot is exact, fresh, subscription-bound and cannot become an offline license',
    () {
      final binding = CloudProductBinding(
        subscription: 'sub',
        organization: 'org',
        product: 'restaurants',
        instance: 'till',
      );
      final wire = <String, Object?>{
        ...(subscription(
                  state: 'active',
                  order: 'order',
                  start: at,
                  end: at + 100000,
                )['entitlement']
                as Map)
            .cast<String, Object?>(),
        'schemaVersion': 2,
        'subscription': 'sub',
      };
      final parsed = CloudCommercialStatus.parse(wire, binding, now);
      expect(parsed.schemaVersion, 2);
      expect(parsed.limits, {'installations': 1});
      expect(parsed.offlineCoreAvailable, true);
      expect(() => parsed.limits['installations'] = 9, throwsUnsupportedError);
      for (final patch in [
        {'subscription': 'other'},
        {'proof': 'signed-license'},
        {'offlineCore': false},
        {'reason': 'held'},
        {'evaluatedAt': at + 1},
        {
          'limits': {'installations': -1},
        },
        {'unexpected': true},
      ]) {
        expect(
          () => CloudCommercialStatus.parse({...wire, ...patch}, binding, now),
          throwsFormatException,
        );
      }
      final pending = {
        ...wire,
        'reason': 'pending',
        'features': [],
        'limits': <String, int>{},
        'paidUntil': null,
      };
      expect(
        CloudCommercialStatus.parse(pending, binding, now).reason,
        'pending',
      );
    },
  );
  test(
    'checkout URLs are explicit HTTPS Whish results and disappear for unknown or terminal dispatch',
    () {
      final wire = {
        'order': 'order',
        'checkoutUrl': 'https://pay.whish.money/checkout/fake',
        'creation': 'ready',
        'status': 'pending',
        'paymentVerified': false,
        'settlementQualified': false,
        'entitlementActivated': false,
      };
      expect(
        CloudCommercialCheckout.parse(wire, 'order').checkoutUrl!.host,
        'pay.whish.money',
      );
      // Fictional origin choices exercise the consumer grammar, not evidence
      // of an actual Whish checkout endpoint. Cloud still pins the exact list.
      for (final url in [
        'https://whish.money/checkout/fictional',
        'https://fictional-collect.whish.money/checkout/fictional?ref=1',
      ]) {
        expect(
          CloudCommercialCheckout.parse({
            ...wire,
            'checkoutUrl': url,
          }, 'order').checkoutUrl.toString(),
          url,
        );
      }
      for (final url in [
        'http://pay.whish.money/a',
        'https://whish.money.evil.example/a',
        'https://x@pay.whish.money/a',
        'https://pay.whish.money:443/a',
        'https://pay.whish.money/a#token',
        'https://pay.whish.money/a\n',
      ]) {
        expect(
          () => CloudCommercialCheckout.parse({
            ...wire,
            'checkoutUrl': url,
          }, 'order'),
          throwsFormatException,
        );
      }
      for (final patch in [
        {'creation': 'unknown'},
        {'creation': 'dispatch_claimed'},
        {'status': 'success'},
        {'status': 'failed'},
        {'paymentVerified': true},
      ]) {
        expect(
          () => CloudCommercialCheckout.parse({...wire, ...patch}, 'order'),
          throwsFormatException,
        );
      }
    },
  );
  test(
    'subscription pagination follows actual count while payment fixed pages cannot invent offsets',
    () {
      final raw = {
        ...page('subscriptions', [subscription()]),
        'next': {'revision': 1, 'offset': 1},
      };
      expect(
        commercialPage(
          raw,
          scope(),
          'subscription.list',
          0,
          (v) => CloudCommercialSubscription.parse(v, scope(), now),
        ).next!.offset,
        1,
      );
      expect(
        () => commercialPage(
          {
            ...raw,
            'next': {'revision': 1, 'offset': 25},
          },
          scope(),
          'subscription.list',
          0,
          (v) => CloudCommercialSubscription.parse(v, scope(), now),
        ),
        throwsFormatException,
      );
      expect(
        () => commercialPage(
          {
            ...page('orders', [payment('order')]),
            'next': {'revision': 1, 'offset': 1},
          },
          scope(),
          'payment.list',
          0,
          (v) => CloudCommercialPayment.parse(v, scope()),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'gateway frames exact native commands and strips principal/role from wire',
    () async {
      final sessions = Sessions();
      var calls = 0;
      final gateway = HttpCloudCommercialGateway(
        origin: Uri.parse('https://cloud.example.test'),
        accountsAudience: 'https://cloud.example.test',
        accountsClientId: 'cave-restaurants-native',
        sessions: sessions,
        httpClient: MockClient((r) async {
          calls++;
          expect(r.url.path, '/native/restaurants/v1/commands');
          expect(r.headers.containsKey('origin'), false);
          expect(r.headers.containsKey('cookie'), false);
          expect(r.followRedirects, false);
          expect(jsonDecode(r.body), {
            'action': 'payment.detail',
            'order': 'order',
            'organization': 'org',
            'product': 'restaurants',
            'instance': 'till',
          });
          return http.Response(
            jsonEncode(payment('order')),
            200,
            headers: {
              'Content-Type': 'application/json',
              'cache-control': 'no-store',
            },
          );
        }),
        now: () => now,
        timeout: const Duration(milliseconds: 30),
      );
      expect(
        (await gateway.command(scope(), {
          'action': 'payment.detail',
          'order': 'order',
        }, isCurrent: () => true))['order'],
        'order',
      );
      expect(calls, 1);
      await expectLater(
        gateway.command(scope(), {
          'action': 'payment.detail',
          'order': 'order',
          'amount': 1,
        }, isCurrent: () => true),
        throwsFormatException,
      );
      expect(calls, 1);
      await expectLater(
        gateway.command(scope(role: 'viewer'), {
          'action': 'payment.checkout',
          'order': 'order',
          'acknowledged': true,
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(calls, 1);
      sessions.held = Completer<CloudSessionLease>().future;
      var current = true;
      final pending = gateway.command(scope(), {
        'action': 'payment.detail',
        'order': 'order',
      }, isCurrent: () => current);
      current = false;
      await expectLater(pending, throwsA(isA<CloudStatusUnavailable>()));
      expect(calls, 1);
    },
    timeout: const Timeout(Duration(seconds: 15)),
  );
  test(
    'gateway holds its unfinished-work cap after timeouts and never retries',
    () async {
      final sessions = Sessions(), held = Completer<http.StreamedResponse>();
      var sends = 0;
      final gateway = HttpCloudCommercialGateway(
        origin: Uri.parse('https://cloud.example.test'),
        accountsAudience: 'https://cloud.example.test',
        accountsClientId: 'cave-restaurants-native',
        sessions: sessions,
        httpClient: Client((r) async {
          sends++;
          return held.future;
        }),
        now: () => now,
        timeout: const Duration(milliseconds: 5),
      );
      for (var i = 0; i < 4; i++) {
        await expectLater(
          gateway.command(scope(), {
            'action': 'payment.detail',
            'order': 'order',
          }, isCurrent: () => true),
          throwsA(isA<CloudStatusUnavailable>()),
        );
      }
      await expectLater(
        gateway.command(scope(), {
          'action': 'payment.detail',
          'order': 'order',
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(sends, 4);
      held.complete(
        http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode(payment('order')))),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
    },
  );
  test(
    'private atomic store reconstructs exact actor-scoped intent and rejects replacements/corruption',
    () async {
      final store = FileCloudCommercialIntentStore(file, now: () => now),
          command = {
            'action': 'payment.prepare',
            'subscription': 'sub',
            'order': 'order',
            'acknowledged': true,
          };
      final saved = await store.prepare(scope(), command, target('order'));
      final reopened = FileCloudCommercialIntentStore(file);
      expect((await reopened.list(scope())).single.command, command);
      expect(await reopened.list(scope(actor: 'other')), isEmpty);
      expect(await reopened.list(scope(organization: 'other')), isEmpty);
      expect(await reopened.list(scope(instance: 'other')), isEmpty);
      await expectLater(
        reopened.prepare(scope(), {
          ...command,
          'order': 'replacement',
        }, target('replacement')),
        throwsStateError,
      );
      await expectLater(
        reopened.prepare(scope(), command, target('order')),
        throwsStateError,
      );
      expect(
        (await reopened.prepare(
          scope(),
          command,
          target('order'),
          requireNew: false,
        )).id,
        saved.id,
      );
      expect((await file.readAsString()).contains('token'), false);
      await reopened.resolve(scope(), saved);
      expect(await reopened.list(scope()), isEmpty);
      await File('${file.path}.pending').writeAsString('uncertain');
      await expectLater(reopened.list(scope()), throwsStateError);
      expect(await File('${file.path}.pending').readAsString(), 'uncertain');
    },
  );
  test(
    'lost preparation survives reconstruction and explicit retry uses one original order',
    () async {
      final orders = <String, Map<String, Object?>>{};
      var prepares = 0, lose = true;
      Future<Map<String, Object?>> handle(Map<String, Object?> c) async {
        switch (c['action']) {
          case 'subscription.list':
            return page('subscriptions', [subscription()]);
          case 'subscription.detail':
            return subscription();
          case 'subscription.history':
            return history();
          case 'payment.list':
            return page('orders', orders.values.toList());
          case 'payment.detail':
            return orders[c['order']]!;
          case 'payment.prepare':
            prepares++;
            final result = orders.putIfAbsent(
              c['order'] as String,
              () => payment(c['order'] as String),
            );
            if (lose) {
              lose = false;
              throw const CloudStatusUnavailable();
            }
            return result;
        }
        throw StateError('Unexpected action');
      }

      final first = CloudCommercialJourney(
        scope: scope(),
        gateway: Gateway(handle),
        intents: FileCloudCommercialIntentStore(file),
        now: () => now,
      );
      await first.loadSubscription('sub');
      await first.preparePayment(acknowledged: true);
      expect(first.uncertain, true);
      expect(first.recovery.length, 1);
      final intent = first.recovery.single, order = intent.command['order'];
      await first.preparePayment(acknowledged: true);
      expect(prepares, 1);
      expect(orders.length, 1);
      final restored = CloudCommercialJourney(
        scope: scope(),
        gateway: Gateway(handle),
        intents: FileCloudCommercialIntentStore(file),
        now: () => now,
      );
      await restored.refresh();
      expect(restored.recovery.single.command['order'], order);
      await restored.retryIntent(restored.recovery.single, acknowledged: true);
      expect(restored.failed, false);
      expect(restored.lastActionConfirmed, true);
      expect(restored.uncertain, false);
      expect(restored.recovery, isEmpty);
      expect(restored.selectedPayment!.order, order);
      expect(orders.length, 1);
      expect(prepares, 2);
    },
  );
  test(
    'unknown accepted checkout recovery inspects exact order without another create',
    () async {
      var retained = payment('order'), creates = 0, reconciles = 0;
      Future<Map<String, Object?>> handle(Map<String, Object?> c) async {
        switch (c['action']) {
          case 'subscription.list':
            return page('subscriptions', [subscription()]);
          case 'subscription.detail':
            return subscription();
          case 'subscription.history':
            return history();
          case 'payment.list':
            return page('orders', [retained]);
          case 'payment.detail':
            return retained;
          case 'payment.checkout':
            creates++;
            retained = payment('order', creation: 'unknown');
            throw const CloudStatusUnavailable();
          case 'payment.reconcile':
            reconciles++;
            return retained;
        }
        throw StateError('Unexpected action');
      }

      final j = CloudCommercialJourney(
        scope: scope(),
        gateway: Gateway(handle),
        intents: FileCloudCommercialIntentStore(file),
        now: () => now,
      );
      await j.loadPayment('order');
      await j.createCheckout(acknowledged: true);
      expect(j.uncertain, true);
      expect(creates, 1);
      await j.retryIntent(j.recovery.single, acknowledged: true);
      expect(j.failed, false);
      expect(j.recovery, isEmpty);
      expect(creates, 1);
      expect(reconciles, 1);
      expect(j.selectedPayment!.creation, 'unknown');
      expect(j.selectedPayment!.paymentVerified, false);
      expect(j.lastCheckout, isNull);
    },
  );
  test(
    'changed Accounts generation cannot persist or dispatch late commercial work',
    () async {
      final held = Completer<Map<String, Object?>>();
      var prepares = 0;
      final gateway = Gateway((c) async {
        if (c['action'] == 'subscription.detail') return held.future;
        if (c['action'] == 'payment.prepare') prepares++;
        throw StateError('Unexpected action');
      });
      final j = CloudCommercialJourney(
        scope: scope(),
        gateway: gateway,
        intents: FileCloudCommercialIntentStore(file),
        now: () => now,
      );
      final work = j.loadSubscription('sub');
      gateway.sessionGeneration = 'sessionB';
      held.complete(subscription());
      await work;
      expect(j.connected, false);
      expect(j.selectedSubscription, isNull);
      await j.preparePayment(acknowledged: true);
      expect(prepares, 0);
      expect(await file.exists(), false);
      gateway.sessionGeneration = 'sessionA';
      expect(j.connected, false);
    },
  );
  test(
    'confirmed write followed by failed refresh is never reported as an uncertain dispatch',
    () async {
      var committed = false;
      Map<String, Object?>? retained;
      final gateway = Gateway((c) async {
        switch (c['action']) {
          case 'subscription.detail':
            return subscription();
          case 'subscription.history':
            return history();
          case 'payment.prepare':
            committed = true;
            return retained = payment(c['order'] as String);
          case 'payment.detail':
            throw const CloudStatusUnavailable();
        }
        throw StateError('Unexpected action');
      });
      final j = CloudCommercialJourney(
        scope: scope(),
        gateway: gateway,
        intents: FileCloudCommercialIntentStore(file),
        now: () => now,
      );
      await j.loadSubscription('sub');
      await j.preparePayment(acknowledged: true);
      expect(committed, true);
      expect(j.failed, true);
      expect(j.lastActionConfirmed, true);
      expect(j.uncertain, false);
      expect(j.recovery, isEmpty);
      expect(j.selectedPayment!.order, retained!['order']);
    },
  );
  test(
    'late durable preparation after workflow timeout cannot start HTTP or rotate its saved order',
    () async {
      var prepares = 0;
      final held = HeldStore(FileCloudCommercialIntentStore(file));
      final gateway = Gateway((c) async {
        if (c['action'] == 'subscription.detail') return subscription();
        if (c['action'] == 'subscription.history') return history();
        if (c['action'] == 'payment.prepare') {
          prepares++;
          return payment(c['order'] as String);
        }
        throw StateError('Unexpected action');
      });
      final j = CloudCommercialJourney(
        scope: scope(),
        gateway: gateway,
        intents: held,
        now: () => now,
        timeout: const Duration(milliseconds: 100),
      );
      await j.loadSubscription('sub');
      expect(j.failed, false);
      await j.preparePayment(acknowledged: true);
      expect(j.failed, true);
      expect(j.uncertain, false);
      expect(j.busy, false);
      expect(prepares, 0);
      held.gate.complete();
      await held.completion!;
      await Future<void>.delayed(Duration.zero);
      expect(prepares, 0);
      final saved = (await held.inner.list(scope())).single;
      expect(saved.command['action'], 'payment.prepare');
      expect(saved.command['order'], saved.target['order']);
      expect(j.selectedPayment, isNull);
    },
  );
  test(
    'changed reviewed subscription terms fail before durable intent or preparation dispatch',
    () async {
      var reads = 0, prepares = 0;
      final gateway = Gateway((c) async {
        if (c['action'] == 'subscription.detail') {
          reads++;
          final value = subscription();
          if (reads > 1) {
            final plan = Map<String, Object?>.from(value['plan'] as Map);
            plan['price'] = {'amount': 950, 'currency': 'USD', 'exponent': 2};
            value['plan'] = plan;
          }
          return value;
        }
        if (c['action'] == 'subscription.history') return history();
        if (c['action'] == 'payment.prepare') prepares++;
        throw StateError('Unexpected action');
      });
      final j = CloudCommercialJourney(
        scope: scope(),
        gateway: gateway,
        intents: FileCloudCommercialIntentStore(file),
        now: () => now,
      );
      await j.loadSubscription('sub');
      await j.preparePayment(acknowledged: true);
      expect(j.failed, true);
      expect(j.uncertain, false);
      expect(prepares, 0);
      expect(await FileCloudCommercialIntentStore(file).list(scope()), isEmpty);
    },
  );
}
