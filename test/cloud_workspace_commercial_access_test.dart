import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_installation_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_workspace_access.dart';

class _Broker implements CloudAccountsBroker {
  _Broker(this.product, this.now);
  final String product;
  final DateTime now;
  @override
  Future<CloudAccountsGrant> connect() async => CloudAccountsGrant(
    token: 'fictional_grant_never_persist',
    issuer: 'https://accounts.cave.technology',
    audience: 'https://cloud.cave.technology',
    clientId: 'cave-$product-native',
    expiresAt: now.add(const Duration(hours: 1)),
  );
  @override
  Future<void> revoke(CloudAccountsGrant grant) async {}
}

void main() {
  final now = DateTime.utc(2026, 11, 18, 12);
  late Directory directory;
  late CloudWorkspaceAccess access;
  late List<String> actions;
  late String role, hintRole, state, actor;
  late int stores;
  Completer<http.Response>? contextDelay;
  Completer<CloudCommercialIntentStore>? storeDelay;
  late String product;
  Future<void> setup({String selectedProduct = 'pos'}) async {
    product = selectedProduct;
    directory = await Directory.systemTemp.createTemp(
      'fictional-cloud-access-',
    );
    actions = [];
    role = 'viewer';
    hintRole = 'owner';
    state = 'bound';
    actor = 'current_member';
    stores = 0;
    contextDelay = null;
    storeDelay = null;
    access = CloudWorkspaceAccess(
      product: product,
      broker: _Broker(product, now),
      now: () => now,
      prepareIntent:
          (organization) async => CloudInstallationIntent(
            binding: CloudProductBinding(
              organization: organization,
              product: product,
              instance: 'existing_installation',
              subscription: 'existing_subscription',
            ),
            key: 'original_binding_key',
          ),
      commercialIntents: (scope) async {
        stores++;
        return storeDelay?.future ??
            FileCloudCommercialIntentStore(
              File('${directory.path}/private-recovery.json'),
              now: () => now,
            );
      },
      httpClient: MockClient((request) async {
        expect(request.url.path, '/native/$product/v1/commands');
        expect(
          request.headers['authorization'],
          'Bearer fictional_grant_never_persist',
        );
        final command = jsonDecode(request.body) as Map;
        final action = command['action'] as String;
        actions.add(action);
        Object body;
        if (action == 'workspace.organizations') {
          body = {
            'availability': 'indexed',
            'coverage': 'known_memberships_only',
            'organizations': [
              {
                'organization': 'org',
                'name': 'Fictional organization',
                'role': hintRole,
              },
            ],
            'revision': 1,
            'next': null,
          };
        } else if (action == 'installation.context') {
          if (contextDelay != null) return contextDelay!.future;
          body = {
            'actor': actor,
            'role': role,
            'organization': 'org',
            'product': product,
            'instance': 'existing_installation',
            'state': state,
            'revision': state == 'unbound' ? null : 1,
          };
        } else if (action == 'installation.bind') {
          expect(role, isNot('viewer'));
          state = 'bound';
          body = {
            'actor': actor,
            'organization': 'org',
            'product': product,
            'instance': 'existing_installation',
            'state': 'bound',
            'replayed': false,
          };
        } else {
          throw StateError('Unexpected automatic request: $action');
        }
        return http.Response(
          jsonEncode(body),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        );
      }),
    );
  }

  Future<void> connect() async {
    expect(await access.connect(), true);
    await access.discover();
  }

  Future<void> cleanup() async {
    access.dispose();
    await directory.delete(recursive: true);
  }

  for (final selectedProduct in ['pos', 'restaurants']) {
    test(
      '$selectedProduct current viewer opens existing installation without bind or automatic billing and actor comes from context',
      () async {
        await setup(selectedProduct: selectedProduct);
        try {
          expect(actions, isEmpty);
          expect(stores, 0);
          await connect();
          expect(await access.bind('org', acknowledged: false), false);
          expect(actions, ['workspace.organizations']);
          expect(await access.bind('org', acknowledged: true), true);
          expect(actions, ['workspace.organizations', 'installation.context']);
          expect(access.boundActor, 'current_member');
          expect(access.boundRole, 'viewer');
          expect(access.commercial!.scope.actor, 'current_member');
          expect(access.commercial!.canManage, false);
          expect(access.commercial!.offlineAvailable, true);
          expect(access.commercial!.subscriptions, isEmpty);
          expect(stores, 1);
          expect(
            await File('${directory.path}/private-recovery.json').exists(),
            false,
          );
          final old = access.commercial!;
          await access.disconnect();
          expect(old.connected, false);
          expect(old.subscriptions, isEmpty);
          expect(access.commercial, null);
          expect(access.boundActor, null);
        } finally {
          await cleanup();
        }
      },
    );
  }
  test(
    'viewer never binds an unbound registry and revoked context never opens commercial data',
    () async {
      await setup();
      try {
        await connect();
        for (final value in ['unbound', 'revoked']) {
          state = value;
          expect(await access.bind('org', acknowledged: true), false);
          expect(access.commercial, null);
          expect(access.plans, null);
        }
        expect(actions.where((a) => a == 'installation.bind'), isEmpty);
        expect(stores, 0);
      } finally {
        await cleanup();
      }
    },
  );
  test(
    'owner explicitly binds once then reads the current authenticated context before opening',
    () async {
      await setup();
      try {
        role = 'owner';
        state = 'unbound';
        await connect();
        expect(await access.bind('org', acknowledged: true), true);
        expect(actions, [
          'workspace.organizations',
          'installation.context',
          'installation.bind',
          'installation.context',
        ]);
        expect(access.commercial!.canManage, true);
        expect(access.boundActor, actor);
        expect(await access.bind('org', acknowledged: true), true);
        expect(actions.where((a) => a == 'installation.bind').length, 1);
      } finally {
        await cleanup();
      }
    },
  );
  test(
    'logout during context read prevents factory and cannot restore an old actor workspace',
    () async {
      await setup();
      try {
        await connect();
        contextDelay = Completer<http.Response>();
        final opening = access.bind('org', acknowledged: true);
        while (!actions.contains('installation.context')) {
          await Future<void>.delayed(Duration.zero);
        }
        await access.disconnect();
        contextDelay!.complete(
          http.Response(
            jsonEncode({
              'actor': actor,
              'role': role,
              'organization': 'org',
              'product': product,
              'instance': 'existing_installation',
              'state': 'bound',
              'revision': 1,
            }),
            200,
            headers: {
              'content-type': 'application/json',
              'cache-control': 'no-store',
            },
          ),
        );
        await expectLater(opening, throwsA(anything));
        expect(stores, 0);
        expect(access.commercial, null);
        expect(access.plans, null);
      } finally {
        await cleanup();
      }
    },
  );
  test(
    'logout during private factory wait prevents a late journey from adopting a new session',
    () async {
      await setup();
      try {
        await connect();
        storeDelay = Completer<CloudCommercialIntentStore>();
        final opening = access.bind('org', acknowledged: true);
        while (stores == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        await access.disconnect();
        storeDelay!.complete(
          FileCloudCommercialIntentStore(File('${directory.path}/late.json')),
        );
        expect(await opening, false);
        expect(access.commercial, null);
        expect(access.boundActor, null);
        expect(actions.where((a) => a == 'installation.bind'), isEmpty);
      } finally {
        await cleanup();
      }
    },
  );
}
