import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/accounts/canonical_account_profile.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'support/canonical_profile_fixture.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Client extends CaveAccountsClient {
  _Client()
    : super(
        accountsOrigin: Uri.https('accounts.example.test'),
        productExchange: Uri.https('shops.example.test', '/native-exchange'),
        clientId: 'cave-restaurants-desktop',
        productProjectId: 'restaurants-unconfigured',
        firebaseApiKey: 'synthetic',
      );
  CloudSession? current;
  int restores = 0, renewals = 0, admissions = 0;
  @override
  Future<CloudSession> renew() async {
    renewals++;
    throw StateError('Profile reads must not renew credentials');
  }

  Future<void> Function()? duringRestore;
  @override
  Future<CloudSession?> restore() async {
    restores++;
    final result = current;
    await duringRestore?.call();
    return result;
  }

  @override
  Future<DateTime> admissionLease(CloudSession session) async {
    admissions++;
    return DateTime.now().add(const Duration(minutes: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PreferencesService prefs;
  late _Client client;
  late CloudSyncService cloud;
  late List<http.Request> calls;
  late Future<void> Function(http.Request)? duringRequest;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('cave_profile_binding_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    FlutterSecureStorage.setMockInitialValues({});
    prefs = PreferencesService();
    await prefs.ensureTable();
    client = _Client()..current = profileSession(DateTime.now());
    await prefs.setString('cloud_central_product_uid', 'synthetic-owner');
    calls = [];
    duringRequest = null;
    cloud = CloudSyncService(
      accountsClient: client,
      centralAccounts: true,
      canonicalProfiles: true,
      canonicalProfileClient: CanonicalAccountProfileClient(
        clientFactory:
            () => MockClient((request) async {
              calls.add(request);
              await duringRequest?.call(request);
              return profileJson(
                request.url.path.endsWith('/session-status')
                    ? profileReceipt(DateTime.now())
                    : profileProjection(),
              );
            }),
      ),
    );
  });
  tearDown(() async {
    client.dispose();
    await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });
  test(
    'exact locally bound product session can read without changing staff or data',
    () async {
      final staff = await AppDatabase.instance.db.query('users');
      final settings = await AppDatabase.instance.db.query('app_settings');
      final profile = await cloud.fetchCanonicalAccountProfile();
      expect(profile?.displayName, 'Canonical Owner');
      expect(calls.length, 2);
      expect(await AppDatabase.instance.db.query('users'), staff);
      expect(await AppDatabase.instance.db.query('app_settings'), settings);
    },
  );
  test(
    'foreign local account binding never starts a profile request',
    () async {
      await prefs.setString('cloud_central_product_uid', 'other');
      expect(await cloud.fetchCanonicalAccountProfile(), isNull);
      expect(calls, isEmpty);
    },
  );
  test(
    'near-expiry read neither renews credentials nor extends admission',
    () async {
      client.current = profileSession(
        DateTime.now(),
        claims: {
          'exp':
              DateTime.now()
                  .add(const Duration(seconds: 30))
                  .millisecondsSinceEpoch ~/
              1000,
        },
      );
      final value = await cloud.fetchCanonicalAccountProfile();
      expect(value?.displayName, 'Canonical Owner');
      expect(value!.remainingLifetime.inSeconds, lessThanOrEqualTo(30));
      expect(client.renewals, 0);
      expect(client.admissions, 0);
    },
  );
  test('foreign local shop binding never starts a profile request', () async {
    await prefs.setString('cloud_sync_shop_id', 'shop-A');
    await prefs.setString('cloud_central_shop_id', 'shop-B');
    expect(await cloud.fetchCanonicalAccountProfile(), isNull);
    expect(calls, isEmpty);
  });
  test(
    'local account binding changed during response suppresses profile and next request',
    () async {
      duringRequest =
          (_) async => prefs.setString('cloud_central_product_uid', 'other');
      expect(await cloud.fetchCanonicalAccountProfile(), isNull);
      expect(calls.length, 1);
    },
  );
  test(
    'local shop binding changed during response suppresses profile',
    () async {
      duringRequest = (_) async {
        await prefs.setString('cloud_sync_shop_id', 'shop-A');
        await prefs.setString('cloud_central_shop_id', 'shop-B');
      };
      expect(await cloud.fetchCanonicalAccountProfile(), isNull);
      expect(calls.length, 1);
    },
  );
  test(
    'cancelling authentication during response rejects the late projection',
    () async {
      duringRequest = (_) async => cloud.cancelAccountsSignIn();
      expect(await cloud.fetchCanonicalAccountProfile(), isNull);
      expect(calls.length, 1);
    },
  );
  test(
    'client invalidation during asynchronous local binding read rejects result',
    () async {
      client.duringRestore = () async {
        if (client.restores == 3) await client.cancelSignIn();
      };
      expect(await cloud.fetchCanonicalAccountProfile(), isNull);
    },
  );
  test(
    'notification-only cancellation invalidates display without deleting credentials',
    () async {
      final before = client.current;
      final revision = CaveAccountsClient.sessionRevisionFor('restaurants-unconfigured');
      final events = <String>[];
      final subscription = cloud.accountProfileInvalidations.listen(events.add);
      await client.cancelSignIn();
      expect(events, ['restaurants-unconfigured']);
      expect(
        CaveAccountsClient.sessionRevisionFor('restaurants-unconfigured'),
        greaterThan(revision),
      );
      expect(client.current, same(before));
      await subscription.cancel();
    },
  );
}
