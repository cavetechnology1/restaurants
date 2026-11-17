import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/secret_store.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_workspace_access.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_installation_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _RetiredClient extends CaveAccountsClient {
  _RetiredClient()
    : super(
        accountsOrigin: Uri.parse('https://accounts.example.test'),
        productExchange: Uri.parse(
          'https://shops.example.test/native-exchange',
        ),
        clientId: 'cave-restaurants-desktop',
        productProjectId: 'restaurants-unconfigured',
        firebaseApiKey: 'synthetic',
      );
  int connects = 0, leases = 0, restores = 0, discarded = 0, canceled = 0;
  String uid = 'original';
  bool denyLease = false;
  @override
  Future<CloudSession> signInDesktop({String language = 'en'}) async {
    connects++;
    return CloudSession(
      productUid: uid,
      projectId: 'restaurants-unconfigured',
      idToken: 'synthetic',
      refreshToken: 'synthetic-refresh',
      email: 'same@example.test',
      expiresAt: DateTime.utc(2030),
    );
  }

  @override
  Future<DateTime> admissionLease(CloudSession session) async {
    leases++;
    if (denyLease) throw const CaveAuthException('sign_in_required');
    return DateTime.utc(2030);
  }

  @override
  Future<CloudSession?> restore() async {
    restores++;
    return null;
  }

  @override
  Future<void> discardSession(CloudSession session) async {
    discarded++;
  }

  @override
  Future<void> cancelSignIn() async {
    canceled++;
  }
}

class _Broker implements CloudAccountsBroker {
  int connects = 0;
  final revoked = <CloudAccountsGrant>[];
  Completer<CloudAccountsGrant>? pending;
  Completer<void>? revokeGate;
  Completer<void>? revokeStarted;
  Completer<void>? started;
  CloudAccountsGrant value = grant('A');
  static CloudAccountsGrant grant(
    String token, {
    String clientId = 'cave-restaurants-native',
  }) => CloudAccountsGrant(
    token: token,
    issuer: 'https://accounts.cave.technology',
    audience: 'https://cloud.cave.technology',
    clientId: clientId,
    expiresAt: DateTime.utc(2030),
  );
  @override
  Future<CloudAccountsGrant> connect() {
    connects++;
    started?.complete();
    return pending?.future ?? Future.value(value);
  }

