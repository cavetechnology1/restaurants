import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  test('the till database is opened crash-safe (WAL + synchronous FULL)', () async {
    final dir = await Directory.systemTemp.createTemp('cave_restaurants_durability_');
    addTearDown(() async {
      await AppDatabase.instance.close();
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;

    expect((await db.rawQuery('PRAGMA synchronous')).first.values.first, 2); // FULL
    expect((await db.rawQuery('PRAGMA journal_mode')).first.values.first, 'wal');
    expect((await db.rawQuery('PRAGMA foreign_keys')).first.values.first, 1);
  });
}
