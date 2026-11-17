import 'dart:async';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Broker implements CloudAccountsBroker {
  final started = Completer<void>();
  Completer<CloudAccountsGrant>? pending = Completer<CloudAccountsGrant>();
  final revoked = <CloudAccountsGrant>[];
  int calls = 0;
  @override
  Future<CloudAccountsGrant> connect() {
    calls++;
    if (!started.isCompleted) started.complete();
    return pending?.future ?? Future.value(_grant('retry'));
  }

  @override
  Future<void> revoke(CloudAccountsGrant grant) async => revoked.add(grant);
}

CloudAccountsGrant _grant(String token) => CloudAccountsGrant(
  token: token,
  issuer: HttpCloudStatusTransport.accountsIssuer,
  audience: 'https://cloud.cave.technology',
  clientId: 'cave-restaurants-native',
  expiresAt: DateTime.utc(2030),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previousPaths;
  late PreferencesService prefs;
  const vault = FlutterSecureStorage();
  Future<Object> snapshot() async => [
    await AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
    await AppDatabase.instance.db.query('users', orderBy: 'id'),
    await AppDatabase.instance.db.query('orders', orderBy: 'id'),
    await vault.readAll(),
  ];
  setUp(() async {
    root = await Directory.systemTemp.createTemp('cave_pairing_cancel_');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    FlutterSecureStorage.setMockInitialValues({'retained': 'synthetic-B'});
    await AppDatabase.instance.init();
    prefs = PreferencesService();
    await prefs.ensureTable();
    await prefs.setString('cloud_sync_email', 'retained@example.test');
    await prefs.setString('cloud_sync_refresh_token', 'retained-legacy');
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  // The retired custom-token exchange never starts. Do not call this a
  // redemption race: actual in-flight cancellation is covered below.
  for (final central in [false, true]) {
    for (final accept in [false, true]) {
      test(
        'retired pairing central=$central accept=$accept never dispatches or mutates',
        () async {
          final before = await snapshot();
          var requests = 0, acceptanceChecks = 0;
          final client = MockClient((_) async {
            requests++;
            throw StateError('Retired transport must not dispatch');
          });
          addTearDown(client.close);
          final cloud = CloudSyncService(centralAccounts: central);
          await http.runWithClient(() async {
            final start = await cloud.startDevicePairing();
            expect(start.success, isFalse);
            expect(start.code, isNull);
            final result = await cloud.pollDevicePairing(
              'ABCDEFGH',
              shouldAccept: () {
                acceptanceChecks++;
                return accept;
              },
            );
            expect(result.status, 'error');
            expect(
              result.error,
              central
                  ? 'central_sign_in_required'
                  : contains('LEGACY_SHOPS_INTEGRATION_DISABLED'),
            );
          }, () => client);
          expect(requests, 0);
          expect(acceptanceChecks, 0);
          expect(await snapshot(), before);
        },
      );
    }
  }

  test(
    'cancel actual native issuance rejects late grant; explicit retry succeeds without local ownership changes',
    () async {
      final before = await snapshot();
      final broker = _Broker();
      final provider = AccountsCloudSessionProvider(
        broker: broker,
        audience: 'https://cloud.cave.technology',
        clientId: 'cave-restaurants-native',
        now: () => DateTime.utc(2026),
      );
      addTearDown(provider.dispose);
      final pending = provider.connect();
      await broker.started.future;
      provider.invalidate();
      expect(provider.currentSessionKey, isNull);
      expect(await provider.connect(), isFalse);
      expect(broker.calls, 1);
      final late = _grant('late');
      broker.pending!.complete(late);
      expect(await pending, isFalse);
      expect(broker.revoked, [late]);
      expect(provider.currentSessionKey, isNull);
      await expectLater(
        provider.lease(),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect(await snapshot(), before);
      broker.pending = null;
      expect(await provider.connect(), isTrue);
      expect((await provider.lease()).token, 'retry');
      expect(broker.calls, 2);
      expect(await snapshot(), before);
      expect(await provider.signOut(), isTrue);
      expect(provider.currentSessionKey, isNull);
      expect(broker.revoked.map((g) => g.token), ['late', 'retry']);
      expect(await snapshot(), before);
    },
  );
}