  @override
  Future<void> revoke(CloudAccountsGrant grant) async {
    revoked.add(grant);
    revokeStarted?.complete();
    await revokeGate?.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previousPaths;
  late PreferencesService prefs;
  late _RetiredClient retired;
  late CloudSyncService cloud;
  final wire =
      jsonDecode(
            File('tool/cloud_native_status_fixture.json').readAsStringSync(),
          )
          as Map;
  const vault = FlutterSecureStorage();
  Future<Map<String, Object?>> snapshot() async => {
    for (final name in [
      'users',
      'shop_profile',
      'app_settings',
      'orders',
      'order_items',
      'order_tenders',
      'products',
      'table_tabs',
    ])
      name: await AppDatabase.instance.db.rawQuery(
        'SELECT * FROM $name ORDER BY rowid',
      ),
    'vault': await vault.readAll(),
  };
  setUp(() async {
    root = await Directory.systemTemp.createTemp(
      'restaurants_accounts_continuity_',
    );
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    prefs = PreferencesService();
    await prefs.ensureTable();
    FlutterSecureStorage.setMockInitialValues({});
    retired = _RetiredClient();
    cloud = CloudSyncService(accountsClient: retired, centralAccounts: true);
  });
  tearDown(() async {
    retired.dispose();
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });
  Future<void> legacyProfile() async {
    await prefs.setString('cloud_sync_shop_id', 'legacy-shop');
    await prefs.setString('cloud_sync_id_token', 'legacy-id');
    await prefs.setString('cloud_sync_refresh_token', 'legacy-refresh');
    await prefs.setString('cloud_sync_email', 'old@example.test');
    await prefs.setString('local_sign_in_mode', 'staff');
    await prefs.setBool('cloud_sync_enabled', false);
    await prefs.setString('cloud_sync_last_order_sync', 'unchanged-cursor');
    await AppDatabase.instance.db.insert('orders', {
      'receipt_number': 'KEEP',
      'cloud_id': 'keep-cloud-id',
      'user_id': 1,
      'subtotal': 10,
      'total_amount': 10,
      'paid_amount': 0,
      'due_amount': 10,
      'status': 'due',
      'sync_status': 'pending',
    });
  }

  // These are retired Shops migration scenarios, not current Accounts leases.
  // Do not enable the product boundary to manufacture an in-flight migration.
  // Each scenario proves no issuance, proof HTTP, lease, or state change at all.
  for (final scenario in [
    'fresh local installation',
    'same owner with an old linked shop',
    'same email but different UID after signout',
    'same UID but foreign shop',
    'denied old product lease',
    'offline old identity proof',
    'interrupted old binding transaction',
    'cancel before legacy sign-in',
    'cancel after rejected legacy sign-in',
    'newer vault B supersedes retained plaintext A',
    'unavailable retired vault B with retained plaintext A',
  ]) {
    test(
      'retired migration cannot dispatch or change local state: $scenario',
      () async {
        if (scenario != 'fresh local installation') await legacyProfile();
        if (scenario.contains('different UID')) {
          await prefs.setString('cloud_central_product_uid', 'original');
          retired.uid = 'another';
        }
        if (scenario.contains('foreign shop')) {
          await prefs.setString('cloud_central_shop_id', 'foreign-shop');
        }
        if (scenario.contains('denied')) retired.denyLease = true;
        if (scenario.contains('transaction')) {
          await AppDatabase.instance.db.execute(
            "CREATE TRIGGER fail_binding BEFORE INSERT ON app_settings WHEN NEW.key='cloud_central_shop_id' BEGIN SELECT RAISE(ABORT, 'synthetic interruption'); END",
          );
        }
        if (scenario.contains('vault B')) {
          await SecretStore().storeSession(
            idToken: 'B',
            refreshToken: 'B-refresh',
            metadata: {'cloud_sync_email': 'B@example.test'},
          );
          if (scenario.startsWith('unavailable')) {
            FlutterSecureStorage.setMockInitialValues({});
          }
        }
        final before = await snapshot();
        var requests = 0;
        if (scenario.contains('cancel before')) {
          await cloud.cancelAccountsSignIn();
        }
        final result = await http.runWithClient(
          () => cloud
              .signInWithAccounts(language: 'ar')
              .timeout(const Duration(seconds: 2)),
          () => MockClient((_) async {
            requests++;
            throw http.ClientException('No legacy proof is authorized');
          }),
        );
        if (scenario.contains('cancel after')) {
          await cloud.cancelAccountsSignIn();
        }
        expect(result, (success: false, error: 'central_sign_in_unavailable'));
        expect(requests, 0);
        expect(
          [
            retired.connects,
            retired.leases,
            retired.restores,
            retired.discarded,
          ],
          [0, 0, 0, 0],
        );
        expect(retired.canceled, scenario.contains('cancel ') ? 1 : 0);
        expect(await snapshot(), before);
      },
    );
  }

  CloudWorkspaceAccess access(
    _Broker broker, {
    Future<http.Response> Function(http.Request)? reply,
  }) => CloudWorkspaceAccess(
    product: 'restaurants',
    broker: broker,
    now: () => DateTime.utc(2026),
    prepareIntent:
        (org) async => CloudInstallationIntent(
          binding: CloudProductBinding(
            organization: org,
            product: 'restaurants',
            instance: 'register',
            subscription: 'sub',
          ),
          key: 'bind-one',
        ),
    httpClient: MockClient(
      reply ?? (_) async => throw StateError('No workspace HTTP requested'),
    ),
  );
  Future<http.Response> response(
    String key, {
    Map<String, dynamic> changes = const {},
  }) async {
    final route = wire[key] as Map;
    return http.Response(
      jsonEncode({...Map<String, dynamic>.from(route['body']), ...changes}),
      route['status'] as int,
      headers: Map<String, String>.from(route['headers'] as Map),
    );
  }

  test(
    'optional native account connection and replacement never adopt local staff or queue ownership',
    () async {
      await legacyProfile();
      final before = await snapshot();
      final broker = _Broker();
      final current = access(broker);
      addTearDown(current.dispose);
      expect(current.offlineAvailable, true);
      expect(await current.connect(), true);
      final first = await current.sessions.lease();
      expect(first.token, 'A');
      expect(first.clientId, 'cave-restaurants-native');
      broker.value = _Broker.grant('B');
      expect(await current.connect(), true);
      final second = await current.sessions.lease();
      expect(second.token, 'B');
      expect(second.sessionKey, isNot(first.sessionKey));
      expect(broker.revoked.single.token, 'A');
      expect(current.boundOrganization, isNull);
      expect(current.plans, isNull);
      expect(await current.disconnect(), true);
      expect(current.connected, false);
      expect(current.offlineAvailable, true);
      expect(await snapshot(), before);
    },
  );
  test(
    'canceling actual native issuance revokes late grant without local takeover',
    () async {
      await legacyProfile();
      final before = await snapshot();
      final broker =
          _Broker()
            ..pending = Completer()
            ..started = Completer();
      final current = access(broker);
      addTearDown(current.dispose);
      final connecting = current.connect();
      await broker.started!.future.timeout(const Duration(seconds: 2));
      current.cancelConnect();
      broker.pending!.complete(_Broker.grant('late-A'));
      expect(await connecting, false);
      expect(broker.revoked.single.token, 'late-A');
      expect(current.connected, false);
      expect(current.plans, isNull);
      expect(current.offlineAvailable, true);
      expect(await snapshot(), before);
    },
  );
  test(
    'retiring a native session cannot reinstall its authority while revocation is pending',
    () async {
      await legacyProfile();
      final before = await snapshot();
      final broker = _Broker();
      final current = access(broker);
      addTearDown(current.dispose);
      expect(await current.connect(), true);
      broker.revokeGate = Completer();
      broker.revokeStarted = Completer();
      final replacing = current.connect();
      // Revoke is genuinely invoked before cancellation, not bypassed by a guard.
      await broker.revokeStarted!.future.timeout(const Duration(seconds: 2));
      expect(broker.revoked.single.token, 'A');
      current.cancelConnect();
      broker.revokeGate!.complete();
      expect(await replacing, false);
      expect(broker.connects, 1);
      expect(current.connected, false);
      expect(await snapshot(), before);
    },
  );
  test(
    'late native grant cannot overwrite a newer vault B or rebind its local owner',
    () async {
      await legacyProfile();
      final broker =
          _Broker()
            ..pending = Completer()
            ..started = Completer();
      final current = access(broker);
      addTearDown(current.dispose);
      final connecting = current.connect();
      await broker.started!.future.timeout(const Duration(seconds: 2));
      current.cancelConnect();
      final store = SecretStore();
      await store.storeSession(
        idToken: 'B',
        refreshToken: 'B-refresh',
        metadata: {'cloud_sync_email': 'B@example.test'},
      );
      final before = await snapshot();
      broker.pending!.complete(_Broker.grant('late-A'));
      expect(await connecting, false);
      expect(broker.revoked.single.token, 'late-A');
      expect(current.connected, false);
      expect(current.boundOrganization, isNull);
      expect(await store.get('cloud_sync_id_token'), 'B');
      expect(await prefs.getString('cloud_central_product_uid'), isNull);
      expect(await snapshot(), before);
    },
  );
  test(
    'foreign product grant fails before workspace HTTP and never rewrites local identity',
    () async {
      await legacyProfile();
      final before = await snapshot();
      var calls = 0;
      final broker =
          _Broker()
            ..value = _Broker.grant('foreign', clientId: 'cave-pos-native');
      final current = access(
        broker,
        reply: (_) async {
          calls++;
          return response('organizations');
        },
      );
      addTearDown(current.dispose);
      expect(await current.connect(), false);
      await expectLater(
        current.discover(),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(calls, 0);
      expect(broker.revoked.single.token, 'foreign');
      expect(current.offlineAvailable, true);
      expect(await snapshot(), before);
    },
  );
  for (final mode in [
    'valid',
    'foreign organization',
    'foreign product',
    'foreign instance',
    'signout while pending',
    'offline',
  ]) {
    test(
      'native workspace binding $mode preserves the existing local owner and pending records',
      () async {
        await legacyProfile();
        final before = await snapshot();
        final started = Completer<void>(), release = Completer<void>();
        final actions = <String>[];
        final current = access(
          _Broker(),
          reply: (request) async {
            expect(request.url.host, 'cloud.cave.technology');
            expect(request.headers['authorization'], 'Bearer A');
            final body = jsonDecode(request.body) as Map;
            actions.add(body['action'] as String);
            if (body['action'] == 'workspace.organizations') {
              return response('organizations');
            }
            expect(body['action'], 'installation.bind');
            started.complete();
            if (mode == 'signout while pending') await release.future;
            if (mode == 'offline') {
              throw http.ClientException('synthetic offline');
            }
            return response(
              'bound',
              changes: {
                if (mode == 'foreign organization') 'organization': 'another',
                if (mode == 'foreign product') 'product': 'pos',
                if (mode == 'foreign instance') 'instance': 'another',
              },
            );
          },
        );
        addTearDown(current.dispose);
        expect(await current.connect(), true);
        await current.discover();
        expect(current.organizations.single['organization'], 'org');
        final binding = current.bind('org', acknowledged: true);
        if (mode == 'valid') {
          expect(await binding, true);
          expect(current.boundOrganization, 'org');
          expect(current.plans, isNotNull);
        } else {
          final rejected = expectLater(
            binding,
            throwsA(isA<CloudStatusUnavailable>()),
          );
          if (mode == 'signout while pending') {
            await started.future.timeout(const Duration(seconds: 2));
            expect(await current.disconnect(), true);
            release.complete();
          }
          await rejected;
          expect(current.boundOrganization, isNull);
          expect(current.plans, isNull);
        }
        expect(actions, ['workspace.organizations', 'installation.bind']);
        expect(current.offlineAvailable, true);
        expect(await snapshot(), before);
      },
    );
  }
}
