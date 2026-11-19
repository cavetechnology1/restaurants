import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/l10n/translations_ar.dart';
import 'package:cave_restaurants/core/l10n/translations_en.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/features/settings/widgets/appearance_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// WCAG 2 contrast; [fg] may be translucent and is composited over [bg].
double _ratio(Color fg, Color bg) {
  final solid = Color.alphaBlend(fg, bg);
  final a = solid.computeLuminance(), b = bg.computeLuminance();
  final hi = a > b ? a : b, lo = a > b ? b : a;
  return (hi + 0.05) / (lo + 0.05);
}

class _Prefs implements PreferencesService {
  final Map<String, String> saved = {};

  @override
  Future<void> setString(String key, String value) async => saved[key] = value;

  @override
  Future<String?> getString(String key) async => saved[key];

  @override
  Future<bool?> getBool(String key) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Black theme', () {
    final black = PosTheme.black();
    final cs = black.colorScheme;

    test('is a dark theme on near-black charcoal, never pure black', () {
      expect(black.brightness, Brightness.dark);
      expect(black.scaffoldBackgroundColor, const Color(0xFF1D1D1B));
      expect(black.scaffoldBackgroundColor, isNot(const Color(0xFF000000)));
      expect(cs.surface, const Color(0xFF2B2B29));
      expect(cs.onSurface, Colors.white);
    });

    test('keeps brand teal for actions, with charcoal text on it', () {
      expect(cs.primary, CaveTokens.teal);
      expect(cs.onPrimary, CaveTokens.charcoal);
      expect(cs.onError, CaveTokens.charcoal);
    });

    test('Light stays paper and Dark uses the current Cave palette', () {
      expect(PosTheme.dark().scaffoldBackgroundColor, CaveDark.page);
      expect(PosTheme.dark().colorScheme.onPrimary, CaveDark.page);
      expect(PosTheme.light().scaffoldBackgroundColor, CaveTokens.gray50);
    });

    test("a shop's colour on Black stays on the black ground", () {
      final t = PosTheme.black(seedColor: const Color(0xFF805AD5));
      expect(t.scaffoldBackgroundColor, CaveTokens.charcoal);
      expect(t.colorScheme.surface, CaveTokens.blackRaised);
    });

    test('the tertiary colour stays visible on the dark grounds', () {
      for (final t in [PosTheme.dark(), PosTheme.black()]) {
        expect(_ratio(t.colorScheme.tertiary, t.colorScheme.surface), greaterThanOrEqualTo(4.5));
        expect(_ratio(t.colorScheme.onTertiary, t.colorScheme.tertiary), greaterThanOrEqualTo(4.5));
      }
      expect(PosTheme.light().colorScheme.tertiary, CaveTokens.navy);
    });

    test('warning banners (tertiary container) read in every theme', () {
      for (final t in [PosTheme.light(), PosTheme.dark(), PosTheme.black()]) {
        final cs = t.colorScheme;
        final bg = Color.alphaBlend(cs.tertiaryContainer, t.scaffoldBackgroundColor);
        expect(_ratio(cs.onTertiaryContainer, bg), greaterThanOrEqualTo(4.5), reason: '${t.brightness}');
      }
    });

    test('CaveTokens.on picks charcoal in Black and navy in Dark', () {
      expect(CaveTokens.on(CaveTokens.teal, black: true), CaveTokens.charcoal);
      expect(CaveTokens.on(CaveTokens.teal), CaveTokens.ink);
      expect(CaveTokens.on(CaveTokens.lagoon), Colors.white);
    });
  });

  group('contrast in every theme', () {
    final themes = {
      'light': PosTheme.light(),
      'dark': PosTheme.dark(),
      'black': PosTheme.black(),
    };
    for (final entry in themes.entries) {
      final cs = entry.value.colorScheme;
      final page = entry.value.scaffoldBackgroundColor;
      test('${entry.key}: text reads at 4.5:1 on the page and on cards', () {
        for (final ground in [page, cs.surface]) {
          expect(_ratio(cs.onSurface, ground), greaterThanOrEqualTo(4.5));
          expect(_ratio(cs.onSurfaceVariant, ground), greaterThanOrEqualTo(4.5));
        }
      });
      test('${entry.key}: control borders reach 3:1', () {
        expect(_ratio(cs.outline, cs.surface), greaterThanOrEqualTo(3));
      });
      test('${entry.key}: button text reads on the action and destructive fills', () {
        expect(_ratio(cs.onPrimary, cs.primary), greaterThanOrEqualTo(4.5));
        expect(_ratio(cs.onError, cs.error), greaterThanOrEqualTo(4.5));
      });
      test('${entry.key}: status text reads on its tint', () {
        final b = entry.value.brightness;
        for (final tone in [CaveTone.success(b), CaveTone.warning(b), CaveTone.error(b), CaveTone.info(b)]) {
          final bg = Color.alphaBlend(tone.bg, page);
          expect(_ratio(tone.fg, bg), greaterThanOrEqualTo(4.5));
        }
      });
      test('${entry.key}: chart series stay visible at 3:1', () {
        for (var i = 0; i < 4; i++) {
          final c = CaveChart.series(i, entry.value.brightness);
          expect(_ratio(c, page), greaterThanOrEqualTo(3), reason: 'series $i');
        }
      });
    }
  });

  test('the Black label exists in both languages', () {
    expect(translationsEn['blackMode'], 'Black Mode');
    expect(translationsAr['blackMode'], 'الوضع الأسود');
  });

  group('Appearance tab', () {
    Future<(ProviderContainer, _Prefs)> pump(WidgetTester tester, {bool black = false, ThemeMode mode = ThemeMode.light}) async {
      final prefs = _Prefs();
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(overrides: [
        preferencesServiceProvider.overrideWithValue(prefs),
        productImagesEnabledProvider.overrideWith((ref) async => true),
        posImageOnlyModeProvider.overrideWith((ref) async => false),
        showPremiumFeaturesProvider.overrideWith((ref) async => true),
        themeModeProvider.overrideWith((ref) => mode),
        themeBlackProvider.overrideWith((ref) => black),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: [AppLocalizations.delegate],
          supportedLocales: supportedLocales,
          home: Scaffold(body: AppearanceTab()),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      return (container, prefs);
    }

    testWidgets('offers Light, Dark, Black and System; Black is dark plus the flag', (tester) async {
      final (container, prefs) = await pump(tester);
      for (final label in ['Light Mode', 'Dark Mode', 'Black Mode', 'System Default']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      await tester.tap(find.text('Black Mode'));
      await tester.pump();
      expect(container.read(themeModeProvider), ThemeMode.dark);
      expect(container.read(themeBlackProvider), isTrue);
      expect(prefs.saved['theme_mode'], 'black');
    });

    testWidgets('only the chosen option is selected; Dark clears Black', (tester) async {
      final (container, prefs) = await pump(tester, black: true, mode: ThemeMode.dark);
      // The check mark sits on the Black row only.
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(
        find.descendant(
          of: find.ancestor(of: find.text('Black Mode'), matching: find.byType(Card)),
          matching: find.byIcon(Icons.check_circle),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Dark Mode'));
      await tester.pump();
      expect(container.read(themeBlackProvider), isFalse);
      expect(container.read(themeModeProvider), ThemeMode.dark);
      expect(prefs.saved['theme_mode'], 'dark');
      await tester.tap(find.text('System Default'));
      await tester.pump();
      expect(container.read(themeModeProvider), ThemeMode.system);
      expect(container.read(themeBlackProvider), isFalse);
      expect(prefs.saved['theme_mode'], 'system');
    });
  });
}
