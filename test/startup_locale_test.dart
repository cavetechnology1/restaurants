import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/app/startup_locale.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previous;
  setUp(() async {
    previous = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('pos_startup_locale_');
    PathProviderPlatform.instance = _Paths(root.path);
    sqfliteFfiInit();
  });
  tearDown(() async {
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  test('cold startup never creates a database', () async {
    expect((await loadStartupLocale()).languageCode, 'en');
    expect(await root.list().toList(), isEmpty);
  });
  test(
    'saved language is read repeatedly without migrating or changing it',
    () async {
      for (final filename in ['restaurants_legacy_disabled.db', 'cave_restaurants.db']) {
        final file = File('${root.path}/$filename');
        final db = await databaseFactoryFfi.openDatabase(file.path);
        await db.execute(
          'CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT)',
        );
        await db.insert('app_settings', {'key': 'locale', 'value': 'ar'});
        await db.close();
        final bytes = await file.readAsBytes();
        for (var i = 0; i < 2; i++) {
          expect((await loadStartupLocale()).languageCode, 'ar');
        }
        expect(await file.readAsBytes(), bytes);
        expect(await file.exists(), isTrue);
        await file.delete();
      }
    },
  );
  test(
    'corrupt database keeps recovery reachable and bytes untouched',
    () async {
      final file = File('${root.path}/cave_restaurants.db');
      await file.writeAsString('synthetic damaged database');
      expect((await loadStartupLocale()).languageCode, 'en');
      expect(await file.readAsString(), 'synthetic damaged database');
    },
  );
}
