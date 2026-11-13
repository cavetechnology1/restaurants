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
    PathProviderPlatform.instance = Paths(temp.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    FlutterSecureStorage.setMockInitialValues({
      'cloud_sync_id_token':
          'h.${base64Url.encode(utf8.encode('{"user_id":"owner"}')).replaceAll('=', '')}.s',
    });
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
  });
  test('native projection remains disabled without qualification', () async {
    final ops = NativeShopsProjectionOperations(cloud: cloud, request: request);
    await expectLater(ops.currentActorUid(), throwsStateError);
    await expectLater(ops.claim(request.toServerInput()), throwsStateError);
  });
  test(
    'fake HTTP uses exact Shops callable origin and authenticated envelope',
    () async {
      final ops = NativeShopsProjectionOperations(
        cloud: cloud,
        request: request,
        qualified: true,
      );
      final paths = <String>[];
      await http.runWithClient(
        () async {
          expect(await ops.currentActorUid(), 'owner');
          await ops.claim(request.toServerInput());
          expect((await ops.record(request.toServerInput()))['replay'], false);
        },
        () => MockClient((req) async {
          expect(req.url.host, 'us-central1-restaurants-unconfigured.cloudfunctions.net');
          paths.add(req.url.path);
          expect(req.headers['Authorization'], startsWith('Bearer h.'));
          expect(jsonDecode(req.body), {'data': request.toServerInput()});
          return http.Response(
            jsonEncode({
              'result': {'receipt': {}, 'replay': false},
            }),
            200,
          );
        }),
      );
      expect(paths, ['/claimPosOnlineOrder', '/recordPosOrderProjection']);
    },
  );
  test(
    'same UID credential replacement invalidates pending response',
    () async {
      final ops = NativeShopsProjectionOperations(
        cloud: cloud,
        request: request,
        qualified: true,
      );
      await http.runWithClient(
        () async {
          await expectLater(
            ops.record(request.toServerInput()),
            throwsStateError,
          );
        },
        () => MockClient((_) async {
          await PreferencesService().setString(
            'cloud_sync_credential_revision',
            'replacement',
          );
          return http.Response(
            jsonEncode({
              'result': {'receipt': {}, 'replay': false},
            }),
            200,
          );
        }),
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
    await expectLater(ops.currentActorUid(), throwsStateError);
  });
  test('wrong shop or register fails before HTTP', () async {
    final ops = NativeShopsProjectionOperations(
      cloud: cloud,
      request: request,
      qualified: true,
    );
    await PreferencesService().setString('till_id', 'other');
    await http.runWithClient(() async {
      await expectLater(ops.claim(request.toServerInput()), throwsStateError);
    }, () => MockClient((_) async => throw StateError('Unexpected HTTP')));
  });
  test('context change while HTTP pending discards response', () async {
    final ops = NativeShopsProjectionOperations(
      cloud: cloud,
      request: request,
      qualified: true,
    );
    await http.runWithClient(
      () async {
        await expectLater(
          ops.record(request.toServerInput()),
          throwsStateError,
        );
      },
      () => MockClient((_) async {
        await PreferencesService().setString('cloud_sync_shop_id', 'other');
        return http.Response(
          jsonEncode({
            'result': {'receipt': {}, 'replay': false},
          }),
          200,
        );
      }),
    );
  });
  test('callable error fails closed rather than treating as success', () async {
    final ops = NativeShopsProjectionOperations(
      cloud: cloud,
      request: request,
      qualified: true,
    );
    await http.runWithClient(
      () async {
        await expectLater(ops.claim(request.toServerInput()), throwsStateError);
      },
      () => MockClient(
        (_) async => http.Response('{"error":{"message":"denied"}}', 403),
      ),
    );
  });
}
