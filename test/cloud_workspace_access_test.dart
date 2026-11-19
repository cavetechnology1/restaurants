import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_workspace_access.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_accounts_session_provider.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_installation_intent_store.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_commercial_status.dart';
// ignore: avoid_relative_lib_imports
import '../lib/features/settings/widgets/cloud_workspace_card.dart';

class Broker implements CloudAccountsBroker {
  Broker(this.product);
  final String product;
  Completer<CloudAccountsGrant>? wait;
  @override
  Future<CloudAccountsGrant> connect() async =>
      wait?.future ??
      CloudAccountsGrant(
        token: 'fake',
        issuer: 'https://accounts.cave.technology',
        audience: 'https://cloud.cave.technology',
        clientId: 'cave-$product-native',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
      );
  @override
  Future<void> revoke(CloudAccountsGrant grant) async {}
}

void main() {
  final wire =
      jsonDecode(
            File('tool/cloud_native_status_fixture.json').readAsStringSync(),
          )
          as Map;
  final product = wire['binding']['product'] as String;
  late CloudWorkspaceAccess access;
  late Broker broker;
  Completer<CloudInstallationIntent>? intentDelay, rotateDelay;
  late List<String> actions;
  late int prepares, rotations;
  late bool denyStatus;
  late String availability;
  Completer<http.Response>? delayed, repairDelay;
  setUp(() {
    actions = [];
    broker = Broker(product);
    intentDelay = null;
    rotateDelay = null;
    prepares = 0;
    rotations = 0;
    denyStatus = false;
    availability = 'organizations';
    delayed = null;
    repairDelay = null;
    access = CloudWorkspaceAccess(
      product: product,
      broker: broker,
      prepareOrganizationIntent:
          (name) async => CloudOrganizationIntent(
            organization: 'new-org',
            name: name,
            key: 'create-one',
          ),
      rotateCanceledIntent: (binding) async {
        rotations++;
        if (rotateDelay != null) return rotateDelay!.future;
        return CloudInstallationIntent(
          binding: CloudProductBinding(
            organization: binding.organization,
            product: binding.product,
            instance: binding.instance,
            subscription: 'new-sub',
          ),
          key: 'bind-one',
        );
      },
      prepareIntent: (organization) async {
        prepares++;
        if (intentDelay != null) return intentDelay!.future;
        return CloudInstallationIntent(
          binding: CloudProductBinding(
            organization: organization,
            product: product,
            instance: 'register',
            subscription: 'sub',
          ),
          key: 'bind-one',
        );
      },
      httpClient: MockClient((r) async {
        final action =
            (jsonDecode(r.body)['action'] ?? 'entitlement') as String;
        actions.add(action);
        final name =
            action == 'entitlement'
                ? 'canceled'
                : action == 'workspace.organizations'
                ? availability
                : action == 'workspace.reconcile'
                ? 'reconciled'
                : action == 'organization.create'
                ? 'created'
                : action == 'installation.bind'
                ? 'bound'
                : 'plans';
        if (action == 'workspace.reconcile' && repairDelay != null) {
          return repairDelay!.future;
        }
        return delayed?.future ??
            http.Response(
              jsonEncode({
                ...Map<String, dynamic>.from(wire[name]['body']),
                if (action == 'entitlement')
                  'evaluatedAt': DateTime.now().millisecondsSinceEpoch,
              }),
              action == 'entitlement' && denyStatus ? 503 : 200,
              headers: {
                'content-type': 'application/json',
                'cache-control': 'no-store',
              },
            );
      }),
    );
  });
  tearDown(() => access.dispose());
  test(
    'repair is explicit bounded and fresh revision checked without bind',
    () async {
      await access.connect();
      availability = 'notIndexed';
      expect(
        await access.repairKnownOrganizations(['org'], acknowledged: false),
        false,
      );
      expect(
        await access.repairKnownOrganizations([
          'org',
          'org',
        ], acknowledged: true),
        false,
      );
      expect(actions, isEmpty);
      expect(
        await access.repairKnownOrganizations(['org'], acknowledged: true),
        true,
      );
      expect(actions, ['workspace.organizations', 'workspace.reconcile']);
      expect(access.plans, null);
      expect(prepares, 0);
      expect(access.currentWorkspace, false);
    },
  );
  test('logout while repair preflight waits prevents mutation', () async {
    await access.connect();
    delayed = Completer<http.Response>();
    final pending = access.repairKnownOrganizations([
      'org',
    ], acknowledged: true);
    await Future<void>.delayed(Duration.zero);
    expect(
      await access.repairKnownOrganizations(['org'], acknowledged: true),
      false,
    );
    await access.disconnect();
    delayed!.complete(
      http.Response(
        jsonEncode(wire['notIndexed']['body']),
        200,
        headers: {
          'content-type': 'application/json',
          'cache-control': 'no-store',
        },
      ),
    );
    await expectLater(pending, throwsA(anything));
    expect(actions, ['workspace.organizations']);
    expect(access.plans, null);
  });
  test(
    'logout during sent repair does not restore workspace or auto retry',
    () async {
      await access.connect();
      availability = 'notIndexed';
      repairDelay = Completer<http.Response>();
      final pending = access.repairKnownOrganizations([
        'org',
      ], acknowledged: true);
      while (!actions.contains('workspace.reconcile')) {
        await Future<void>.delayed(Duration.zero);
      }
      await access.disconnect();
      repairDelay!.complete(
        http.Response(
          jsonEncode(wire['reconciled']['body']),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        ),
      );
      await expectLater(pending, throwsA(anything));
      expect(actions, ['workspace.organizations', 'workspace.reconcile']);
      expect(access.currentWorkspace, false);
      expect(access.plans, null);
    },
  );
  testWidgets('repair cancel and stale dialog cannot send requests', (
    tester,
  ) async {
    await access.connect();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloudWorkspaceCard(access: access),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('workspace-repair')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('workspace-repair-ids')),
      'org',
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(actions, isEmpty);
    await tester.tap(find.byKey(const Key('workspace-repair')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('workspace-repair-ids')),
      'org',
    );
    await access.disconnect();
    await tester.tap(find.byKey(const Key('workspace-repair-confirm')));
    await tester.pumpAndSettle();
    expect(actions, isEmpty);
  });
  testWidgets('confirmed repair rereads list but never binds or enrolls', (
    tester,
  ) async {
    await access.connect();
    availability = 'notIndexed';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloudWorkspaceCard(access: access),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('workspace-repair')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('workspace-repair-ids')),
      'org',
    );
    await tester.tap(find.byKey(const Key('workspace-repair-confirm')));
    await tester.pumpAndSettle();
    expect(actions, [
      'workspace.organizations',
      'workspace.reconcile',
      'workspace.organizations',
    ]);
    expect(prepares, 0);
    expect(access.plans, null);
  });
  test(
    'no startup IO; explicit selection creates only binding and plan journey',
    () async {
      expect(actions, isEmpty);
      expect(access.offlineAvailable, true);
      await access.connect();
      await access.discover();
      expect(access.currentWorkspace, true);
      expect(await access.bind('org', acknowledged: false), false);
      expect(prepares, 0);
      expect(await access.bind('org', acknowledged: true), true);
      expect(prepares, 1);
      expect(actions, ['workspace.organizations', 'installation.bind']);
      expect(access.plans, isNotNull);
      await access.disconnect();
      expect(access.plans, isNull);
      expect(access.organizations, isEmpty);
      expect(access.offlineAvailable, true);
    },
  );
  test('unknown or unavailable organization cannot bind', () async {
    await access.connect();
    availability = 'notIndexed';
    await access.discover();
    expect(access.availability, 'not_indexed');
    expect(access.currentWorkspace, false);
    expect(await access.bind('org', acknowledged: true), false);
    expect(prepares, 0);
  });
  test('signout while discovery waits never restores old names', () async {
    await access.connect();
    delayed = Completer<http.Response>();
    final pending = access.discover();
    await Future<void>.delayed(Duration.zero);
    await access.disconnect();
    delayed!.complete(
      http.Response(
        jsonEncode(wire['organizations']['body']),
        200,
        headers: {
          'content-type': 'application/json',
          'cache-control': 'no-store',
        },
      ),
    );
    await expectLater(pending, throwsA(anything));
    expect(access.organizations, isEmpty);
    expect(access.plans, isNull);
  });
  testWidgets(
    'setup has no automatic login and shows partial coverage after explicit connection',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudWorkspaceCard(access: access),
            ),
          ),
        ),
      );
      expect(actions, isEmpty);
      expect(
        find.text(
          'Free offline use never requires an account or organization.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('workspace-connect')));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Only known memberships are listed; this may not be your complete list.',
        ),
        findsOneWidget,
      );
      expect(actions, ['workspace.organizations']);
    },
  );
  testWidgets(
    'new organization is an explicit confirmed action without binding or enrollment',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudWorkspaceCard(access: access),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('workspace-connect')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('workspace-create')));
      await tester.tap(find.byKey(const Key('workspace-create')));
      await tester.pumpAndSettle();
      expect(actions, ['workspace.organizations']);
      await tester.enterText(
        find.byKey(const Key('workspace-new-name')),
        'New fictional organization',
      );
      await tester.tap(find.byKey(const Key('workspace-create-confirm')));
      await tester.pumpAndSettle();
      expect(actions, [
        'workspace.organizations',
        'organization.create',
        'workspace.organizations',
      ]);
      expect(access.plans, isNull);
      expect(prepares, 0);
    },
  );
  testWidgets(
    'organization selection requires a single explicit binding confirmation',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudWorkspaceCard(access: access),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('workspace-connect')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(DropdownButtonFormField<String>));
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fictional').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('workspace-bind')));
      await tester.tap(find.byKey(const Key('workspace-bind')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(prepares, 0);
      await tester.tap(
        find.widgetWithText(FilledButton, 'Link installation').last,
      );
      await tester.pumpAndSettle();
      expect(prepares, 1);
      expect(actions.where((a) => a == 'installation.bind').length, 1);
      expect(actions.where((a) => a == 'catalog.accept'), isEmpty);
      expect(access.plans, isNotNull);
    },
  );
  test('changing organization clears the old tenant plan context', () async {
    await access.connect();
    await access.discover();
    await access.bind('org', acknowledged: true);
    expect(access.boundOrganization, 'org');
    expect(access.plans, isNotNull);
    access.clearPlans();
    expect(access.plans, isNull);
    expect(access.boundOrganization, isNull);
    expect(access.currentWorkspace, true);
  });
  test('logout during durable intent preparation cannot send a bind', () async {
    await access.connect();
    await access.discover();
    intentDelay = Completer<CloudInstallationIntent>();
    final result = access.bind('org', acknowledged: true);
    await Future<void>.delayed(Duration.zero);
    await access.disconnect();
    intentDelay!.complete(
      CloudInstallationIntent(
        binding: CloudProductBinding(
          organization: 'org',
          product: product,
          instance: 'register',
          subscription: 'sub',
        ),
        key: 'bind-one',
      ),
    );
    expect(await result, false);
    expect(actions, ['workspace.organizations']);
    expect(access.plans, isNull);
  });
  test('logout during binding HTTP never installs a late journey', () async {
    await access.connect();
    await access.discover();
    delayed = Completer<http.Response>();
    final result = access.bind('org', acknowledged: true);
    await Future<void>.delayed(Duration.zero);
    await access.disconnect();
    delayed!.complete(
      http.Response(
        jsonEncode(wire['bound']['body']),
        200,
        headers: {
          'content-type': 'application/json',
          'cache-control': 'no-store',
        },
      ),
    );
    await expectLater(result, throwsA(anything));
    expect(access.plans, isNull);
  });
  testWidgets(
    'cancel create dialog performs no write or installation preparation',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudWorkspaceCard(access: access),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('workspace-connect')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('workspace-create')));
      await tester.tap(find.byKey(const Key('workspace-create')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(actions, ['workspace.organizations']);
      expect(prepares, 0);
    },
  );
  testWidgets(
    'cancel pending connect keeps offline available and suppresses discovery',
    (tester) async {
      broker.wait = Completer<CloudAccountsGrant>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudWorkspaceCard(access: access),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('workspace-connect')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('workspace-cancel')));
      await tester.pump();
      broker.wait!.complete(
        CloudAccountsGrant(
          token: 'late',
          issuer: 'https://accounts.cave.technology',
          audience: 'https://cloud.cave.technology',
          clientId: 'cave-$product-native',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        ),
      );
      await tester.pumpAndSettle();
      expect(actions, isEmpty);
      expect(access.connected, false);
      expect(access.offlineAvailable, true);
    },
  );
  testWidgets(
    'replacing setup during connect invalidates old issuance before discovery',
    (tester) async {
      broker.wait = Completer<CloudAccountsGrant>();
      Widget screen(CloudWorkspaceAccess value) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: CloudWorkspaceCard(access: value)),
        ),
      );
      await tester.pumpWidget(screen(access));
      await tester.tap(find.byKey(const Key('workspace-connect')));
      await tester.pump();
      final replacement = CloudWorkspaceAccess(
        product: product,
        broker: Broker(product),
        prepareIntent: access.prepareIntent,
        httpClient: MockClient((r) async {
          fail('No replacement HTTP expected');
        }),
      );
      await tester.pumpWidget(screen(replacement));
      await tester.pump();
      broker.wait!.complete(
        CloudAccountsGrant(
          token: 'late',
          issuer: 'https://accounts.cave.technology',
          audience: 'https://cloud.cave.technology',
          clientId: 'cave-$product-native',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        ),
      );
      await tester.pumpAndSettle();
      expect(actions, isEmpty);
      expect(access.connected, false);
      expect(replacement.connected, false);
      await tester.pumpWidget(const SizedBox());
      replacement.dispose();
    },
  );
  testWidgets('cancel binding dialog does not prepare or send a binding', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloudWorkspaceCard(access: access),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('workspace-connect')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(DropdownButtonFormField<String>));
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fictional').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('workspace-bind')));
    await tester.tap(find.byKey(const Key('workspace-bind')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(prepares, 0);
    expect(actions, ['workspace.organizations']);
  });
  testWidgets(
    'choosing B removes an already bound A plan card before further requests',
    (tester) async {
      await access.connect();
      await access.discover();
      await access.bind('org', acknowledged: true);
      access.organizations = [
        ...access.organizations,
        {'organization': 'other', 'name': 'Other business', 'role': 'owner'},
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudWorkspaceCard(access: access),
            ),
          ),
        ),
      );
      expect(find.text('Fictional (org)'), findsOneWidget);
      final before = actions.length;
      await tester.ensureVisible(find.byType(DropdownButtonFormField<String>));
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Other business').last);
      await tester.pumpAndSettle();
      expect(access.plans, isNull);
      expect(find.text('Fictional (org)'), findsNothing);
      expect(actions.length, before);
    },
  );
  test(
    'new request requires fresh canceled status and never enrolls automatically',
    () async {
      await access.connect();
      await access.discover();
      await access.bind('org', acknowledged: true);
      await access.plans!.refreshEnrollment();
      expect(access.plans!.canceled, true);
      expect(await access.startNewRequest(acknowledged: false), false);
      expect(rotations, 0);
      expect(await access.startNewRequest(acknowledged: true), true);
      expect(rotations, 1);
      expect(access.plans!.binding.subscription, 'new-sub');
      expect(access.plans!.pending, false);
      expect(actions.where((a) => a == 'catalog.accept'), isEmpty);
      expect(actions.where((a) => a == 'entitlement').length, 2);
    },
  );
  test(
    'failed fresh status never rotates a previously canceled request',
    () async {
      await access.connect();
      await access.discover();
      await access.bind('org', acknowledged: true);
      await access.plans!.refreshEnrollment();
      denyStatus = true;
      expect(await access.startNewRequest(acknowledged: true), false);
      expect(rotations, 0);
      expect(access.plans!.binding.subscription, 'sub');
    },
  );
  testWidgets(
    'confirmed fresh request checks status and replaces only local request identity',
    (tester) async {
      await access.connect();
      await access.discover();
      await access.bind('org', acknowledged: true);
      await access.plans!.refreshEnrollment();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CloudWorkspaceCard(access: access),
            ),
          ),
        ),
      );
      final button = find.byKey(const Key('cloud-new-request'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(rotations, 0);
      await tester.tap(find.byKey(const Key('cloud-confirm-new-request')));
      await tester.pumpAndSettle();
      expect(rotations, 1);
      expect(access.plans!.binding.subscription, 'new-sub');
      expect(actions.where((a) => a == 'catalog.accept'), isEmpty);
    },
  );
  test('repeated fresh-request clicks cannot rotate twice', () async {
    await access.connect();
    await access.discover();
    await access.bind('org', acknowledged: true);
    await access.plans!.refreshEnrollment();
    final results = await Future.wait([
      access.startNewRequest(acknowledged: true),
      access.startNewRequest(acknowledged: true),
    ]);
    expect(results.where((v) => v).length, 1);
    expect(rotations, 1);
  });
  test(
    'logout during local rotation cannot install a late request journey',
    () async {
      await access.connect();
      await access.discover();
      await access.bind('org', acknowledged: true);
      await access.plans!.refreshEnrollment();
      rotateDelay = Completer<CloudInstallationIntent>();
      final result = access.startNewRequest(acknowledged: true);
      await Future<void>.delayed(Duration.zero);
      expect(rotations, 1);
      await access.disconnect();
      rotateDelay!.complete(
        CloudInstallationIntent(
          binding: CloudProductBinding(
            organization: 'org',
            product: product,
            instance: 'register',
            subscription: 'new-sub',
          ),
          key: 'bind-one',
        ),
      );
      expect(await result, false);
      expect(access.plans, isNull);
      expect(actions.where((a) => a == 'catalog.accept'), isEmpty);
    },
  );
  test(
    'an already busy status refresh cannot be mistaken for fresh verification',
    () async {
      await access.connect();
      await access.discover();
      await access.bind('org', acknowledged: true);
      await access.plans!.refreshEnrollment();
      expect(access.plans!.canceled, true);
      delayed = Completer<http.Response>();
      final refresh = access.plans!.refreshEnrollment();
      await Future<void>.delayed(Duration.zero);
      expect(access.plans!.busy, true);
      expect(await access.startNewRequest(acknowledged: true), false);
      expect(rotations, 0);
      delayed!.complete(
        http.Response(
          jsonEncode({
            ...Map<String, dynamic>.from(wire['canceled']['body']),
            'evaluatedAt': DateTime.now().millisecondsSinceEpoch,
          }),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        ),
      );
      await refresh;
      expect(rotations, 0);
    },
  );
}
