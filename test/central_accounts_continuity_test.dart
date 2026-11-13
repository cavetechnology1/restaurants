import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/secret_store.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Client extends CaveAccountsClient {
  _Client()
    : super(
        accountsOrigin: Uri.parse('https://accounts.example.test'),
        productExchange: Uri.parse(
          'https://shops.example.test/native-exchange',
        ),
        clientId: 'cave-restaurants-desktop',
        productProjectId: 'restaurants-unconfigured',
        firebaseApiKey: 'synthetic',
      );
  final started = Completer<void>(), answer = Completer<CloudSession>();
  CloudSession? current;
  int discarded = 0;
  String? language;
  bool denyLease = false;
  Completer<DateTime>? leaseGate;
  @override
  Future<DateTime> admissionLease(CloudSession session) async {
    if (denyLease) throw const CaveAuthException('sign_in_required');
    return leaseGate?.future ?? DateTime.now().add(const Duration(hours: 1));
  }

  @override
  Future<CloudSession> signInDesktop({String language = 'en'}) async {
    this.language = language;
    started.complete();
    return current = await answer.future;
  }

  @override
  Future<void> cancelSignIn() async {}
  @override
  Future<CloudSession?> restore() async => current;
  @override
  Future<void> discardSession(CloudSession session) async {
    discarded++;
    current = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PreferencesService prefs;
  late _Client client;
  late CloudSyncService cloud;
  CloudSession session(String uid) => CloudSession(
    productUid: uid,
    projectId: 'restaurants-unconfigured',
    idToken: 'synthetic-id',
    refreshToken: 'synthetic-refresh',
    email: 'synthetic@example.test',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('cave_central_continuity_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    prefs = PreferencesService();
    await prefs.ensureTable();
    FlutterSecureStorage.setMockInitialValues({});
    client = _Client();
    cloud = CloudSyncService(accountsClient: client, centralAccounts: true);
  });
  tearDown(() async {
    client.dispose();
    await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });
  test(
    'cancelling an in-flight central sign-in cannot restore cloud state or change local staff',
    () async {
      final staffBefore = await AppDatabase.instance.db.query('users');
      final result = cloud.signInWithAccounts(language: 'ar');
      await client.started.future;
      expect(client.language, 'ar');
      await cloud.cancelAccountsSignIn();
      client.answer.complete(session('original'));
      expect((await result).success, isFalse);
      expect(await prefs.getString('cloud_sync_email'), anyOf(isNull, ''));
      expect(await client.restore(), isNull);
      expect(await AppDatabase.instance.db.query('users'), staffBefore);
    },
  );
  test(
    'another central account cannot take over this local database after sign-out',
    () async {
      await prefs.setString('cloud_central_product_uid', 'original');
      final result = cloud.signInWithAccounts();
      await client.started.future;
      client.answer.complete(session('another'));
      expect((await result).success, isFalse);
      expect(await prefs.getString('cloud_central_product_uid'), 'original');
      expect(client.discarded, 1);
    },
  );
  test(
    'a new central cloud session leaves local staff IDs and sign-in mode unchanged',
    () async {
      final staffBefore = await AppDatabase.instance.db.query('users');
      final result = cloud.signInWithAccounts();
      await client.started.future;
      client.answer.complete(session('original'));
      expect((await result).success, isTrue);
      expect(await prefs.getString('cloud_central_product_uid'), 'original');
      expect(await AppDatabase.instance.db.query('users'), staffBefore);
      expect(await prefs.getString('local_sign_in_mode'), isNull);
    },
  );
  test(
    'denied product lease cannot commit account binding or impair local staff',
    () async {
      final staffBefore = await AppDatabase.instance.db.query('users');
      client.denyLease = true;
      final result = cloud.signInWithAccounts();
      await client.started.future;
      client.answer.complete(session('original'));
      expect((await result).success, false);
      expect(
        await prefs.getString('cloud_central_product_uid'),
        anyOf(isNull, ''),
      );
      expect(await prefs.getString('cloud_sync_email'), anyOf(isNull, ''));
      expect(await AppDatabase.instance.db.query('users'), staffBefore);
      expect(client.discarded, 1);
    },
  );
  test(
    'cancelling during product lease cannot commit late account binding',
    () async {
      client.leaseGate = Completer<DateTime>();
      final result = cloud.signInWithAccounts();
      await client.started.future;
      client.answer.complete(session('original'));
      await Future<void>.delayed(Duration.zero);
      await cloud.cancelAccountsSignIn();
      client.leaseGate!.complete(DateTime.now().add(const Duration(hours: 1)));
      expect((await result).success, false);
      expect(
        await prefs.getString('cloud_central_product_uid'),
        anyOf(isNull, ''),
      );
    },
  );
  Future<void> legacyProfile() async {
    await prefs.setString('cloud_sync_shop_id', 'legacy-shop');
    await prefs.setString('cloud_sync_id_token', 'legacy-id');
    await prefs.setString('cloud_sync_refresh_token', 'legacy-refresh');
    await prefs.setString('cloud_sync_email', 'old@example.test');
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

  MockClient proofClient({
    String oldUid = 'original',
    String shopOwner = 'original',
    bool refresh = false,
    Completer<void>? shopGate,
  }) => MockClient((request) async {
    if (request.url.path.endsWith('/token')) {
      return http.Response(
        jsonEncode({'id_token': 'refreshed-in-memory', 'user_id': oldUid}),
        200,
      );
    }
    if (request.url.path.endsWith('accounts:lookup')) {
      final token = (jsonDecode(request.body) as Map)['idToken'];
      if (refresh && token == 'legacy-id') return http.Response('{}', 400);
      return http.Response(
        jsonEncode({
          'users': [
            {'localId': oldUid, 'email': 'synthetic@example.test'},
          ],
        }),
        200,
      );
    }
    if (shopGate != null) await shopGate.future;
    return http.Response(
      jsonEncode({
        'fields': encodeFirestoreFields({
          'ownerId': shopOwner,
          'adminIds': <String>[],
        }),
      }),
      200,
    );
  });
  test(
    'same-owner migration proves exact UID and shop without altering local profile or queue',
    () async {
      await legacyProfile();
      final orders = await AppDatabase.instance.db.query('orders');
      final staff = await AppDatabase.instance.db.query('users');
      client.answer.complete(session('original'));
      final result = await http.runWithClient(
        cloud.signInWithAccounts,
        () => proofClient(refresh: true),
      );
      expect(result.success, true);
      expect(await prefs.getString('cloud_central_product_uid'), 'original');
      expect(await prefs.getString('cloud_central_shop_id'), 'legacy-shop');
      expect(await prefs.getString('cloud_sync_id_token'), 'legacy-id');
      expect(
        await prefs.getString('cloud_sync_refresh_token'),
        'legacy-refresh',
      );
      expect(
        await prefs.getString('cloud_sync_last_order_sync'),
        'unchanged-cursor',
      );
      expect(await prefs.getBool('cloud_sync_enabled'), false);
      expect(await AppDatabase.instance.db.query('orders'), orders);
      expect(await AppDatabase.instance.db.query('users'), staff);
    },
  );
  for (final foreignUid in [true, false]) {
    test(
      'migration rejects ${foreignUid ? 'same-email different UID' : 'same UID foreign shop'} and preserves old state',
      () async {
        await legacyProfile();
        final before = await AppDatabase.instance.db.query(
          'app_settings',
          orderBy: 'key',
        );
        final orders = await AppDatabase.instance.db.query('orders');
        client.answer.complete(session('original'));
        final result = await http.runWithClient(
          cloud.signInWithAccounts,
          () => proofClient(
            oldUid: foreignUid ? 'another' : 'original',
            shopOwner: foreignUid ? 'original' : 'another',
          ),
        );
        expect(result.success, false);
        expect(
          await AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
          before,
        );
        expect(await AppDatabase.instance.db.query('orders'), orders);
      },
    );
  }
  test(
    'offline proof and interrupted binding transaction preserve legacy credentials and metadata',
    () async {
      await legacyProfile();
      final before = await AppDatabase.instance.db.query(
        'app_settings',
        orderBy: 'key',
      );
      expect(
        (await http.runWithClient(
          cloud.signInWithAccounts,
          () => MockClient((_) async => throw http.ClientException('offline')),
        )).success,
        false,
      );
      expect(
        await AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
        before,
      );
      await AppDatabase.instance.db.execute(
        "CREATE TRIGGER fail_binding BEFORE INSERT ON app_settings WHEN NEW.key='cloud_central_shop_id' BEGIN SELECT RAISE(ABORT, 'synthetic interruption'); END",
      );
      client.answer.complete(session('original'));
      expect(
        (await http.runWithClient(
          cloud.signInWithAccounts,
          proofClient,
        )).success,
        false,
      );
      expect(
        await AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
        before,
      );
      expect(await client.restore(), isNull);
    },
  );
  test(
    'cancellation while checking legacy shop cannot commit binding',
    () async {
      await legacyProfile();
      final before = await AppDatabase.instance.db.query(
        'app_settings',
        orderBy: 'key',
      );
      final gate = Completer<void>();
      client.answer.complete(session('original'));
      final result = http.runWithClient(
        cloud.signInWithAccounts,
        () => proofClient(shopGate: gate),
      );
      await client.started.future;
      await cloud.cancelAccountsSignIn();
      gate.complete();
      expect((await result).success, false);
      expect(
        await AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
        before,
      );
    },
  );
  test('native A cannot bind after a newer vault B session commits', () async {
    await legacyProfile();
    final result = http.runWithClient(cloud.signInWithAccounts, proofClient);
    await client.started.future;
    final store = SecretStore();
    await store.storeSession(
      idToken: 'B',
      refreshToken: 'B-refresh',
      metadata: {'cloud_sync_email': 'B@example.test'},
    );
    final pointer = await prefs.getString(SecretStore.activeSessionKey);
    client.answer.complete(session('original'));
    expect((await result).success, false);
    expect(await prefs.getString('cloud_central_product_uid'), isNull);
    expect(await prefs.getString('cloud_sync_email'), 'B@example.test');
    expect(await prefs.getString(SecretStore.activeSessionKey), pointer);
    expect(await store.get('cloud_sync_id_token'), 'B');
  });
  test(
    'unavailable retired vault B never starts migration using retained plaintext A',
    () async {
      await legacyProfile();
      final store = SecretStore();
      await store.storeSession(
        idToken: 'B',
        refreshToken: 'B-refresh',
        metadata: {'cloud_sync_email': 'B@example.test'},
      );
      FlutterSecureStorage.setMockInitialValues({});
      var requests = 0;
      final result = await http.runWithClient(
        cloud.signInWithAccounts,
        () => MockClient((_) async {
          requests++;
          throw StateError('No proof request is authorized');
        }),
      );
      expect(result.success, false);
      expect(requests, 0);
      expect(client.started.isCompleted, false);
      expect(await prefs.getString('cloud_central_product_uid'), isNull);
      expect(await prefs.getString('cloud_sync_email'), 'B@example.test');
      expect(await prefs.getString('cloud_sync_id_token'), 'legacy-id');
    },
  );
}
