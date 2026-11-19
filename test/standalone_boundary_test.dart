import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/accounts/canonical_account_profile.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/sync_scheduler.dart';
import 'package:cave_restaurants/core/services/help_service.dart';
import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/features/settings/settings_screen.dart';
import 'support/canonical_profile_fixture.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

// These counters observe only calls into the injected Accounts seam. They do
// not qualify real browser sign-in, admission HTTP, or native Cloud behavior.
class _ObservedAccounts extends CaveAccountsClient {
  _ObservedAccounts(this.session)
    : super(
        accountsOrigin: Uri.https('accounts.example.test'),
        productExchange: Uri.https('product.example.test', '/native-exchange'),
        clientId: 'cave-restaurants-desktop',
        productProjectId: 'restaurants-unconfigured',
        firebaseApiKey: 'synthetic',
      );

  final CloudSession session;
  final calls = <String>[];

  @override
  Future<CloudSession?> restore() async {
    calls.add('restore');
    return session;
  }

  @override
  Future<CloudSession> renew() async {
    calls.add('renew');
    return session;
  }

  @override
  Future<DateTime> admissionLease(CloudSession session) async {
    calls.add('admission');
    return session.expiresAt;
  }

  @override
  Future<CloudSession> signInDesktop({String language = 'en'}) async {
    calls.add('signInDesktop');
    return session;
  }
}

