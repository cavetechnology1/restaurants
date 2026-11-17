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

class _CountingThemeService extends CloudSyncService {
  int reads = 0;

  @override
  Future<String> fetchPlatformDefaultDarkTheme() {
    reads++;
    return super.fetchPlatformDefaultDarkTheme();
  }
}

// Prove that this package:http zone actually intercepts the client before
// counting traffic from the app. The sentinel is handled only by MockClient.
Future<T> _withoutLegacyRequests<T>(Future<T> Function() work) async {
  final calls = <Uri>[];
  final sentinel = Uri.https('fixture.invalid', '/test-client');
  final client = MockClient((request) async {
    calls.add(request.url);
    return http.Response(
      jsonEncode({
        'fields': {
          'defaultDarkTheme': {'stringValue': 'black'},
        },
      }),
      200,
    );
  });
  return http.runWithClient(() async {
    await http.get(sentinel);
    expect(calls, [sentinel]);
    calls.clear();
    final result = await work();
    expect(
      calls,
      isEmpty,
      reason: 'Restaurants must not fetch Cave Shops settings',
    );
    return result;
  }, () => client);
}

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

  group('Restaurants resolves System appearance locally', () {
    test(
      'a fresh device stays Dark without a Cloud account or a cached key',
      () async {
        final prefs = await _database();
        final theme = await _withoutLegacyRequests(
          () => CloudSyncService().fetchPlatformDefaultDarkTheme(),
        );
        expect(theme, 'dark');
        expect(await prefs.getString('platform_default_dark'), isNull);
      },
    );

    test(
      'an unrecognized stored value means Dark without rewriting it',
      () async {
        final prefs = await _database();
        await prefs.setString('platform_default_dark', 'legacy-unknown');
        expect(
          await _withoutLegacyRequests(
            () => CloudSyncService().fetchPlatformDefaultDarkTheme(),
          ),
          'dark',
        );
        expect(
          await prefs.getString('platform_default_dark'),
          'legacy-unknown',
        );
      },
    );

    test(
      'retained Black is available without looking up a legacy shop',
      () async {
        final prefs = await _database();
        await prefs.setString('cloud_sync_shop_id', 'retained-shop');
        await PlatformTheme.save(prefs, 'black');
        expect(
          await _withoutLegacyRequests(
            () => CloudSyncService().fetchPlatformDefaultDarkTheme(),
          ),
          'black',
        );
        expect(await PlatformTheme.load(prefs), 'black');
        expect(await prefs.getString('cloud_sync_shop_id'), 'retained-shop');
      },
    );
  });

  group('what System means', () {
    ProviderContainer container({
      ThemeMode mode = ThemeMode.system,
      bool explicitBlack = false,
      bool platformBlack = false,
    }) {
      final c = ProviderContainer(
        overrides: [
          themeModeProvider.overrideWith((_) => mode),
          themeBlackProvider.overrideWith((_) => explicitBlack),
          platformDarkIsBlackProvider.overrideWith((_) => platformBlack),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('System follows the platform default', () {
      expect(
        container(platformBlack: true).read(darkSlotIsBlackProvider),
        isTrue,
      );
      expect(
        container(platformBlack: false).read(darkSlotIsBlackProvider),
        isFalse,
      );
    });

    test('an explicit Dark or Light ignores the platform default', () {
      expect(
        container(
          mode: ThemeMode.dark,
          platformBlack: true,
        ).read(darkSlotIsBlackProvider),
        isFalse,
      );
      expect(
        container(
          mode: ThemeMode.light,
          platformBlack: true,
        ).read(darkSlotIsBlackProvider),
        isFalse,
      );
    });

    test('an explicit Black is Black whatever the platform default is', () {
      expect(
        container(
          mode: ThemeMode.dark,
          explicitBlack: true,
          platformBlack: false,
        ).read(darkSlotIsBlackProvider),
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

  test(
    'the root refresh provider reads once and applies this device’s cached Black',
    () async {
      final prefs = await _database();
      await PlatformTheme.save(prefs, 'black');
      final service = _CountingThemeService();
      final c = ProviderContainer(
        overrides: [
          cloudSyncServiceProvider.overrideWithValue(service),
          themeModeProvider.overrideWith((_) => ThemeMode.system),
        ],
      );
      addTearDown(c.dispose);
      expect(c.read(platformDarkIsBlackProvider), isFalse);
      await _withoutLegacyRequests(() async {
        await c.read(platformDarkThemeRefreshProvider.future);
        await c.read(platformDarkThemeRefreshProvider.future);
      });
      expect(service.reads, 1);
      expect(c.read(platformDarkIsBlackProvider), isTrue);
      expect(c.read(darkSlotIsBlackProvider), isTrue);
      expect(await PlatformTheme.load(prefs), 'black');
    },
  );

  testWidgets('a dark device on System gets the platform default theme', (
    tester,
  ) async {
    Future<Color> pageColor({
      required bool deviceDark,
      required bool platformBlack,
    }) async {
      tester.platformDispatcher.platformBrightnessTestValue =
          deviceDark ? Brightness.dark : Brightness.light;
      final c = ProviderContainer(
        overrides: [
          themeModeProvider.overrideWith((_) => ThemeMode.system),
          platformDarkIsBlackProvider.overrideWith((_) => platformBlack),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: Consumer(
            builder:
                (context, ref, _) => MaterialApp(
                  theme: PosTheme.light(),
                  darkTheme:
                      ref.watch(darkSlotIsBlackProvider)
                          ? PosTheme.black()
                          : PosTheme.dark(),
                  themeMode: ref.watch(themeModeProvider),
                  home: const Scaffold(body: SizedBox()),
                ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      return Theme.of(
        tester.element(find.byType(Scaffold)),
      ).scaffoldBackgroundColor;
    }

    addTearDown(tester.platformDispatcher.clearAllTestValues);
    expect(
      await pageColor(deviceDark: true, platformBlack: true),
      CaveTokens.charcoal,
    );
    expect(
      await pageColor(deviceDark: true, platformBlack: false),
      CaveTokens.gray900,
    );
    expect(
      await pageColor(deviceDark: false, platformBlack: true),
      CaveTokens.gray50,
    );
  });
}
