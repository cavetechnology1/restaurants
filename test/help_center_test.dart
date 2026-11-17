// Bundled help remains readable offline. Retired Shops refresh must not
// replace local content or require a sibling repository.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/help/help_center_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/help_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late PathProviderPlatform oldPaths;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_help_');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
    PathProviderPlatform.instance = oldPaths;
  });

  test(
    'the packaged articles load offline without a sibling repository',
    () async {
      var calls = 0;
      final articles =
          await HelpService(
            client: MockClient((_) async {
              calls++;
              throw const SocketException('offline');
            }),
          ).local();
      final packaged =
          jsonDecode(
                File(
                  'assets/help/restaurants-help-articles.json',
                ).readAsStringSync(),
              )
              as List;
      expect(articles.length, packaged.length);
      expect(articles, isNotEmpty);
      expect(calls, 0);
      expect(
        articles.map((a) => a.slug),
        containsAll([
          'local-setup',
          'local-sales',
          'local-kitchen',
          'local-backups',
        ]),
      );
      final groups = groupHelpArticles(articles);
      expect(groups.first.key, 'getting-started');
      expect(groups.map((g) => g.key).toList(), [
        for (final c in helpCategoryOrder)
          if (groups.any((g) => g.key == c)) c,
      ]);
      final first = groups.first.value;
      expect(
        first.map((a) => a.order).toList(),
        [...first.map((a) => a.order)]..sort(),
      );
    },
  );

  test('search in English and Arabic', () {
    const a = HelpArticle(
      slug: 'expenses',
      category: 'orders-payments',
      order: 1,
      title: 'Expenses and net profit',
      titleAr: 'المصاريف وصافي الربح',
      steps: [HelpStep(text: 'Repeat every month', textAr: 'تكرار كل شهر')],
    );
    expect(helpArticleMatches(a, ''), isTrue);
    expect(helpArticleMatches(a, 'net PROFIT'), isTrue);
    expect(helpArticleMatches(a, 'repeat month'), isTrue);
    expect(helpArticleMatches(a, 'المصاريف'), isTrue);
    expect(helpArticleMatches(a, 'kitchen'), isFalse);
  });

  test(
    'retired refresh and valid foreign cache never replace product help or overwrite saved bytes',
    () async {
      final prefs = PreferencesService();
      final saved = jsonEncode([
        const HelpArticle(
          slug: 'owned-local',
          category: 'general',
          order: 1,
          title: 'Local guide',
          titleAr: 'دليل محلي',
          steps: [HelpStep(text: 'Saved step', textAr: 'خطوة محفوظة')],
        ).toMap(),
      ]);
      await prefs.setString('help_articles_cache', saved);
      final before = await AppDatabase.instance.db.query('app_settings');
      var requests = 0;
      final service = HelpService(
        client: MockClient((_) async {
          requests++;
          return http.Response('[]', 200);
        }),
      );
      expect(await service.refresh(), isNull);
      expect(requests, 0);
      expect(await AppDatabase.instance.db.query('app_settings'), before);
      final guides = await service.local();
      expect(guides.map((a) => a.slug), isNot(contains('owned-local')));
      expect(guides.map((a) => a.slug), contains('local-setup'));
      expect(
        guides.every(
          (a) =>
              a.titleAr.isNotEmpty &&
              a.steps.every((step) => step.textAr.isNotEmpty),
        ),
        true,
      );
      expect(await prefs.getString('help_articles_cache'), saved);
    },
  );
  test(
    'malformed retained cache falls back to packaged help without mutation or HTTP',
    () async {
      final prefs = PreferencesService();
      await prefs.setString('help_articles_cache', 'not-json');
      var calls = 0;
      final articles =
          await HelpService(
            client: MockClient((_) async {
              calls++;
              throw const SocketException('offline');
            }),
          ).local();
      expect(articles, isNotEmpty);
      expect(articles.map((a) => a.slug), contains('local-backups'));
      expect(await prefs.getString('help_articles_cache'), 'not-json');
      expect(calls, 0);
    },
  );
  for (final locale in ['en', 'ar']) {
    testWidgets(
      'reachable Help route searches and opens local guides offline ($locale)',
      (tester) async {
        final old = HttpOverrides.current;
        final denied = _NoNetwork();
        HttpOverrides.global = denied;
        final legacy = jsonEncode([
          {
            'slug': 'create-your-shop',
            'title': 'Foreign Shops guide',
            'category': 'getting-started',
            'steps': [
              {
                'text': 'Register at shops.cave.technology',
                'imageUrl': 'https://example.test/tracker.png',
              },
            ],
          },
        ]);
        await tester.runAsync(
          () => PreferencesService().setString('help_articles_cache', legacy),
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.binding.setSurfaceSize(null);
          HttpOverrides.global = old;
          expect(denied.calls, 0);
        });
        await tester.binding.setSurfaceSize(const Size(1000, 800));
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              locale: Locale(locale),
              supportedLocales: supportedLocales,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                ...GlobalMaterialLocalizations.delegates,
              ],
              home: Scaffold(
                body: WorkspaceScope(
                  navigate: (_) {},
                  child: buildRoutePage(
                    const RouteSettings(name: Routes.featuresGuide),
                  ),
                ),
              ),
            ),
          ),
        );
        for (
          var i = 0;
          i < 100 && find.byType(ListTile).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        final t = AppLocalizations.of(
          tester.element(find.byType(HelpCenterScreen)),
        );
        expect(find.text('Foreign Shops guide'), findsNothing);
        expect(find.text(t.tr('helpCenterOnline')), findsNothing);
        expect(find.byType(ListTile), findsNWidgets(4));
        expect(
          find.text(t.tr('helpCategory_getting-started').toUpperCase()),
          findsOneWidget,
        );
        final title =
            locale == 'en'
                ? 'Back up and recover restaurant records'
                : 'نسخ سجلات المطعم واستعادتها';
        await tester.enterText(
          find.byType(TextField),
          locale == 'en' ? 'recover restaurant' : 'نسخ سجلات',
        );
        await tester.pumpAndSettle();
        expect(find.byType(ListTile), findsOneWidget);
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text(t.tr('helpCenterOpenOnline')), findsNothing);
        expect(find.byType(Image), findsNothing);
        expect(
          find.textContaining(
            locale == 'en' ? 'Older unmarked files' : 'الملفات القديمة',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text(t.tr('close')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        await tester.enterText(
          find.byType(TextField),
          'no matching synthetic phrase',
        );
        await tester.pumpAndSettle();
        expect(find.text(t.tr('helpCenterNothing')), findsOneWidget);
        expect(
          await tester.runAsync(
            () => PreferencesService().getString('help_articles_cache'),
          ),
          legacy,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw const SocketException('synthetic offline');
  }
}
