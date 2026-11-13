// Beta builds stored the database as restaurants_legacy_disabled.db. The first launch of a
// build that names it cave_restaurants.db must keep the shop's data.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  test('init renames a restaurants_legacy_disabled.db left by a beta build', () async {
    final tempDir = await Directory.systemTemp.createTemp('cave_restaurants_rename_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final database = AppDatabase.instance;
    await database.init(skipRestoreRecovery: true);
    await database.db.execute('UPDATE shop_profile SET name = ?', ['Kept']);
    await database.close();
    final legacy = '${tempDir.path}/restaurants_legacy_disabled.db';
    File('${tempDir.path}/cave_restaurants.db').renameSync(legacy);

    await database.init(skipRestoreRecovery: true);
    addTearDown(database.close);

    expect(File(legacy).existsSync(), isFalse);
    expect(File('${tempDir.path}/cave_restaurants.db').existsSync(), isTrue);
    final rows = await database.db.query('shop_profile');
    expect(rows.single['name'], 'Kept');
  });
}
