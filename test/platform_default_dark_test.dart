import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/platform_theme.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

http.Response _config(Map<String, Object?> fields) => http.Response(
  jsonEncode({
    'name': 'projects/test/databases/(default)/documents/appConfig/public',
    'fields': {
      for (final e in fields.entries) e.key: {'stringValue': e.value},
    },
  }),
  200,
);

Future<PreferencesService> _database() async {
  final root = await Directory.systemTemp.createTemp('cave_platform_dark_');
  PathProviderPlatform.instance = _Paths(root.path);
  await AppDatabase.instance.init();
  addTearDown(() async {
    await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });
  final prefs = PreferencesService();
  await prefs.ensureTable();
  return prefs;
}

void main() {
  test('only black means Black; everything else is Dark', () {
    expect(PlatformTheme.normalize('black'), 'black');
    for (final v in ['dark', 'light', '', 'Black', 'purple', null, 3, true]) {
      expect(PlatformTheme.normalize(v), 'dark', reason: '$v');
    }
  });

  test('the cached value round-trips and defaults to Dark', () async {
    final prefs = await _database();
    expect(await PlatformTheme.load(prefs), 'dark');
    await PlatformTheme.save(prefs, 'black');
    expect(await PlatformTheme.load(prefs), 'black');
    await PlatformTheme.save(prefs, 'nonsense');
    expect(await PlatformTheme.load(prefs), 'dark');
  });

  group('fetching the platform default from appConfig/public', () {
    test('reads the public document without signing in, and remembers it', () async {
      final prefs = await _database();
      late Uri seen;
      late Map<String, String> headers;
      final client = MockClient((request) async {
        seen = request.url;
        headers = request.headers;
        return _config({'whatsapp': '+961 1', 'defaultDarkTheme': 'black'});
      });
      final value = await http.runWithClient(
        () => CloudSyncService().fetchPlatformDefaultDarkTheme(),
        () => client,
      );
      expect(value, 'black');
      expect(seen.path, endsWith('/documents/appConfig/public'));
      expect(headers.containsKey('authorization'), isFalse);
      expect(await PlatformTheme.load(prefs), 'black');
    });

    test('a document without the field means Dark', () async {
      await _database();
      final client = MockClient((_) async => _config({'email': 'info@cave.technology'}));
      expect(
        await http.runWithClient(() => CloudSyncService().fetchPlatformDefaultDarkTheme(), () => client),
        'dark',
      );
    });

    test('offline, it keeps the last known value and never throws', () async {
      final prefs = await _database();
      await PlatformTheme.save(prefs, 'black');
      final offline = MockClient((_) async => throw const SocketException('offline'));
      expect(
        await http.runWithClient(() => CloudSyncService().fetchPlatformDefaultDarkTheme(), () => offline),
        'black',
      );
      final broken = MockClient((_) async => http.Response('nope', 500));
      expect(
        await http.runWithClient(() => CloudSyncService().fetchPlatformDefaultDarkTheme(), () => broken),
        'black',
      );
    });
  });

  group('what System means', () {
    ProviderContainer container({
      ThemeMode mode = ThemeMode.system,
      bool explicitBlack = false,
      bool platformBlack = false,
    }) {
      final c = ProviderContainer(overrides: [
        themeModeProvider.overrideWith((_) => mode),
        themeBlackProvider.overrideWith((_) => explicitBlack),
        platformDarkIsBlackProvider.overrideWith((_) => platformBlack),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    test('System follows the platform default', () {
      expect(container(platformBlack: true).read(darkSlotIsBlackProvider), isTrue);
      expect(container(platformBlack: false).read(darkSlotIsBlackProvider), isFalse);
    });

    test('an explicit Dark or Light ignores the platform default', () {
      expect(container(mode: ThemeMode.dark, platformBlack: true).read(darkSlotIsBlackProvider), isFalse);
      expect(container(mode: ThemeMode.light, platformBlack: true).read(darkSlotIsBlackProvider), isFalse);
    });

    test('an explicit Black is Black whatever the platform default is', () {
      expect(
        container(mode: ThemeMode.dark, explicitBlack: true, platformBlack: false).read(darkSlotIsBlackProvider),
        isTrue,
      );
    });

    test('changing the platform default updates the dark slot', () {
      final c = container();
      expect(c.read(darkSlotIsBlackProvider), isFalse);
      c.read(platformDarkIsBlackProvider.notifier).state = true;
      expect(c.read(darkSlotIsBlackProvider), isTrue);
    });
  });

  test('the refresh provider fetches once and applies the value', () async {
    final prefs = await _database();
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return _config({'defaultDarkTheme': 'black'});
    });
    final c = ProviderContainer();
    addTearDown(c.dispose);
    expect(c.read(platformDarkIsBlackProvider), isFalse);
    await http.runWithClient(() => c.read(platformDarkThemeRefreshProvider.future), () => client);
    expect(c.read(platformDarkIsBlackProvider), isTrue);
    expect(calls, 1);
    expect(await PlatformTheme.load(prefs), 'black');
  });

  testWidgets('a dark device on System gets the platform default theme', (tester) async {
    Future<Color> pageColor({required bool deviceDark, required bool platformBlack}) async {
      tester.platformDispatcher.platformBrightnessTestValue = deviceDark ? Brightness.dark : Brightness.light;
      final c = ProviderContainer(overrides: [
        themeModeProvider.overrideWith((_) => ThemeMode.system),
        platformDarkIsBlackProvider.overrideWith((_) => platformBlack),
      ]);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: Consumer(
            builder: (context, ref, _) => MaterialApp(
              theme: PosTheme.light(),
              darkTheme: ref.watch(darkSlotIsBlackProvider) ? PosTheme.black() : PosTheme.dark(),
              themeMode: ref.watch(themeModeProvider),
              home: const Scaffold(body: SizedBox()),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      return Theme.of(tester.element(find.byType(Scaffold))).scaffoldBackgroundColor;
    }

    addTearDown(tester.platformDispatcher.clearAllTestValues);
    expect(await pageColor(deviceDark: true, platformBlack: true), CaveTokens.charcoal);
    expect(await pageColor(deviceDark: true, platformBlack: false), CaveTokens.gray900);
    expect(await pageColor(deviceDark: false, platformBlack: true), CaveTokens.gray50);
  });
}
