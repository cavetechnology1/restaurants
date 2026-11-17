import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_plan_journey.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_commercial_status.dart';

final binding = CloudProductBinding(
  subscription: 'sub',
  organization: 'org',
  product: 'pos',
  instance: 'register',
);
Map<String, dynamic> catalog() => {
  'product': 'pos',
  'name': 'POS',
  'revision': 1,
  'capabilities': [
    {'id': 'reports', 'kind': 'feature', 'unit': null},
    {'id': 'registers', 'kind': 'quantity', 'unit': 'register'},
  ],
  'plans': [
    {
      'id': 'standard',
      'name': 'Standard',
      'audience': {'kind': 'public'},
      'price': {'amount': 100, 'currency': 'USD', 'exponent': 2},
      'billing': 'monthly',
      'features': ['reports'],
      'limits': {'registers': 2},
    },
  ],
};

class Fake implements CloudPlanGateway {
  @override
  String? sessionGeneration = 'A';
  int lists = 0, requests = 0;
  Completer<Object?>? delayed;
  Object? result;
  CloudPlanOperation? operation;
  @override
  Future<Object?> plans(CloudProductBinding b, CloudPlanOperation op) async {
    lists++;
    operation = op;
    return delayed?.future ?? result ?? catalog();
  }

  @override
  Future<Object?> requestPending(
    CloudProductBinding b,
    String plan,
    int revision,
    CloudPlanOperation op,
  ) async {
    requests++;
    operation = op;
    expect(b.subscription, 'sub');
    expect(plan, 'standard');
    expect(revision, 1);
    return delayed?.future ??
        result ??
        {'subscription': 'sub', 'state': 'pending', 'replayed': false};
  }
}

