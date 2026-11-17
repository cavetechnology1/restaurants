import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/help_service.dart';
import 'package:cave_restaurants/core/services/support_contact.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/responsive_page_header.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Product-specific local guides. Neither legacy caches nor remote help
/// refreshes are needed to navigate, search, or read them.
class HelpCenterScreen extends ConsumerStatefulWidget {
  const HelpCenterScreen({super.key});

  @override
  ConsumerState<HelpCenterScreen> createState() => _HelpCenterScreenState();
}

class _HelpCenterScreenState extends ConsumerState<HelpCenterScreen> {
  final _service = HelpService();
  final _search = TextEditingController();
  List<HelpArticle>? _articles;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final local = await _service.local();
    if (mounted) setState(() => _articles = local);
  }

  void _open(HelpArticle a, String lang) {
    showDialog<void>(
      context: context,
      builder: (c) => _ArticleDialog(article: a, lang: lang),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final lang = t.locale.languageCode;
    final theme = Theme.of(context);
    const support = SupportContact.defaults;
    final articles = _articles;
    final groups =
        articles == null
            ? null
            : groupHelpArticles(
              articles.where((a) => helpArticleMatches(a, _search.text)),
            );

    return AppShell(
      currentRoute: Routes.featuresGuide,
      body: Column(
        children: [
          ResponsivePageHeader(
            title: t.tr('helpCenterTitle'),
            actions: [
              // Cave's support (WhatsApp when set, else email).
              FilledButton.icon(
                onPressed:
                    () => launchUrl(
                      support.whatsappUri() ?? support.mailtoUri(),
                      mode: LaunchMode.externalApplication,
                    ),
                icon: const Icon(Icons.support_agent, size: 16),
                label: Text(t.tr('supportContactUs')),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.tr('helpCenterDescription')),
                const SizedBox(height: 12),
                TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: t.tr('helpCenterSearch'),
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon:
                        _search.text.isEmpty
                            ? null
                            : IconButton(
                              tooltip: t.tr('close'),
                              icon: const Icon(Icons.close),
                              onPressed: () => setState(_search.clear),
                            ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child:
                groups == null
                    ? const Center(child: CircularProgressIndicator())
                    : groups.isEmpty
                    ? CaveEmptyState(
                      icon: Icons.inbox_outlined,
                      title: t.tr('helpCenterNothing'),
                    )
                    : ListView(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                      children: [
                        for (final g in groups) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 12, bottom: 6),
                            child: Text(
                              t.tr('helpCategory_${g.key}').toUpperCase(),
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.6,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          for (final a in g.value)
                            Card(
                              child: ListTile(
                                title: Text(
                                  a.titleIn(lang),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle:
                                    a.summaryIn(lang).isEmpty
                                        ? null
                                        : Text(a.summaryIn(lang)),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () => _open(a, lang),
                              ),
                            ),
                        ],
                      ],
                    ),
          ),
        ],
      ),
    );
  }
}

class _ArticleDialog extends StatelessWidget {
  const _ArticleDialog({required this.article, required this.lang});
  final HelpArticle article;
  final String lang;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(article.titleIn(lang)),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (article.summaryIn(lang).isNotEmpty) ...[
                Text(
                  article.summaryIn(lang),
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
              ],
              for (var i = 0; i < article.steps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CircleAvatar(
                        radius: 14,
                        child: Text(
                          '${i + 1}',
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              article.steps[i].textIn(lang),
                              style: theme.textTheme.bodyLarge,
                            ),
                            if (article.steps[i].imageIn(lang) != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  // Pictures need the internet; offline
                                  // the step's text is enough.
                                  child: Image.network(
                                    ApiRoute.image(
                                      article.steps[i].imageIn(lang)!,
                                    ),
                                    fit: BoxFit.contain,
                                    errorBuilder:
                                        (_, __, ___) => const SizedBox.shrink(),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.tr('close')),
        ),
      ],
    );
  }
}
