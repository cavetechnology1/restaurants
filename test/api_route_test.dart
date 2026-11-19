// Where Google is blocked, Cave Restaurants reaches the cloud through Cave's proxy
// (api.cave.technology): the right way is picked, saved for next time, and
// every Google address is rewritten to the proxy's.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

/// Google answers [google] (null: no answer at all); the proxy answers 200.
MockClient _net({int? google, bool proxy = true}) => MockClient((req) async {
  if (req.url.host == 'proxy.example.test') {
    if (!proxy) throw const SocketException('unreachable');
    return http.Response('ok', 200);
  }
  if (google == null) throw const SocketException('blocked');
  return http.Response('', google);
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late LegacyShopsRoute route;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_route_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    route = LegacyShopsRoute(
      proxy: Uri.https('proxy.example.test'),
      probe: Uri.https('google.example.test'),
      servicePaths: {
        'firestore.googleapis.com': '/firestore',
        'identitytoolkit.googleapis.com': '/identitytoolkit',
        'securetoken.googleapis.com': '/securetoken',
      },
      clientFactory: () => throw StateError('explicit_mock_client_required'),
      preferences: PreferencesService(),
    );
  });

  tearDown(() async {
    route.viaProxy = false;
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  test('direct: Google addresses are left alone', () {
    final u = Uri.parse(
      'https://firestore.googleapis.com/v1/projects/test/databases/(default)/documents/shops/a',
    );
    expect(route.route(u), u);
  });

  test('through the proxy: each Google service has its own path', () {
    route.viaProxy = true;
    String r(String u) => route.route(Uri.parse(u)).toString();
    expect(
      r(
        'https://firestore.googleapis.com/v1/projects/test/databases/(default)/documents:commit',
      ),
      'https://proxy.example.test/firestore/v1/projects/test/databases/(default)/documents:commit',
    );
    expect(
      r(
        'https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=K',
      ),
      'https://proxy.example.test/identitytoolkit/v1/accounts:signInWithPassword?key=K',
    );
    expect(
      r('https://securetoken.googleapis.com/v1/token?key=K'),
      'https://proxy.example.test/securetoken/v1/token?key=K',
    );
    expect(r('https://disabled.invalid'), 'https://disabled.invalid');
    expect(r('https://disabled.invalid'), 'https://disabled.invalid');
    // Not Google: unchanged.
    expect(r('https://disabled.invalid'), 'https://disabled.invalid');
  });

  test('Google answering (even 404) means direct', () async {
    expect(await route.check(client: _net(google: 404)), isFalse);
    expect(route.viaProxy, isFalse);
  });

  test(
    'Google refusing the country (403) or not answering means the proxy, saved for next start',
    () async {
      expect(await route.check(client: _net(google: 403)), isTrue);
      expect(route.viaProxy, isTrue);
      route.viaProxy = false;
      await route.load();
      expect(route.viaProxy, isTrue);

      expect(await route.check(client: _net(google: 404)), isFalse);
      expect(await route.check(client: _net(google: null)), isTrue);
    },
  );

  test('offline (nothing answers): keeps the route it had', () async {
    route.viaProxy = true;
    expect(await route.check(client: _net(google: null, proxy: false)), isNull);
    expect(route.viaProxy, isTrue);
  });
}
