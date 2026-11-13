import 'package:flutter/material.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'app_updates_section.dart';
import 'appearance_tab.dart';
import 'font_settings_tab.dart';
import 'language_tab.dart';

/// The tabs of the App page, in order.
abstract final class AppSettingsTabs {
  static const language = 'language';
  static const appearance = 'appearance';
  static const fonts = 'fonts';
  static const updates = 'updates';
  static const all = [language, appearance, fonts, updates];
}

/// Language, appearance, fonts and updates: the app's own settings, as tabs
/// of one page instead of four separate ones.
class AppSettingsPage extends StatelessWidget {
  const AppSettingsPage({super.key, this.initialTab});

  /// One of [AppSettingsTabs.all]; anything else opens the first.
  final String? initialTab;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final index = AppSettingsTabs.all.indexOf(initialTab ?? '');
    return DefaultTabController(
      length: AppSettingsTabs.all.length,
      initialIndex: index < 0 ? 0 : index,
      child: Column(
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                Tab(text: t.tr('language')),
                Tab(text: t.tr('appearance')),
                Tab(text: t.tr('fontSettings')),
                Tab(text: t.tr('settingsTabUpdates')),
              ],
            ),
          ),
          const Expanded(
            child: TabBarView(
              children: [
                LanguageTab(),
                AppearanceTab(),
                FontSettingsTab(),
                AppUpdatesSection(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
