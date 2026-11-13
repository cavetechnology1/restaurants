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
  if (req.url.host == ApiRoute.proxyHost) {
    if (!proxy) throw const SocketException('unreachable');
    return http.Response('ok', 200);
  }
  if (google == null) throw const SocketException('blocked');
  return http.Response('', google);
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_route_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    ApiRoute.viaProxyForTest = false;
  });

  tearDown(() async {
    ApiRoute.viaProxyForTest = false;
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  test('direct: Google addresses are left alone', () {
    final u = Uri.parse(
      'https://disabled.invalid)/documents/shops/a',
    );
    expect(ApiRoute.route(u), u);
  });

  test('through the proxy: each Google service has its own path', () {
    ApiRoute.viaProxyForTest = true;
    String r(String u) => ApiRoute.route(Uri.parse(u)).toString();
    expect(
      r(
        'https://disabled.invalid)/documents:commit',
      ),
      'https://disabled.invalid)/documents:commit',
    );
    expect(
      r(
        'https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=K',
      ),
      'https://disabled.invalid',
    );
    expect(
      r('https://securetoken.googleapis.com/v1/token?key=K'),
      'https://disabled.invalid',
    );
    expect(
      r(
        'https://disabled.invalid',
      ),
      'https://disabled.invalid',
    );
    expect(
      r('https://disabled.invalid'),
      'https://disabled.invalid',
    );
    // Not Google: unchanged.
    expect(
      r('https://disabled.invalid'),
      'https://disabled.invalid',
    );
  });

  test('Google answering (even 404) means direct', () async {
    expect(await ApiRoute.check(client: _net(google: 404)), isFalse);
    expect(ApiRoute.viaProxy, isFalse);
  });

  test(
    'Google refusing the country (403) or not answering means the proxy, saved for next start',
    () async {
      expect(await ApiRoute.check(client: _net(google: 403)), isTrue);
      expect(ApiRoute.viaProxy, isTrue);
      ApiRoute.viaProxyForTest = false;
      await ApiRoute.load();
      expect(ApiRoute.viaProxy, isTrue);

      expect(await ApiRoute.check(client: _net(google: 404)), isFalse);
      expect(await ApiRoute.check(client: _net(google: null)), isTrue);
    },
  );

  test('offline (nothing answers): keeps the route it had', () async {
    ApiRoute.viaProxyForTest = true;
    expect(
      await ApiRoute.check(client: _net(google: null, proxy: false)),
      isNull,
    );
    expect(ApiRoute.viaProxy, isTrue);
  });
}