// Public online hints are deliberately overridable for existing local/UI fakes.
// The actual private authority/transport of the normal facade stay closed.
class _PretendOnline extends CloudSyncService {
  _PretendOnline({super.accountsClient, super.canonicalProfileClient})
    : super(centralAccounts: true, canonicalProfiles: true);
  @override
  Future<bool> isSyncEnabled() async => true;
  @override
  Future<bool> isPosSyncEnabled() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pos_standalone_test_');
    PathProviderPlatform.instance = _Paths(dir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  });
  tearDown(() async {
    FlutterSecureStorage.setMockInitialValues({});
    await AppDatabase.instance.close();
    await dir.delete(recursive: true);
  });
  test('retail release has no legacy cloud capability', () {
    expect(PosProductBoundary.legacyShopsEnabled, isFalse);
    expect(PosProductBoundary.backendProjectId, 'cave-restaurants');
    expect(PosProductBoundary.independentBackendReady, isFalse);
    for (final page in [
      SettingsPages.account,
      SettingsPages.cloudSync,
      SettingsPages.subscription,
      SettingsPages.legacyAccountCloud,
    ]) {
      expect(resolveSettingsPage(page).page, SettingsPages.localOwner);
    }
  });
  test('stored old links cannot enable sync and are not deleted', () async {
    final prefs = PreferencesService();
    await prefs.setBool('cloud_sync_enabled', true);
    await prefs.setString('cloud_sync_shop_id', 'preserved-test-shop');
    final cloud = CloudSyncService(
      centralAccounts: true,
      canonicalProfiles: true,
    );
    expect(await cloud.fetchCanonicalAccountProfile(), isNull);
    expect(await cloud.isSyncEnabled(), isFalse);
    expect(await cloud.isPosSyncEnabled(), isFalse);
    expect(await cloud.getLinkedShopId(), 'preserved-test-shop');
    expect((await cloud.signInWithAccounts()).success, isFalse);
    await SyncScheduler(cloud).runPushSweep();
    await SyncScheduler(cloud).runPullSweep();
    expect(await prefs.getString('cloud_sync_shop_id'), 'preserved-test-shop');
  });
  test(
    'stale linked records cannot dispatch or mutate through real legacy entry points',
    () async {
      final db = AppDatabase.instance.db;
      final prefs = PreferencesService();
      final session = profileSession(DateTime.now());
      FlutterSecureStorage.setMockInitialValues({
        // The production secret namespace must be populated. An unnamespaced
        // token would make this a weaker signed-out fixture instead.
        'restaurants_cloud_sync_id_token': session.idToken,
      });
      for (final entry
          in {
            'cloud_sync_shop_id': 'synthetic-shop',
            'cloud_central_shop_id': 'synthetic-shop',
            'cloud_central_product_uid': session.productUid,
            'cloud_sync_email': 'synthetic-owner@example.test',
            'cloud_sync_enabled': 'true',
            'cloud_sync_token_expiry': session.expiresAt.toIso8601String(),
            'till_id': 'synthetic-till',
          }.entries) {
        await prefs.setString(entry.key, entry.value);
      }
      final customerId = await db.insert('customers', {
        'name': 'Retained synthetic customer',
        'cloud_id': 'synthetic-customer',
        'credit_limit': 3.0,
        'sync_status': 'pending',
      });
      final productId = await db.insert('products', {
        'name': 'Retained synthetic product',
        'sku': 'BOUNDARY-LOCAL',
        'barcode': 'synthetic-barcode',
        'sell_price': 10.0,
        'cost_price': 3.0,
        'stock_qty': 7.0,
        'cloud_id': 'synthetic-product',
        'sync_status': 'pending',
      });
      final orderId = await db.insert('orders', {
        'receipt_number': 'BOUNDARY-LOCAL-KEEP',
        'customer_id': customerId,
        'user_id': 1,
        'subtotal': 10.0,
        'total_amount': 10.0,
        'paid_amount': 2.0,
        'due_amount': 8.0,
        'currency_decimal_places': 2,
        'status': 'due',
        'source': 'pos',
        'cloud_id': 'synthetic-order',
        'cloud_actor_uid': session.productUid,
        'cloud_shop_id': 'synthetic-shop',
        'sync_status': 'pending',
      });
      final paymentId = await db.insert('due_payments', {
        'order_id': orderId,
        'operation_id': 'synthetic-operation',
        'cloud_payment_id': 'synthetic-payment',
        'cloud_actor_uid': session.productUid,
        'cloud_shop_id': 'synthetic-shop',
        'amount': 2.0,
        'method': 'cash',
        'user_id': 1,
        'sync_status': 'pending',
      });
      final purchaseId = await db.insert('purchases', {
        'cloud_id': 'synthetic-purchase',
        'status': 'received',
        'shop_id': 'synthetic-shop',
        'actor_uid': session.productUid,
        'inventory_mode': 'global',
        'currency_code': 'USD',
        'currency_decimal_places': 2,
        'items': '[]',
        'total': 4.0,
        'created_at': DateTime.utc(2026, 1, 1).toIso8601String(),
        'sync_status': 'pending',
      });
      final order = OrderEntity.fromMap(
        (await db.query('orders', where: 'id=?', whereArgs: [orderId])).single,
      );
      final accounts = _ObservedAccounts(session);
      addTearDown(accounts.dispose);
      final requests = <http.BaseRequest>[];
      final transport = MockClient((request) async {
        requests.add(request);
        return http.Response('{}', 503);
      });
      addTearDown(transport.close);
      var profileClientOpens = 0;
      final reader = CanonicalAccountProfileClient(
        clientFactory: () {
          profileClientOpens++;
          return transport;
        },
      );

      // Positive canaries prove package:http's actual zone interception, the
      // profile reader's actual client seam, and each injected Accounts counter
      // are effective before any zero-call assertion is accepted.
      await http.runWithClient(() async {
        await http.get(Uri.https('transport.example.test', '/positive-canary'));
      }, () => transport);
      expect(requests.map((request) => request.url.path), ['/positive-canary']);
      expect(await reader.read(currentSession: () async => session), isNull);
      expect(profileClientOpens, 1);
      expect(requests, hasLength(2));
      expect(requests.last.url.path, '/api/auth/cave/profile-self-native-v1');
      expect(await accounts.restore(), same(session));
      expect(await accounts.renew(), same(session));
      expect(await accounts.admissionLease(session), session.expiresAt);
      expect(await accounts.signInDesktop(), same(session));
      expect(accounts.calls, [
        'restore',
        'renew',
        'admission',
        'signInDesktop',
      ]);
      requests.clear();
      accounts.calls.clear();
      profileClientOpens = 0;

      Future<Map<String, List<Map<String, Object?>>>> snapshot() async {
        final tables = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' "
          "AND name NOT LIKE 'sqlite_%' ORDER BY name",
        );
        return {
          for (final table in tables)
            table['name']! as String: await db.query(table['name']! as String),
        };
      }

      // Prove the namespaced vault token itself is readable, rather than
      // accidentally relying only on the captured central UID preference.
      await prefs.setString('cloud_central_product_uid', '');
      expect(
        await CloudSyncService().cachedCloudActorForIntent(),
        session.productUid,
      );
      await prefs.setString('cloud_central_product_uid', session.productUid);

      for (final centralAccounts in [false, true]) {
        final cloud = CloudSyncService(
          accountsClient: accounts,
          centralAccounts: centralAccounts,
          canonicalProfiles: true,
          canonicalProfileClient: reader,
        );
        expect(await cloud.getLinkedShopId(), 'synthetic-shop');
        expect(await cloud.cachedCloudActorForIntent(), session.productUid);
        final before = await snapshot();
        await http.runWithClient(() async {
          expect(await cloud.pushPurchaseToCloud(purchaseId), isFalse);
          expect((await cloud.pushProductToCloud(productId)).success, isFalse);
          expect((await cloud.pushOrderToCloud(order, [])).success, isFalse);
          expect(
            await cloud.pushDuePaymentToCloud(
              orderId: orderId,
              localPaymentId: paymentId,
              amount: 999,
              method: 'ignored-caller-value',
              userId: 99,
            ),
            isFalse,
          );
          expect(
            (await cloud.discoverShopsForSignedInAccount()).success,
            isFalse,
          );
          await cloud.reportTillSync(
            tillId: 'synthetic-till',
            name: 'Synthetic counter',
            pendingCount: 3,
            appVersion: 'synthetic',
          );
          expect(await cloud.fetchCanonicalAccountProfile(), isNull);
          expect((await cloud.signInWithAccounts()).success, isFalse);
          expect(await ApiRoute.check(client: transport), isNull);
          await SyncScheduler(cloud).runPushSweep();
          await SyncScheduler(cloud).runPullSweep();
        }, () => transport);
        expect(
          requests,
          isEmpty,
          reason: 'No legacy HTTP dispatch is permitted',
        );
        expect(accounts.calls, isEmpty);
        expect(profileClientOpens, 0);
        expect(
          await snapshot(),
          before,
          reason: 'Every local table is retained',
        );
      }
    },
  );
  test('legacy public fetch and proxy probes cannot dispatch', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('{}', 200);
    });
    await http.runWithClient(() async {
      await CloudSyncService().fetchPlatformDefaultDarkTheme();
      await CloudSyncService().fetchSupportContact();
      expect(await HelpService(client: client).refresh(), isNull);
      expect(await ApiRoute.check(client: client), isNull);
    }, () => client);
    expect(requests, 0);
    ApiRoute.viaProxyForTest = true;
    final uri = Uri.parse('https://disabled.invalid');
    expect(ApiRoute.route(uri), uri);
    ApiRoute.viaProxyForTest = false;
  });
  test(
    'public online hints cannot replace the normal private denial ports or clock transport',
    () async {
      final accounts = _ObservedAccounts(profileSession(DateTime.now()));
      addTearDown(accounts.dispose);
      var requests = 0, profileRequests = 0;
      final cloud = _PretendOnline(
        accountsClient: accounts,
        canonicalProfileClient: CanonicalAccountProfileClient(
          clientFactory: () {
            profileRequests++;
            return MockClient((_) async => http.Response('{}', 200));
          },
        ),
      );
      final before = await AppDatabase.instance.db.query('app_settings');
      await http.runWithClient(
        () async {
          expect(await cloud.isSyncEnabled(), true);
          expect(await cloud.fetchCanonicalAccountProfile(), isNull);
          expect((await cloud.signInWithAccounts()).success, false);
          expect((await cloud.syncProductsFromCloud()).success, false);
          await expectLater(cloud.verifySyncClock(), throwsStateError);
          await cloud.fetchPlatformDefaultDarkTheme();
          await cloud.fetchSupportContact();
        },
        () => MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      expect(requests, 0);
      expect(profileRequests, 0);
      expect(accounts.calls, isEmpty);
      expect(await AppDatabase.instance.db.query('app_settings'), before);
      expect(
        identical(CloudSyncService.activity, LegacyShopsProtocol.activity),
        true,
      );
      expect(
        identical(
          CloudSyncService.shopSettingsRevision,
          LegacyShopsProtocol.shopSettingsRevision,
        ),
        true,
      );
    },
  );
  test(
    'stored legacy authority requires explicit Accounts and profile readers without hidden client fallback',
    () async {
      final accounts = _ObservedAccounts(profileSession(DateTime.now()));
      addTearDown(accounts.dispose);
      await PreferencesService().setString(
        'cloud_central_product_uid',
        accounts.session.productUid,
      );
      final before = await AppDatabase.instance.db.query('app_settings');
      var requests = 0;
      final absentAccounts = LegacyShopsProtocol(
        authority: const StoredLegacyShopsAuthority(),
        transport: const ClosedLegacyShopsTransport(),
        centralAccounts: true,
        canonicalProfiles: true,
      );
      final absentReader = LegacyShopsProtocol(
        authority: const StoredLegacyShopsAuthority(),
        transport: const ClosedLegacyShopsTransport(),
        accountsClient: accounts,
        centralAccounts: true,
        canonicalProfiles: true,
      );
      await http.runWithClient(
        () async {
          expect(await absentAccounts.fetchCanonicalAccountProfile(), isNull);
          expect((await absentAccounts.signInWithAccounts()).success, false);
          expect((await absentAccounts.syncProductsFromCloud()).success, false);
          expect(await absentReader.fetchCanonicalAccountProfile(), isNull);
        },
        () => MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      expect(requests, 0);
      expect(accounts.calls, isEmpty);
      expect(await AppDatabase.instance.db.query('app_settings'), before);
    },
  );
}
