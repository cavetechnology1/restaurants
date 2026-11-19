import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_installation_intent_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_paid_management_card.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_models.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management.dart';
import 'package:cave_restaurants/core/services/cloud_paid_management_journal.dart';
import 'package:cave_restaurants/core/services/cloud_workspace_access.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

class _Broker implements CloudAccountsBroker {
  _Broker(this.target, this.product);
  final CloudBackendTarget target;
  final String product;
  @override
  Future<CloudAccountsGrant> connect() async => CloudAccountsGrant(
    token: 'fictional_grant',
    issuer: target.accountsOrigin,
    audience: target.publicOrigin,
    clientId: 'cave-$product-native',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
  @override
  Future<void> revoke(CloudAccountsGrant grant) async {}
}

class _NoCustody extends PaidFixtureStore {
  bool unavailable = false;
  @override
  Future<CloudPaidDeviceRecord?> read(CloudPaidScope scope) async {
    calls++;
    if (unavailable) throw UnsupportedError('Fictional custody unavailable');
    return record?.scope.key == scope.key ? record : null;
  }
}

class _Server implements CloudPaidDirectoryGateway {
  _Server(this.target, this.product);
  final String target, product;
  @override
  String? sessionGeneration = 'current';
  final calls = <Map<String, Object?>>[],
      receipts = <String, Map<String, Object?>>{};
  bool loseReply = false, reject = false;
  int revokes = 0, streamRevision = 1, offlineUntil = 30000;
  bool active = true, notIndexed = false;
  String? ownDevice;
  final closures = <String, String>{};
  final device = paidEncode(List.filled(32, 4));
  @override
  Future<Map<String, Object?>> directoryCommand(
    String product,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent() || product != this.product) {
      throw StateError('Stale typed directory request');
    }
    calls.add({...command});
    if (command['action'] == 'workspace.installations.reconcile') {
      notIndexed = false;
      return {
        'schema': 1,
        'targetBinding': target,
        'organization': command['organization'],
        'product': product,
        'revision': 2,
        'coverage': 'known_registered_installations_only',
        'changed': true,
      };
    }
    return {
      'schema': 1,
      'targetBinding': target,
      'availability': notIndexed ? 'not_indexed' : 'indexed',
      'coverage': 'known_registered_installations_only',
      'organization': command['organization'],
      'product': product,
      'installations':
          notIndexed
              ? <Object?>[]
              : [
                {
                  'instance': 'existing',
                  'state': 'bound',
                  'revision': 1,
                  'createdAt': 10000,
                  'activeDeviceCount': active ? 1 : 0,
                },
                {
                  'instance': 'revoked_install',
                  'state': 'revoked',
                  'revision': 2,
                  'createdAt': 10000,
                  'activeDeviceCount': 0,
                },
              ],
      'revision': notIndexed ? null : 2,
      'next': null,
    };
  }

  @override
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    validatePaidCommand(command);
    if (!isCurrent()) throw StateError('stale');
    calls.add({...command});
    if (command['action'] == 'license.devices') {
      Map<String, Object?> row(String d) => {
        'device': d,
        'deviceRevision': 1,
        'createdAt': 10000,
        'createdBy': scope.actor,
        'revision': streamRevision,
        'issuance': d == device ? 'oldLease' : 'localLease',
        'expiresAt': 20000,
        'offlineUntil': offlineUntil,
      };
      return {
        'schema': 1,
        'targetBinding': target,
        ...scope.toQuery(),
        'revision': 1 + revokes,
        'coverage': 'active_registered_devices_only',
        'devices': [
          if (active) row(device),
          if (ownDevice != null) row(ownDevice!),
        ],
      };
    }
    if (command['action'] == 'license.resolve') {
      final intent = Map<String, Object?>.from(command['intent'] as Map),
          response = receipts[intent['request']];
      if (response == null) {
        final digest = paidHash(
          paidCanonicalJson({
            'actor': scope.actor,
            'targetBinding': target,
            ...scope.toQuery(),
            'intent': intent,
          }),
        );
        final prior = closures[intent['request']];
        if (prior != null && prior != digest) {
          throw StateError('Foreign resolution');
        }
        closures[intent['request'] as String] = digest;
      }
      return {
        'schema': 1,
        'targetBinding': target,
        'request': intent['request'],
        'device': device,
        'intentDigest': paidHash(
          paidCanonicalJson({
            'actor': scope.actor,
            'targetBinding': target,
            ...scope.toQuery(),
            'intent': intent,
          }),
        ),
        'status': response == null ? 'closed_without_commit' : 'committed',
        'response': response,
        'closedAt': response == null ? 10000 : null,
      };
    }
    if (command['action'] == 'license.revoke') {
      if (reject || closures.containsKey(command['request'])) {
        throw StateError('Known uncommitted or terminal request');
      }
      final request = command['request'] as String;
      if (!receipts.containsKey(request) && !active) {
        throw StateError('Stale registration revision');
      }
      final response = receipts.putIfAbsent(request, () {
        revokes++;
        active = false;
        streamRevision++;
        return {
          'schema': 1,
          'targetBinding': target,
          'device': device,
          'deviceRevision': 2,
          'registration': 'revoked',
          'revision': streamRevision,
          'replayed': false,
        };
      });
      if (loseReply) {
        loseReply = false;
        throw StateError('lost committed response');
      }
      return response;
    }
    throw StateError('unexpected command');
  }
}

