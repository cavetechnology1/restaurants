import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/web_order_projection_store.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';

class Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late CloudSyncService cloud;
  late PathProviderPlatform oldPaths;
  final request = WebOrderProjectionRequest(
    shopId: 'shop',
    orderId: 'order',
    registerId: 'till',
    branchId: 'main',
    actorUid: 'owner',
    sourceVersion: '1:2',
  );
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('pos_projection_native_fake_');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = Paths(temp.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    FlutterSecureStorage.setMockInitialValues({
      'restaurants_cloud_sync_id_token':
          'h.${base64Url.encode(utf8.encode('{"user_id":"owner"}')).replaceAll('=', '')}.s',
    });
    await prefs.setBool('cloud_sync_enabled', true);
    await prefs.setString('cloud_sync_id_token', 'preserved-plaintext');
    await prefs.setString('cloud_sync_credential_revision', 'initial');
    await prefs.setString('cloud_sync_shop_id', 'shop');
    await prefs.setString('till_id', 'till');
    await prefs.setString(
      'cloud_sync_token_expiry',
      DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
    );
    await ThisBranch.save(const ShopBranch(id: 'main', nameEn: 'Main'));
    cloud = CloudSyncService(centralAccounts: false);
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
    PathProviderPlatform.instance = oldPaths;
  });
  Future<Map<String, Object?>> snapshot() async => {
    for (final table in [
      'app_settings',
      'shop_profile',
      'users',
      'orders',
      'order_tenders',
      'products',
    ])
      table: await AppDatabase.instance.db.query(table),
    'vault': await const FlutterSecureStorage().readAll(),
  };
  Matcher denial(String code) =>
      throwsA(isA<StateError>().having((e) => e.message, 'failure code', code));

  Future<void> noDispatch(
    NativeShopsProjectionOperations ops,
    String code, {
    http.Response? response,
  }) async {
    final before = await snapshot();
    var calls = 0;
    await http.runWithClient(
      () async {
        await expectLater(ops.currentActorUid(), denial(code));
        for (final action in [ops.claim, ops.record, ops.release]) {
          await expectLater(action(request.toServerInput()), denial(code));
        }
      },
      () => MockClient((_) async {
        calls++;
        return response ??
            http.Response('{"result":{"receipt":{},"replay":false}}', 200);
      }),
    );
    expect(
      calls,
      0,
      reason: 'Qualification is not permission to bypass the product boundary.',
    );
    expect(await snapshot(), before);
  }

  test('native projection remains disabled without qualification', () async {
    await noDispatch(
      NativeShopsProjectionOperations(cloud: cloud, request: request),
      'WEB_ORDER_PROJECTION_DISABLED',
    );
  });
  test(
    'qualification and retained auth cannot enable retired Shops callables',
    () async {
      expect(PosProductBoundary.legacyShopsEnabled, false);
      await noDispatch(
        NativeShopsProjectionOperations(
          cloud: cloud,
          request: request,
          qualified: true,
        ),
        'WEB_ORDER_PROJECTION_CONTEXT_CHANGED',
      );
    },
  );
  test(
    'same UID credential replacement cannot reactivate a retained bridge',
    () async {
      final ops = NativeShopsProjectionOperations(
        cloud: cloud,
        request: request,
        qualified: true,
      );
      // This mutation actually executes. There is no HTTP pending state in this
      // product, so do not pretend an unreachable mock callback tested a race.
      await PreferencesService().setString(
        'cloud_sync_credential_revision',
        'replacement',
      );
      await noDispatch(ops, 'WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
      expect(
        await PreferencesService().getString('cloud_sync_credential_revision'),
        'replacement',
      );
    },
  );
  test('immediate auth cancellation invalidates even unchanged UID', () async {
    final ops = NativeShopsProjectionOperations(
      cloud: cloud,
      request: request,
      qualified: true,
    );
    await cloud.cancelAccountsSignIn();
    await noDispatch(ops, 'WEB_ORDER_PROJECTION_SESSION_CHANGED');
  });
  test(
    'foreign shop branch register and operation input never dispatch',
    () async {
      for (final key in ['cloud_sync_shop_id', 'till_id']) {
        await PreferencesService().setString(key, 'other');
        await noDispatch(
          NativeShopsProjectionOperations(
            cloud: cloud,
            request: request,
            qualified: true,
          ),
          'WEB_ORDER_PROJECTION_CONTEXT_CHANGED',
        );
      }
      await ThisBranch.save(const ShopBranch(id: 'other', nameEn: 'Other'));
      final ops = NativeShopsProjectionOperations(
        cloud: cloud,
        request: request,
        qualified: true,
      );
      await noDispatch(ops, 'WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
      final before = await snapshot();
      var calls = 0;
      await http.runWithClient(
        () async {
          for (final action in [ops.claim, ops.record, ops.release]) {
            await expectLater(
              action({...request.toServerInput(), 'actorUid': 'other'}),
              denial('WEB_ORDER_PROJECTION_CONTEXT_CHANGED'),
            );
          }
        },
        () => MockClient((_) async {
          calls++;
          return http.Response('{"result":{}}', 200);
        }),
      );
      expect(calls, 0);
      expect(await snapshot(), before);
    },
  );
  test('database reopen invalidates a retained projection session', () async {
    final ops = NativeShopsProjectionOperations(
      cloud: cloud,
      request: request,
      qualified: true,
    );
    await AppDatabase.instance.close();
    await AppDatabase.instance.init();
    await noDispatch(ops, 'WEB_ORDER_PROJECTION_SESSION_CHANGED');
  });
  test(
    'a callable response cannot admit a disabled bridge, including error or replay',
    () async {
      for (final reply in [
        http.Response('{"error":{"message":"denied"}}', 403),
        http.Response('{"result":{"receipt":{},"replay":true}}', 200),
      ]) {
        await noDispatch(
          NativeShopsProjectionOperations(
            cloud: cloud,
            request: request,
            qualified: true,
          ),
          'WEB_ORDER_PROJECTION_CONTEXT_CHANGED',
          response: reply,
        );
      }
    },
  );
  // Pure archived claim/record protocol, receipt/replay and in-flight actor
  // coverage stays executable in web_order_projection_session_test.dart and
  // web_order_projection_receipt_test.dart. Native Restaurants auth/transport
  // coverage is in cloud_status_http_transport_test.dart; no legacy opt-in.
}