void main() {
  test(
    'actual native catalog and pending acceptance response shapes',
    () async {
      final wire =
          jsonDecode(
                File(
                  'tool/cloud_native_status_fixture.json',
                ).readAsStringSync(),
              )
              as Map;
      final scope = wire['binding'] as Map;
      final b = CloudProductBinding(
        subscription: scope['subscription'],
        organization: scope['organization'],
        product: scope['product'],
        instance: scope['instance'],
      );
      final g = Fake()..result = (wire['plans'] as Map)['body'];
      final c = CloudPlanJourney(binding: b, gateway: g);
      await c.load();
      expect(c.failed, false);
      expect(c.catalog!.product, b.product);
      expect(g.requests, 0);
      g.result = (wire['accepted'] as Map)['body'];
      await c.requestPending('standard');
      expect(c.pending, true);
      expect(c.offlineAvailable, true);
    },
  );

  test('free offline needs no session or gateway', () async {
    final c = CloudPlanJourney(binding: binding);
    await c.load();
    expect(c.offlineAvailable, true);
    expect(c.connected, false);
    expect(c.catalog, null);
  });
  test('catalog strict scope and immutable display values', () {
    final c = CloudPlanCatalog.parse(catalog(), binding);
    expect(c.plans.single.amount, 100);
    expect(() => c.plans.clear(), throwsUnsupportedError);
    expect(() => c.plans.single.limits.clear(), throwsUnsupportedError);
    expect(c.plans.single.limitUnits, {'registers': 'register'});
    expect(() => c.plans.single.limitUnits.clear(), throwsUnsupportedError);
    for (final mutation in [
      catalog()..['product'] = 'other',
      catalog()..['revision'] = 0,
      catalog()..['extra'] = true,
    ]) {
      expect(
        () => CloudPlanCatalog.parse(mutation, binding),
        throwsFormatException,
      );
    }
  });
  test(
    'private foreign offers, duplicate IDs and malformed money rejected',
    () {
      for (final kind in [
        'foreign',
        'duplicate',
        'money',
        'feature',
        'limit',
      ]) {
        final c = catalog();
        final plans = c['plans'] as List;
        final p = plans.first as Map;
        if (kind == 'foreign') {
          p['audience'] = {'kind': 'organization', 'organization': 'other'};
        }
        if (kind == 'duplicate') plans.add(p);
        if (kind == 'money') {
          p['price'] = {'amount': 1.2, 'currency': 'USD', 'exponent': 2};
        }
        if (kind == 'feature') p['features'] = ['unknown'];
        if (kind == 'limit') p['limits'] = {'registers': -1};
        expect(
          () => CloudPlanCatalog.parse(c, binding),
          throwsFormatException,
          reason: kind,
        );
      }
    },
  );
  test('load never auto enrolls; explicit pending response only', () async {
    final g = Fake(), c = CloudPlanJourney(binding: binding, gateway: Fake());
    c.dispose();
    final j = CloudPlanJourney(binding: binding, gateway: g);
    await j.load();
    expect(g.requests, 0);
    await j.requestPending('standard');
    expect(j.pending, true);
    expect(j.offlineAvailable, true);
    await j.requestPending('standard');
    expect(g.requests, 1);
  });
  test('unloaded or unknown plan cannot enroll', () async {
    final g = Fake(), j = CloudPlanJourney(binding: binding, gateway: Fake());
    await expectLater(j.requestPending('standard'), throwsArgumentError);
    final c = CloudPlanJourney(binding: binding, gateway: g);
    await c.load();
    await expectLater(c.requestPending('other'), throwsArgumentError);
    expect(g.requests, 0);
  });
  test('repeat clicks share busy guard', () async {
    final g = Fake();
    final c = CloudPlanJourney(binding: binding, gateway: g);
    await c.load();
    g.delayed = Completer<Object?>();
    final f = c.requestPending('standard');
    await c.requestPending('standard');
    expect(g.requests, 1);
    g.delayed!.complete({
      'subscription': 'sub',
      'state': 'pending',
      'replayed': true,
    });
    await f;
    expect(c.pending, true);
  });
  test('signout during load suppresses late results', () async {
    final g = Fake()..delayed = Completer<Object?>();
    final c = CloudPlanJourney(binding: binding, gateway: g);
    final f = c.load();
    g.sessionGeneration = null;
    expect(c.catalog, null);
    expect(g.operation!.current, false);
    g.delayed!.complete(catalog());
    await f;
    expect(c.catalog, null);
    expect(c.busy, false);
  });
  test('cancel and dispose suppress late results', () async {
    for (final dispose in [false, true]) {
      final g = Fake()..delayed = Completer<Object?>();
      final c = CloudPlanJourney(binding: binding, gateway: g);
      final f = c.load();
      dispose ? c.dispose() : c.cancel();
      g.delayed!.complete(catalog());
      await f;
      expect(c.catalog, null);
      expect(g.operation!.current, false);
    }
  });
  test(
    'enrollment timeout remains uncertain, no automatic/new retry',
    () async {
      final g = Fake();
      final c = CloudPlanJourney(
        binding: binding,
        gateway: g,
        timeout: Duration(milliseconds: 5),
      );
      await c.load();
      g.delayed = Completer<Object?>();
      await c.requestPending('standard');
      expect(c.enrollmentUncertain, true);
      expect(g.operation!.current, false);
      c.cancel();
      expect(c.enrollmentUncertain, true);
      await c.requestPending('standard');
      expect(g.requests, 1);
      g.delayed!.complete({
        'subscription': 'sub',
        'state': 'pending',
        'replayed': false,
      });
      await Future<void>.delayed(Duration.zero);
      expect(c.pending, false);
    },
  );
  test('activation or wrong subscription is never a pending success', () async {
    for (final result in [
      {'subscription': 'sub', 'state': 'active', 'replayed': false},
      {'subscription': 'other', 'state': 'pending', 'replayed': false},
    ]) {
      final g = Fake();
      final c = CloudPlanJourney(binding: binding, gateway: g);
      await c.load();
      g.result = result;
      await c.requestPending('standard');
      expect(c.pending, false);
      expect(c.enrollmentUncertain, true);
      expect(c.failed, true);
    }
  });
  test('explicit unpublished catalog is empty and cannot enroll', () async {
    final absent = {
      'product': binding.product,
      'revision': null,
      'plans': <Object?>[],
      'availability': 'not_published',
    };
    final parsed = CloudPlanCatalog.parse(absent, binding);
    expect(parsed.published, false);
    expect(parsed.plans, isEmpty);
    expect(parsed.revision, null);
    final gateway = Fake()..result = absent;
    final journey = CloudPlanJourney(binding: binding, gateway: gateway);
    await journey.load();
    await expectLater(journey.requestPending('standard'), throwsArgumentError);
    expect(gateway.requests, 0);
    expect(journey.offlineAvailable, true);
    journey.dispose();
    expect(
      () => CloudPlanCatalog.parse({...absent, 'product': 'foreign'}, binding),
      throwsFormatException,
    );
    expect(
      () => CloudPlanCatalog.parse({...absent, 'revision': 1}, binding),
      throwsFormatException,
    );
    expect(
      () => CloudPlanCatalog.parse({
        ...absent,
        'plans': [{}],
      }, binding),
      throwsFormatException,
    );
  });
}
