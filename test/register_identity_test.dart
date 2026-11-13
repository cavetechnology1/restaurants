// Synthetic isolated database tests for local register identity.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/register_identity.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'cave_restaurants_sync_scheduler_test_',
    );
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test(
    'register identity is atomic, offline and stable across repeated reads',
    () async {
      final registers = await Future.wait(
        List.generate(
          8,
          (_) => RegisterIdentity.loadOrCreate(defaultName: 'Counter 1'),
        ),
      );
      expect(registers.map((r) => r.id).toSet(), hasLength(1));
      expect(registers.first.id, matches(RegExp(r'^till-[0-9a-f-]{36}$')));
      expect(registers.first.name, 'Counter 1');
      expect((await RegisterIdentity.loadOrCreate()).id, registers.first.id);
    },
  );

  test(
    'upgrade preserves legacy identity and uses register name, not branch name',
    () async {
      final prefs = PreferencesService();
      await prefs.setString('till_id', 'till-legacy');
      await prefs.setString('till_name', '  Counter 2  ');
      final register = await RegisterIdentity.loadOrCreate(
        defaultName: 'Desktop',
      );
      expect(register.id, 'till-legacy');
      expect(register.name, 'Counter 2');
    },
  );

  test(
    'blank stored identity is repaired without touching shop or branch',
    () async {
      final prefs = PreferencesService();
      await prefs.setString('till_id', ' ');
      await prefs.setString('cloud_sync_shop_id', 'synthetic-shop');
      await prefs.setString('this_branch', 'synthetic-branch');
      final register = await RegisterIdentity.loadOrCreate(defaultName: '');
      expect(register.id, startsWith('till-'));
      expect(register.name, 'POS');
      expect(await prefs.getString('cloud_sync_shop_id'), 'synthetic-shop');
      expect(await prefs.getString('this_branch'), 'synthetic-branch');
    },
  );
}
