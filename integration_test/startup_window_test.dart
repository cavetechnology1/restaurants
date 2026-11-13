import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/app/startup.dart';
import 'package:cave_restaurants/app/startup_locale.dart';
import 'package:cave_restaurants/app/startup_window.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:window_manager/window_manager.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('technology.cave.restaurants/startup');
  Future<Map<Object?, Object?>> state() async =>
      (await native.invokeMapMethod<Object?, Object?>('state'))!;
  Future<void> transition(WidgetTester tester) async {
    for (var i = 0; i < 80; i++) {
      if ((await state())['transitioning'] == false) return;
      await tester.pump(const Duration(milliseconds: 100));
    }
    fail('Native fullscreen transition did not finish');
  }

  testWidgets(
    'native compact, cold/repeated local startup, locale, recovery and saved modes',
    (tester) async {
      if (!Platform.isMacOS) return;
      final previous = PathProviderPlatform.instance;
      final root = await Directory.systemTemp.createTemp('pos_native_startup_');
      PathProviderPlatform.instance = _Paths(root.path);
      await windowManager.ensureInitialized();
      final window = DesktopSplashWindow();
      try {
        expect((await loadStartupLocale()).languageCode, 'en');
        for (final language in ['en', 'ar']) {
          for (var launch = 0; launch < 2; launch++) {
            await AppDatabase.instance.init();
            final prefs = PreferencesService();
            await prefs.ensureTable();
            await prefs.setString('locale', language);
            await prefs.setBool(startFullScreenKey, false);
            await AppDatabase.instance.close();
            final locale = await loadStartupLocale();
            expect(locale.languageCode, language);
            await window.begin();
            await transition(tester);
            final compact = await state();
            final content = (compact['content'] as List).cast<num>();
            expect(content[2], 642);
            expect(content[3], 396);
            final frame = (compact['frame'] as List).cast<num>();
            final area = (compact['workArea'] as List).cast<num>();
            expect(frame[0] + frame[2] / 2, closeTo(area[0] + area[2] / 2, 1));
            expect(frame[1] + frame[3] / 2, closeTo(area[1] + area[3] / 2, 1));
            final gate = Completer<Widget>();
            await tester.pumpWidget(
              PosStartup(
                key: UniqueKey(),
                locale: locale,
                window: window,
                initialize: () async {
                  await AppDatabase.instance.init();
                  return gate.future;
                },
              ),
            );
            for (var tick = 0; tick < 10; tick++) {
              await tester.pump(const Duration(milliseconds: 100));
            }
            expect(
              find.text(language == 'ar' ? 'نقطة مبيع كهف' : 'Cave Restaurants'),
              findsOneWidget,
            );
            gate.complete(const MaterialApp(home: Text('local ready')));
            await tester.pumpAndSettle();
            expect(find.text('local ready'), findsOneWidget);
            expect((await state())['fullScreen'], false);
            await AppDatabase.instance.close();
          }
        }
        await AppDatabase.instance.init();
        final prefs = PreferencesService();
        await prefs.setBool(startFullScreenKey, true);
        await window.finish();
        await transition(tester);
        expect((await state())['fullScreen'], true);
        await window.begin();
        await transition(tester);
        expect((await state())['fullScreen'], false);
        expect(await prefs.getBool(startFullScreenKey), true);
        await prefs.setBool(startFullScreenKey, false);
        var attempts = 0;
        await tester.pumpWidget(
          PosStartup(
            key: UniqueKey(),
            locale: const Locale('ar'),
            window: window,
            initialize: () async {
              if (attempts++ == 0) {
                throw StateError('synthetic database locked');
              }
              return const MaterialApp(home: Text('recovered'));
            },
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('إعادة المحاولة'), findsOneWidget);
        await tester.tap(find.text('إعادة المحاولة'));
        await tester.pumpAndSettle();
        expect(find.text('recovered'), findsOneWidget);
      } finally {
        await native.invokeMethod<void>('finish', {'fullScreen': false});
        await transition(tester);
        await AppDatabase.instance.close();
        PathProviderPlatform.instance = previous;
        await root.delete(recursive: true);
      }
    },
  );
}
