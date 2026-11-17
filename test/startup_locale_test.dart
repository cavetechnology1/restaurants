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
  Future<File> localeFixture(String filename, String language) async {
    final file = File('${root.path}/$filename');
    final db = await databaseFactoryFfi.openDatabase(file.path);
    try {
      await db.execute(
        'CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT)',
      );
      await db.insert('app_settings', {'key': 'locale', 'value': language});
    } finally {
      await db.close();
    }
    return file;
  }

  test(
    'only a Restaurants database supplies the saved splash language',
    () async {
      final own = await localeFixture('cave_restaurants.db', 'ar');
      final bytes = await own.readAsBytes();
      for (var i = 0; i < 2; i++) {
        expect((await loadStartupLocale()).languageCode, 'ar');
      }
      expect(await own.readAsBytes(), bytes);
    },
  );

  test(
    'first launch ignores retired and POS locales and preserves all neighbor bytes',
    () async {
      final retired = await localeFixture(
        'restaurants_legacy_disabled.db',
        'ar',
      );
      final pos = await localeFixture('cave_pos.db', 'ar');
      final neighbors = {
        for (final f in [retired, pos]) f.path: await f.readAsBytes(),
      };
      // Both databases are usable, so this is not merely error fallback after
      // trying to read an invalid database or an invalid WAL.
      expect((await loadStartupLocale()).languageCode, 'en');
      for (final file in [retired, pos]) {
        for (final suffix in ['-wal', '-shm']) {
          final sidecar = File('${file.path}$suffix');
          await sidecar.writeAsString('preserve $suffix for ${file.path}');
          neighbors[sidecar.path] = await sidecar.readAsBytes();
        }
      }
      expect((await loadStartupLocale()).languageCode, 'en');
      expect(
        (await root.list().toList()).map((f) => f.path),
        unorderedEquals(neighbors.keys),
      );
      for (final entry in neighbors.entries) {
        expect(
          await File(entry.key).readAsBytes(),
          entry.value,
          reason: entry.key,
        );
      }
    },
  );

  test(
    'a link at the active name cannot supply a foreign splash language',
    () async {
      final foreign = await localeFixture('cave_pos.db', 'ar');
      final bytes = await foreign.readAsBytes();
      final alias = await Link(
        '${root.path}/cave_restaurants.db',
      ).create(foreign.path);
      expect((await loadStartupLocale()).languageCode, 'en');
      expect(await alias.target(), foreign.path);
      expect(await foreign.readAsBytes(), bytes);
    },
  );

  test(
    'a linked journal or WAL companion blocks the read without following it',
    () async {
      final own = await localeFixture('cave_restaurants.db', 'ar');
      final foreign = File('${root.path}/other-product-sidecar');
      await foreign.writeAsString('foreign bytes');
      final bytes = await own.readAsBytes();
      for (final suffix in ['-wal', '-shm', '-journal']) {
        final alias = await Link('${own.path}$suffix').create(foreign.path);
        expect((await loadStartupLocale()).languageCode, 'en', reason: suffix);
        expect(await alias.target(), foreign.path);
        expect(await own.readAsBytes(), bytes);
        expect(await foreign.readAsString(), 'foreign bytes');
        await alias.delete();
      }
      expect((await loadStartupLocale()).languageCode, 'ar');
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
