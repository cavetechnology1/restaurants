import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/update_service.dart';
import 'package:url_launcher/url_launcher.dart';
import 'settings_shared.dart';

/// Checking for a newer version of the app (the App page's Updates tab).
class AppUpdatesSection extends ConsumerWidget {
  const AppUpdatesSection({super.key});

  Future<void> _checkForUpdates(BuildContext context, WidgetRef ref) async {
    final t = AppLocalizations.of(context);

    showDialog(
      context: context,
      barrierDismissible: false,
      builder:
          (ctx) => AlertDialog(
            content: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 12),
                Text(t.tr('checkingForUpdates')),
              ],
            ),
          ),
    );

    final result = await ref.read(updateServiceProvider).checkForUpdates();
    if (context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    if (!context.mounted) return;

    final title = switch (result.status) {
      UpdateCheckStatus.upToDate => t.tr('appUpToDate'),
      UpdateCheckStatus.updateAvailable => t.tr('updateAvailable'),
      UpdateCheckStatus.updateRequired => t.tr('updateRequired'),
      UpdateCheckStatus.error => t.tr('updateCheckFailed'),
      UpdateCheckStatus.unavailable => t.tr('appUpdatesUnavailable'),
    };

    final details = <String>[
      '${t.tr('currentVersion')}: ${result.currentVersion}',
      if ((result.latestVersion ?? '').isNotEmpty)
        '${t.tr('latestVersion')}: ${result.latestVersion}',
      if ((result.releaseNotes ?? '').isNotEmpty) '',
      if ((result.releaseNotes ?? '').isNotEmpty)
        '${t.tr('releaseNotes')}:\n${result.releaseNotes}',
      if ((result.errorMessage ?? '').isNotEmpty) '',
      if ((result.errorMessage ?? '').isNotEmpty)
        '${t.tr('details')}: ${result.errorMessage}',
    ].join('\n');

    await showDialog(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(title),
            content: SizedBox(width: 420, child: Text(details)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.tr('close')),
              ),
              if (result.hasUpdate && (result.downloadUrl ?? '').isNotEmpty)
                FilledButton.icon(
                  onPressed: () async {
                    final uri = Uri.parse(result.downloadUrl!);
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                  icon: const Icon(Icons.system_update_alt),
                  label: Text(t.tr('downloadUpdate')),
                ),
            ],
          ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final isConfigured = ref.watch(updateServiceProvider).isConfigured;
    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: SettingsSectionCard(
            title: t.tr('appUpdates'),
            subtitle: t.tr(
              isConfigured ? 'appUpdatesDesc' : 'appUpdatesUnavailableDesc',
            ),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed:
                    isConfigured ? () => _checkForUpdates(context, ref) : null,
                icon: const Icon(Icons.system_update_alt),
                label: Text(
                  t.tr(
                    isConfigured ? 'checkForUpdates' : 'appUpdatesUnavailable',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
