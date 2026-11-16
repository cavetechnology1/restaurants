import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_plan_http_gateway.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_status_http_transport.dart';

class Sessions implements CloudSessionProvider {
  @override
  String? currentSessionKey = 'session';
  @override
  Future<CloudSessionLease> lease() async => CloudSessionLease(
    token: 'fake',
    issuer: HttpCloudPlanGateway.accountsIssuer,
    audience: 'https://cloud.cave.technology',
    clientId: 'fake-native',
    sessionKey: 'session',
    expiresAt: DateTime.utc(2027),
  );
}

void main() {
  final wire =
      jsonDecode(
            File('tool/cloud_native_status_fixture.json').readAsStringSync(),
          )
          as Map;
  final product = wire['binding']['product'] as String;
  late Sessions sessions;
  late String response;
  late Map<String, dynamic>? overrideBody;
  late List<Map> calls;
  late HttpCloudPlanGateway gateway;
  setUp(() {
    sessions = Sessions();
    response = 'organizations';
    overrideBody = null;
    calls = [];
    gateway = HttpCloudPlanGateway(
      origin: Uri.parse('https://cloud.cave.technology'),
      accountsAudience: 'https://cloud.cave.technology',
      accountsClientId: 'fake-native',
      sessions: sessions,
      now: () => DateTime.utc(2026),
      httpClient: MockClient((r) async {
        expect(r.url.path, '/native/$product/v1/commands');
        expect(r.headers.containsKey('origin'), false);
        expect(r.headers.containsKey('cookie'), false);
        calls.add(jsonDecode(r.body) as Map);
        return http.Response(
          jsonEncode(overrideBody ?? wire[response]['body']),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        );
      }),
    );
  });
  test('explicit repair consumes actual Cloud revision and coverage', () async {
    response = 'reconciled';
    await gateway.reconcileOrganizations(
      product: product,
      organizations: ['org'],
      expectedRevision: null,
      acknowledged: true,
      isCurrent: () => true,
    );
    expect(calls.single['expectedRevision'], null);
    expect(calls.single['organizations'], ['org']);
    response = 'reconciledAgain';
    await gateway.reconcileOrganizations(
      product: product,
      organizations: ['org'],
      expectedRevision: 1,
      acknowledged: true,
      isCurrent: () => true,
    );
    calls.clear();
    for (final ids in [
      <String>[],
      ['org', 'org'],
      ['../org'],
      ['toString'],
      List.generate(101, (i) => 'org$i'),
    ]) {
      await expectLater(
        gateway.reconcileOrganizations(
          product: product,
          organizations: ids,
          expectedRevision: null,
          acknowledged: true,
          isCurrent: () => true,
        ),
        throwsA(isA<CloudStatusUnavailable>()),
      );
    }
    await expectLater(
      gateway.reconcileOrganizations(
        product: product,
        organizations: ['org'],
        expectedRevision: null,
        acknowledged: false,
        isCurrent: () => true,
      ),
      throwsA(isA<CloudStatusUnavailable>()),
    );
    expect(calls, isEmpty);
  });
  test(
    'repair refuses malformed, wrong revision and stale session output',
    () async {
      for (final body in [
        {
          'revision': 1.0,
          'coverage': 'known_memberships_only',
          'changed': true,
        },
        {'revision': 2, 'coverage': 'known_memberships_only', 'changed': true},
        {'revision': 1, 'coverage': 'all', 'changed': true},
        {'revision': 1, 'coverage': 'known_memberships_only', 'changed': false},
      ]) {
        overrideBody = body;
        await expectLater(
          gateway.reconcileOrganizations(
            product: product,
            organizations: ['org'],
            expectedRevision: null,
            acknowledged: true,
            isCurrent: () => true,
          ),
          throwsA(isA<CloudStatusUnavailable>()),
        );
      }
      calls.clear();
      await expectLater(
        gateway.reconcileOrganizations(
          product: product,
          organizations: ['org'],
          expectedRevision: null,
          acknowledged: true,
          isCurrent: () => false,
        ),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(calls, isEmpty);
    },
  );
  test(
    'explicit new organization uses actual reviewed Cloud response',
    () async {
      response = 'created';
      final result = await gateway.createOrganization(
        product: product,
        organization: 'new-org',
        name: 'New fictional organization',
        key: 'create-one',
        acknowledged: true,
        isCurrent: () => true,
      );
      expect(result['role'], 'owner');
      expect(calls.single['action'], 'organization.create');
      calls.clear();
      await expectLater(
        gateway.createOrganization(
          product: product,
          organization: 'new-org',
          name: 'New fictional organization',
          key: 'create-one',
          acknowledged: false,
          isCurrent: () => true,
        ),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(calls, isEmpty);
    },
  );
  test('actual Cloud source discovery and explicit binding fixtures', () async {
    final page = await gateway.organizations(product, isCurrent: () => true);
    expect(page['availability'], 'indexed');
    expect((page['organizations'] as List).single['name'], 'Fictional');
    expect(calls.single['revision'], null);
    expect(calls.single['offset'], 0);
    response = 'bound';
    final bound = await gateway.bindInstallation(
      product: product,
      organization: 'org',
      instance: 'register',
      key: 'bind-one',
      acknowledged: true,
      isCurrent: () => true,
    );
    expect(bound['state'], 'bound');
    expect(calls.last['key'], 'bind-one');
    expect(calls.any((r) => r['action'] == 'catalog.accept'), false);
  });
  test('missing index stays distinct from empty indexed membership', () async {
    response = 'notIndexed';
    final r = await gateway.organizations(product, isCurrent: () => true);
    expect(r['availability'], 'not_indexed');
    expect(calls.length, 1);
  });
  test('repair marker is unavailable, not proof of an empty account', () async {
    overrideBody = {
      'availability': 'repair_needed',
      'organizations': [],
      'revision': null,
      'next': null,
    };
    final r = await gateway.organizations(product, isCurrent: () => true);
    expect(r['availability'], 'repair_needed');
    expect(calls.length, 1);
  });
  test('valid next page and binding replay preserve supplied intent', () async {
    overrideBody = {
      ...Map<String, dynamic>.from(wire['organizations']['body']),
      'next': {'revision': 1, 'offset': 25},
    };
    final first = await gateway.organizations(product, isCurrent: () => true);
    expect((first['next'] as Map)['offset'], 25);
    overrideBody = {
      ...Map<String, dynamic>.from(wire['organizations']['body']),
      'organizations': [],
    };
    await gateway.organizations(
      product,
      revision: 1,
      offset: 25,
      isCurrent: () => true,
    );
    expect(calls.last['offset'], 25);
    overrideBody = {
      ...Map<String, dynamic>.from(wire['bound']['body']),
      'replayed': true,
    };
    final bound = await gateway.bindInstallation(
      product: product,
      organization: 'org',
      instance: 'register',
      key: 'bind-one',
      acknowledged: true,
      isCurrent: () => true,
    );
    expect(bound['replayed'], true);
    expect(calls.last['key'], 'bind-one');
  });
  test('reserved actor and identifiers fail closed', () async {
    overrideBody = {
      ...Map<String, dynamic>.from(wire['bound']['body']),
      'actor': 'toString',
    };
    await expectLater(
      gateway.bindInstallation(
        product: product,
        organization: 'org',
        instance: 'register',
        key: 'bind-one',
        acknowledged: true,
        isCurrent: () => true,
      ),
      throwsA(isA<CloudStatusUnavailable>()),
    );
    calls.clear();
    await expectLater(
      gateway.bindInstallation(
        product: product,
        organization: 'org',
        instance: 'valueOf',
        key: 'bind-one',
        acknowledged: true,
        isCurrent: () => true,
      ),
      throwsA(isA<CloudStatusUnavailable>()),
    );
    expect(calls, isEmpty);
  });
  test('invalid page or missing consent never starts HTTP', () async {
    await expectLater(
      gateway.organizations(product, offset: 25, isCurrent: () => true),
      throwsA(isA<CloudStatusUnavailable>()),
    );
    await expectLater(
      gateway.bindInstallation(
        product: product,
        organization: 'org',
        instance: 'register',
        key: 'bind-one',
        acknowledged: false,
        isCurrent: () => true,
      ),
      throwsA(isA<CloudStatusUnavailable>()),
    );
    expect(calls, isEmpty);
  });
  test('canceled and signed-out discovery starts no HTTP', () async {
    await expectLater(
      gateway.organizations(product, isCurrent: () => false),
      throwsA(isA<CloudStatusUnavailable>()),
    );
    sessions.currentSessionKey = null;
    await expectLater(
      gateway.organizations(product, isCurrent: () => true),
      throwsA(isA<CloudStatusUnavailable>()),
    );
    expect(calls, isEmpty);
  });
  test('reject foreign binding response', () async {
    overrideBody = {
      ...Map<String, dynamic>.from(wire['bound']['body']),
      'organization': 'foreign',
    };
    await expectLater(
      gateway.bindInstallation(
        product: product,
        organization: 'org',
        instance: 'register',
        key: 'bind-one',
        acknowledged: true,
        isCurrent: () => true,
      ),
      throwsA(isA<CloudStatusUnavailable>()),
    );
  });
  test('reject malformed roles, duplicates, revision and pagination', () async {
    final valid = Map<String, dynamic>.from(wire['organizations']['body']);
    for (final change in [
      {
        'organizations': [
          {'organization': 'org', 'name': 'x', 'role': 'admin'},
        ],
      },
      {
        'organizations': [
          ...(valid['organizations'] as List),
          ...(valid['organizations'] as List),
        ],
      },
      {
        'next': {'revision': 1, 'offset': 50},
      },
      {'revision': -1},
      {
        'next': {'revision': 1.0, 'offset': 25},
      },
      {
        'next': {'revision': 1, 'offset': 25.0},
      },
      {'coverage': 'complete'},
      {'availability': 'not_indexed'},
    ]) {
      overrideBody = {...valid, ...change};
      await expectLater(
        gateway.organizations(product, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
    }
  });
}
