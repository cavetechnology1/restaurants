import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';

/// One step of a help article, with its picture when it has one.
class HelpStep {
  const HelpStep({
    required this.text,
    this.textAr = '',
    this.imageUrl,
    this.imageUrlAr,
  });
  final String text;
  final String textAr;
  final String? imageUrl;
  final String? imageUrlAr;

  String textIn(String lang) =>
      lang == 'ar' && textAr.isNotEmpty ? textAr : text;
  String? imageIn(String lang) =>
      lang == 'ar' && (imageUrlAr ?? '').isNotEmpty ? imageUrlAr : imageUrl;

  Map<String, dynamic> toMap() => {
    'text': text,
    'textAr': textAr,
    if (imageUrl != null) 'imageUrl': imageUrl,
    if (imageUrlAr != null) 'imageUrlAr': imageUrlAr,
  };

  factory HelpStep.fromMap(Map<String, dynamic> m) => HelpStep(
    text: m['text'] as String? ?? '',
    textAr: m['textAr'] as String? ?? '',
    imageUrl:
        (m['imageUrl'] as String?)?.trim().isEmpty == true
            ? null
            : m['imageUrl'] as String?,
    imageUrlAr:
        (m['imageUrlAr'] as String?)?.trim().isEmpty == true
            ? null
            : m['imageUrlAr'] as String?,
  );
}

/// A help centre article - the same ones the web and phone show
/// (docs/help-articles.json, helpArticles in the cloud).
class HelpArticle {
  const HelpArticle({
    required this.slug,
    required this.category,
    required this.order,
    required this.title,
    this.titleAr = '',
    this.summary = '',
    this.summaryAr = '',
    this.steps = const [],
  });
  final String slug;
  final String category;
  final int order;
  final String title;
  final String titleAr;
  final String summary;
  final String summaryAr;
  final List<HelpStep> steps;

  String titleIn(String lang) =>
      lang == 'ar' && titleAr.isNotEmpty ? titleAr : title;
  String summaryIn(String lang) =>
      lang == 'ar' && summaryAr.isNotEmpty ? summaryAr : summary;

  Map<String, dynamic> toMap() => {
    'slug': slug,
    'category': category,
    'order': order,
    'title': title,
    'titleAr': titleAr,
    'summary': summary,
    'summaryAr': summaryAr,
    'steps': [for (final s in steps) s.toMap()],
  };

  factory HelpArticle.fromMap(Map<String, dynamic> m) => HelpArticle(
    slug: m['slug'] as String? ?? '',
    category: m['category'] as String? ?? 'general',
    order: (m['order'] as num?)?.toInt() ?? 999,
    title: m['title'] as String? ?? '',
    titleAr: m['titleAr'] as String? ?? '',
    summary: m['summary'] as String? ?? '',
    summaryAr: m['summaryAr'] as String? ?? '',
    steps: [
      for (final s in (m['steps'] as List? ?? const []))
        HelpStep.fromMap(Map<String, dynamic>.from(s as Map)),
    ],
  );
}

/// Same category order as the web's help centre.
const helpCategoryOrder = [
  'getting-started',
  'online-shop',
  'orders-payments',
  'subscription',
  'desktop-pos',
  'account',
  'general',
];

/// The help centre's articles, by category in the web's order, then by
/// their own order (pure, for tests).
List<MapEntry<String, List<HelpArticle>>> groupHelpArticles(
  Iterable<HelpArticle> articles,
) {
  final byCategory = <String, List<HelpArticle>>{};
  for (final a in articles) {
    if (a.slug.isEmpty || a.title.isEmpty) continue;
    (byCategory[a.category] ??= []).add(a);
  }
  int rank(String c) {
    final i = helpCategoryOrder.indexOf(c);
    return i < 0 ? helpCategoryOrder.length : i;
  }

  final keys =
      byCategory.keys.toList()..sort((a, b) => rank(a).compareTo(rank(b)));
  return [
    for (final k in keys)
      MapEntry(k, byCategory[k]!..sort((a, b) => a.order.compareTo(b.order))),
  ];
}

/// Whether [a] matches what was typed in [query] (title, summary or
/// steps, in either language).
bool helpArticleMatches(HelpArticle a, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  final text =
      [
        a.title,
        a.titleAr,
        a.summary,
        a.summaryAr,
        for (final s in a.steps) ...[s.text, s.textAr],
      ].join(' ').toLowerCase();
  return q.split(RegExp(r'\s+')).every(text.contains);
}

/// The help centre on this computer: the copy that ships with the app
/// works offline from day one; when online, the live articles (with any
/// edits made in Admin > Help Articles) replace it and are kept for next
/// time.
class HelpService {
  HelpService({PreferencesService? prefs, http.Client? client})
    : _prefs = prefs ?? PreferencesService(),
      _client = client ?? http.Client();

  final PreferencesService _prefs;
  final http.Client _client;

  static const _cacheKey = 'help_articles_cache';
  static const _asset = 'assets/help/help-articles.json';
  static const _queryUrl =
      'https://disabled.invalid)/documents:runQuery';

  /// The articles kept on this computer (last online copy, else the one
  /// that ships with the app).
  Future<List<HelpArticle>> local() async {
    try {
      final cached = await _prefs.getString(_cacheKey);
      if (cached != null && cached.isNotEmpty) return _decode(cached);
    } catch (_) {}
    try {
      return _decode(await rootBundle.loadString(_asset));
    } catch (_) {
      return const [];
    }
  }

  /// The live articles, saved for offline use. Null when offline.
  Future<List<HelpArticle>?> refresh() async {
    if (!PosProductBoundary.legacyShopsEnabled) return null;
    try {
      final res = await _client
          .post(
            ApiRoute.route(Uri.parse(_queryUrl)),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'structuredQuery': {
                'from': [
                  {'collectionId': 'helpArticles'},
                ],
                'where': {
                  'fieldFilter': {
                    'field': {'fieldPath': 'isPublished'},
                    'op': 'EQUAL',
                    'value': {'booleanValue': true},
                  },
                },
              },
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final maps = [
        for (final e in jsonDecode(res.body) as List)
          if ((e as Map)['document'] != null)
            decodeFirestoreFields(
              (e['document'] as Map)['fields'] as Map<String, dynamic>?,
            ),
      ];
      if (maps.isEmpty) return null;
      final articles = [for (final m in maps) HelpArticle.fromMap(m)];
      await _prefs.setString(
        _cacheKey,
        jsonEncode([for (final a in articles) a.toMap()]),
      );
      return articles;
    } catch (_) {
      return null;
    }
  }

  static List<HelpArticle> _decode(String raw) => [
    for (final m in jsonDecode(raw) as List)
      HelpArticle.fromMap(Map<String, dynamic>.from(m as Map)),
  ];
}
