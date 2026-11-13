import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/app/startup_window.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('compact frames fit offset and undersized work areas', () {
    const area = Rect.fromLTWH(-1920, -800, 900, 600);
    expect(
      fitStartupBounds(const Rect.fromLTWH(0, 0, 642, 424), area),
      const Rect.fromLTWH(-1662, -624, 642, 424),
    );
    expect(
      fitStartupBounds(
        const Rect.fromLTWH(0, 0, 642, 424),
        const Rect.fromLTWH(100, 40, 400, 300),
      ),
      const Rect.fromLTWH(100, 40, 400, 300),
    );
  });
  late Directory root;
  late PreferencesService prefs;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cave_startup_window_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    prefs = PreferencesService();
    await prefs.ensureTable();
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });

  test(
    'the till opens in full screen unless the owner turned it off',
    () async {
      expect(await startsFullScreen(prefs), isTrue, reason: 'on by default');
      await prefs.setBool(startFullScreenKey, false);
      expect(await startsFullScreen(prefs), isFalse);
      await prefs.setBool(startFullScreenKey, true);
      expect(await startsFullScreen(prefs), isTrue);
    },
  );

  test('a window that cannot change never stops the app starting', () async {
    // No window plugin in a test: this must still return normally.
    await applyStartupWindow(prefs);
  });
}