void main() {
  const product = 'restaurants';
  final target = CloudBackendTarget(
    project: 'fictional-cloud',
    database: '(default)',
    namespace: 'cloud_tenant_sets/management_fixture',
    publicOrigin: 'https://cloud.example.test',
    accountsOrigin: 'https://accounts.example.test',
    accountsAudience: 'https://receiver.example.test',
  );
  late Directory directory;
  late CloudWorkspaceAccess access;
  late CloudPaidManagement manager;
  late _Server server;
  late _NoCustody custody;
  late FileCloudPaidManagementJournal journal;
  late String state, role;
  late List<String> actions;
  var failPause = false;
  Object localKey = Object();
  StateSetter? updateHost;
  CloudCommercialScope scope({
    String actor = 'accounts:owner',
    String instance = 'existing',
  }) => CloudCommercialScope(
    actor: actor,
    role: role,
    organization: 'org',
    product: product,
    instance: instance,
    targetBinding: target.binding,
  );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'fictional-paid-management-',
    );
    role = 'owner';
    localKey = Object();
    updateHost = null;
    state = 'bound';
    actions = [];
    failPause = false;
    server = _Server(target.binding, product);
    custody = _NoCustody();
    journal = FileCloudPaidManagementJournal(
      File('${directory.path}/management.json'),
      targetBinding: target.binding,
      actor: 'accounts:owner',
      product: product,
    );
    access = CloudWorkspaceAccess(
      product: product,
      profile: CloudNativeProfile.qualifiedRelease(
        target: target,
        targetBinding: target.binding,
        qualificationSha256: 'b' * 64,
      ),
      broker: _Broker(target, product),
      prepareIntent:
          (organization) async => CloudInstallationIntent(
            binding: CloudProductBinding(
              subscription: 'retained_sub',
              organization: organization,
              product: product,
              instance: 'existing',
            ),
            key: 'original-retained-bind',
          ),
      pausePaidAuthority: () async {
        if (failPause) throw StateError('native pause unavailable');
      },
      commercialIntents:
          (_) async => FileCloudCommercialIntentStore(
            File('${directory.path}/original-commercial.json'),
            targetBinding: target.binding,
          ),
      httpClient: MockClient((request) async {
        final c = jsonDecode(request.body) as Map;
        actions.add(c['action'] as String);
        final body =
            c['action'] == 'workspace.organizations'
                ? {
                  'availability': 'indexed',
                  'coverage': 'known_memberships_only',
                  'organizations': [
                    {
                      'organization': 'org',
                      'name': 'Fictional organization',
                      'role': role,
                    },
                  ],
                  'revision': 1,
                  'next': null,
                }
                : {
                  'actor': 'accounts:owner',
                  'organization': 'org',
                  'product': product,
                  'instance': c['instance'],
                  'role': role,
                  'state':
                      c['instance'] == 'revoked_install' ? 'revoked' : state,
                  'revision': state == 'unbound' ? null : 1,
                };
        return http.Response(
          jsonEncode(body),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
            'x-cave-cloud-target': target.binding,
          },
        );
      }),
    );
    manager = CloudPaidManagement(
      targetBinding: target.binding,
      product: product,
      access: access,
      gateway: server,
      store: custody,
      journal: (_) async => journal,
    );
    expect(await access.connect(), isTrue);
    await access.discover();
  });
  tearDown(() async {
    access.dispose();
    await directory.delete(recursive: true);
  });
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

  Future<T> io<T>(WidgetTester tester, Future<T> Function() action) async {
    var completed = false;
    T? result;
    Object? failure;
    action().then(
      (value) {
        result = value;
        completed = true;
      },
      onError: (Object error) {
        failure = error;
        completed = true;
      },
    );
    await until(tester, () => completed);
    if (failure != null) throw failure!;
    return result as T;
  }

  Future<void> settle(WidgetTester tester) async {
    await until(
      tester,
      () =>
          !manager.busy &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
    await tester.pumpAndSettle();
  }

  Future<void> mount(WidgetTester tester, {String language = 'en'}) async {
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
          body: StatefulBuilder(
            builder: (context, update) {
              updateHost = update;
              return SingleChildScrollView(
                child: CloudPaidManagementCard(
                  manager: manager,
                  access: access,
                  organization: 'org',
                  organizationName: 'Fictional organization',
                  localContextCurrent: () => true,
                  localContextKey: localKey,
                  onScopeChanged: () => update(() {}),
                ),
              );
            },
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await tester.ensureVisible(finder);
    await tester.runAsync(() => tester.tap(finder));
    await tester.pump(const Duration(milliseconds: 20));
    await settle(tester);
  }

  Future<void> confirm(WidgetTester tester) async {
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('devices-confirm-submit')))
          .onPressed,
      isNull,
    );
    await tap(tester, 'devices-confirm-ack');
    await tap(tester, 'devices-confirm-submit');
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await io(tester, () => journal.read(scope()));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }

  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language existing-installation selection is explicit and preserves original bind intent without custody or data transfer',
      (tester) async {
        await mount(tester, language: language);
        expect(server.calls, isEmpty);
        expect(custody.calls, 0);
        expect(await tester.runAsync(journal.file.exists), isFalse);
        await tap(tester, 'devices-load-installations');
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const Key('devices-open-revoked_install')),
              )
              .onPressed,
          isNull,
        );
        await tap(tester, 'devices-open-existing');
        expect(access.commercial, isNull);
        await confirm(tester);
        expect(access.boundInstance, 'existing');
        expect(access.plans, isNull);
        expect(custody.calls, 0);
        expect(actions.where((a) => a == 'installation.bind'), isEmpty);
        final saved = await io(tester, () => journal.read(scope()));
        expect(saved.selection, {
          'organization': 'org',
          'instance': 'existing',
        });
        expect(saved.pending, isNull);
        expect(
          await io(tester, journal.file.readAsString),
          isNot(contains('"role"')),
        );
        await close(tester);
      },
    );
    testWidgets(
      '$language current device is protected and other-device revoke explains last-loaded expiry despite a concurrent refresh',
      (tester) async {
        final f = Fixture(
          scope: CloudPaidScope(
            targetBinding: target.binding,
            organization: 'org',
            product: product,
            instance: 'existing',
          ),
        );
        await tester.runAsync(f.init);
        custody.record = f.store.record;
        server.ownDevice = f.public.device;
        await tester.runAsync(
          () => manager.openExisting(
            'org',
            'existing',
            acknowledged: true,
            isCurrent: () => true,
          ),
        );
        await mount(tester, language: language);
        await tap(tester, 'devices-load');
        expect(
          find.text(language == 'en' ? 'This computer' : 'هذا الكمبيوتر'),
          findsOneWidget,
        );
        expect(
          find.byKey(Key('devices-revoke-${f.public.device}')),
          findsNothing,
        );
        final reads = custody.calls;
        await tap(tester, 'devices-revoke-${server.device}');
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining(
              language == 'en' ? 'Last loaded offline expiry' : 'حسب آخر تحميل',
            ),
          ),
          findsOneWidget,
        );
        server.offlineUntil = 50000;
        server.streamRevision = 2;
        expect(server.revokes, 0);
        await confirm(tester);
        expect(server.revokes, 1);
        expect(custody.calls, reads);
        expect(
          server.calls
              .where((c) => c['action'] == 'license.revoke')
              .single['expectedRevision'],
          1,
        );
        final message =
            tester
                .widget<Text>(find.byKey(const Key('devices-feedback')))
                .data!;
        expect(
          message,
          contains(language == 'en' ? 'own expiry' : 'مدته الخاصة'),
        );
        expect(
          message,
          contains(
            language == 'en' ? 'Existing active staff' : 'الموظفون النشطون',
          ),
        );
        expect(
          find.byKey(Key('devices-revoke-${server.device}')),
          findsNothing,
        );
        await close(tester);
      },
    );
  }
  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language accepted metadata beyond the display-date range stays readable and actionable',
      (tester) async {
        server.offlineUntil = 9007199254740991;
        await tester.runAsync(
          () => manager.openExisting(
            'org',
            'existing',
            acknowledged: true,
            isCurrent: () => true,
          ),
        );
        await mount(tester, language: language);
        await tap(tester, 'devices-load');
        expect(
          find.textContaining(
            language == 'en'
                ? 'Date cannot be displayed'
                : 'لا يمكن عرض التاريخ',
          ),
          findsOneWidget,
        );
        await tap(tester, 'devices-revoke-${server.device}');
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(server.revokes, 0);
        await tester.runAsync(
          () => tester.tap(find.text(language == 'en' ? 'Back' : 'رجوع')),
        );
        await settle(tester);
        await close(tester);
      },
    );
  }
  testWidgets(
    'unknown committed revoke survives widget/controller restart and resolves exact intent without a second revoke',
    (tester) async {
      await tester.runAsync(
        () => manager.openExisting(
          'org',
          'existing',
          acknowledged: true,
          isCurrent: () => true,
        ),
      );
      await mount(tester);
      await tap(tester, 'devices-load');
      server.loseReply = true;
      await tap(tester, 'devices-revoke-${server.device}');
      await confirm(tester);
      expect(server.revokes, 1);
      final original = (await io(tester, () => journal.read(scope()))).pending!;
      await close(tester);
      manager = CloudPaidManagement(
        targetBinding: target.binding,
        product: product,
        access: access,
        gateway: server,
        store: custody,
        journal:
            (_) async => FileCloudPaidManagementJournal(
              journal.file,
              targetBinding: target.binding,
              actor: 'accounts:owner',
              product: product,
            ),
      );
      await mount(tester);
      await until(
        tester,
        () => find.byKey(const Key('devices-resolve')).evaluate().isNotEmpty,
      );
      expect(server.revokes, 1);
      await tap(tester, 'devices-resolve');
      expect(
        find.textContaining((original['intent'] as Map)['request'] as String),
        findsOneWidget,
      );
      await confirm(tester);
      expect(
        find.text('The original device action was confirmed by the server.'),
        findsOneWidget,
      );
      expect(
        server.calls.where((c) => c['action'] == 'license.revoke'),
        hasLength(1),
      );
      expect(server.revokes, 1);
      expect((await io(tester, () => journal.read(scope()))).pending, isNull);
      await close(tester);
    },
  );
  testWidgets(
    'rejected device action requires durable terminal closure before a new explicit request with a different key',
    (tester) async {
      await tester.runAsync(
        () => manager.openExisting(
          'org',
          'existing',
          acknowledged: true,
          isCurrent: () => true,
        ),
      );
      await mount(tester);
      await tap(tester, 'devices-load');
      server.reject = true;
      await tap(tester, 'devices-revoke-${server.device}');
      await confirm(tester);
      final first = (await io(tester, () => journal.read(scope()))).pending!;
      expect(server.revokes, 0);
      await tap(tester, 'devices-resolve');
      await confirm(tester);
      expect(
        find.textContaining('closed without being applied'),
        findsOneWidget,
      );
      expect(server.revokes, 0);
      expect(find.byKey(Key('devices-revoke-${server.device}')), findsNothing);
      server.reject = false;
      await tap(tester, 'devices-load');
      await tap(tester, 'devices-revoke-${server.device}');
      await confirm(tester);
      final sends =
          server.calls.where((c) => c['action'] == 'license.revoke').toList();
      expect(sends, hasLength(2));
      expect(sends[1]['request'], isNot((first['intent'] as Map)['request']));
      expect(sends[1]['device'], server.device);
      expect(server.revokes, 1);
      await close(tester);
    },
  );
  testWidgets(
    'a saved foreign-instance target is shown honestly and reopened without retargeting its original intent',
    (tester) async {
      await tester.runAsync(
        () => manager.openExisting(
          'org',
          'existing',
          acknowledged: true,
          isCurrent: () => true,
        ),
      );
      final original = scope(instance: 'original');
      final intent = {
        'operation': 'license.revoke',
        'request': 'saved_original',
        'device': server.device,
        'expectedRevision': 1,
        'acknowledged': true,
      };
      await io(tester, () => journal.prepare(original, intent));
      await mount(tester);
      await until(
        tester,
        () =>
            find
                .byKey(const Key('devices-open-saved-target'))
                .evaluate()
                .isNotEmpty,
      );
      expect(find.textContaining('Installation: original'), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('devices-resolve')))
            .onPressed,
        isNull,
      );
      await tap(tester, 'devices-open-saved-target');
      await confirm(tester);
      expect(access.boundInstance, 'original');
      final retained =
          (await io(tester, () => journal.read(original))).pending!;
      expect(retained['intent'], intent);
      expect((retained['scope'] as Map)['instance'], 'original');
      expect(server.revokes, 0);
      await close(tester);
    },
  );
  testWidgets(
    'fresh same-binding viewer context invalidates an old revoke modal despite the cached owner hint',
    (tester) async {
      await tester.runAsync(
        () => manager.openExisting(
          'org',
          'existing',
          acknowledged: true,
          isCurrent: () => true,
        ),
      );
      await mount(tester);
      await tap(tester, 'devices-load');
      await tap(tester, 'devices-revoke-${server.device}');
      final before = await io(tester, journal.file.readAsString);
      role = 'viewer';
      expect(
        await tester.runAsync(() => access.bind('org', acknowledged: true)),
        isTrue,
      );
      expect(access.commercial!.scope.role, 'viewer');
      expect(access.organizations.single['role'], 'owner');
      updateHost!(() {});
      await tester.pump();
      await confirm(tester);
      expect(
        server.calls.where((c) => c['action'] == 'license.revoke'),
        isEmpty,
      );
      expect((await io(tester, () => journal.read(scope()))).pending, isNull);
      expect(await io(tester, journal.file.readAsString), before);
      await close(tester);
    },
  );
  testWidgets(
    'same-ID local owner replacement invalidates a confirmed device target before any journal or HTTP write',
    (tester) async {
      await tester.runAsync(
        () => manager.openExisting(
          'org',
          'existing',
          acknowledged: true,
          isCurrent: () => true,
        ),
      );
      await mount(tester);
      await tap(tester, 'devices-load');
      await tap(tester, 'devices-revoke-${server.device}');
      localKey = Object();
      updateHost!(() {});
      await tester.pump();
      await confirm(tester);
      expect(
        server.calls.where((c) => c['action'] == 'license.revoke'),
        isEmpty,
      );
      expect((await io(tester, () => journal.read(scope()))).pending, isNull);
      await close(tester);
    },
  );
  testWidgets(
    'unindexed known installation discovery is explicit and never enrolls a device or creates a purchase',
    (tester) async {
      server.notIndexed = true;
      await mount(tester);
      await tap(tester, 'devices-load-installations');
      expect(find.textContaining('list is unavailable'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('devices-known-reference')),
        'existing',
      );
      await tap(tester, 'devices-find-known');
      expect(
        server.calls.where(
          (c) => c['action'] == 'workspace.installations.reconcile',
        ),
        isEmpty,
      );
      await confirm(tester);
      expect(
        server.calls
            .where((c) => c['action'] == 'workspace.installations.reconcile')
            .single['instances'],
        ['existing'],
      );
      expect(custody.calls, 0);
      expect(access.commercial, isNull);
      expect(server.revokes, 0);
      await close(tester);
    },
  );
}
