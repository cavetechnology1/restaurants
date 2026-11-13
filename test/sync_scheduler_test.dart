// Verifies SyncScheduler's most important safety property: a shop that's
// never linked to the cloud sees zero network activity from it. Both sweep
// methods must bail out immediately (isSyncEnabled() reads local prefs -
// no network - and defaults to false when never configured), never
// throwing and never hanging, against a real (temp, isolated) database.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/sync_scheduler.dart';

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
    'push and pull sweeps complete instantly with no error for a shop that never linked cloud sync',
    () async {
      final scheduler = SyncScheduler(CloudSyncService());

      // Neither call should throw, hang, or require network - isSyncEnabled()
      // is a local-prefs read that defaults to false, checked before any
      // http call. A regression that moved the check after a network call
      // (or dropped it) would make this test hang/timeout instead of
      // completing quickly.
      await scheduler
          .runPushSweep()
          .timeout(const Duration(seconds: 5));
      await scheduler
          .runPullSweep()
          .timeout(const Duration(seconds: 5));
    },
  );
}
