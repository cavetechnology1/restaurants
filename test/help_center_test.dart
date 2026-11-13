// The Help center: the same articles as the web (the copy that ships with
// the app, docs/help-articles.json), in the web's category order, search
// in both languages, and the live articles saved for offline use.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_help_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  test(
    'offline: the articles that ship with the app, same as the web',
    () async {
      final articles =
          await HelpService(
            client: MockClient((_) async => http.Response('', 500)),
          ).local();
      final web =
          jsonDecode(
                File(
                  '../shops.cave.technology/docs/help-articles.json',
                ).readAsStringSync(),
              )
              as List;
      expect(articles.length, web.length);
      expect(
        articles.map((a) => a.slug),
        containsAll(['staff-roles', 'website-builder', 'daily-summary']),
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
    skip:
        File('../shops.cave.technology/docs/help-articles.json').existsSync()
            ? false
            : 'needs the sibling shops.cave.technology repo',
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
    'online: the live articles replace the copy and stay for offline',
    () async {
      String? sentQuery;
      final client = MockClient((req) async {
        sentQuery = req.body;
        return http.Response(
          jsonEncode([
            {
              'document': {
                'name':
                    'projects/x/databases/(default)/documents/helpArticles/new-one',
                'fields': {
                  'slug': {'stringValue': 'new-one'},
                  'category': {'stringValue': 'account'},
                  'order': {'integerValue': '1'},
                  'title': {'stringValue': 'Edited online'},
                  'isPublished': {'booleanValue': true},
                  'updatedAt': {'timestampValue': '2026-10-02T10:00:00Z'},
                  'steps': {
                    'arrayValue': {
                      'values': [
                        {
                          'mapValue': {
                            'fields': {
                              'text': {'stringValue': 'Step one'},
                              'imageUrl': {'stringValue': 'https://x/a.jpg'},
                            },
                          },
                        },
                      ],
                    },
                  },
                },
              },
            },
          ]),
          200,
        );
      });
      final live = await HelpService(client: client).refresh();
      expect(live!.single.title, 'Edited online');
      expect(live.single.steps.single.imageIn('ar'), 'https://x/a.jpg');
      expect(sentQuery, contains('isPublished'));
      // Next time (offline), the saved live copy is used.
      final offline =
          await HelpService(
            client: MockClient(
              (_) async => throw const SocketException('offline'),
            ),
          ).local();
      expect(offline.single.slug, 'new-one');
      expect(
        await HelpService(
          client: MockClient(
            (_) async => throw const SocketException('offline'),
          ),
        ).refresh(),
        isNull,
      );
    },
  );
}
