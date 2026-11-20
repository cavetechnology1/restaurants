import 'package:file_picker/file_picker.dart';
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

  Future<void> _verifyInstaller(
    BuildContext context,
    WidgetRef ref,
    UpdateCheckResult release,
  ) async {
    final t = AppLocalizations.of(context);
    final picked = await FilePicker.platform.pickFiles(allowMultiple: false);
    final path = picked?.files.single.path;
    if (path == null) return;
    final matches = await ref
        .read(updateServiceProvider)
        .verifyInstallerFile(path, release);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(
              t.tr(
                matches ? 'updateInstallerMatches' : 'updateInstallerMismatch',
              ),
            ),
            content: Text(
              t.tr(
                matches
                    ? 'updateInstallerMatchesDesc'
                    : 'updateInstallerMismatchDesc',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.tr('close')),
              ),
            ],
          ),
    );
  }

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
      '${t.tr('currentVersion')}: \u2066${result.currentVersion}\u2069',
      if (result.channel != null)
        '${t.tr('updateReleaseChannel')}: ${t.tr(result.channel == 'beta' ? 'updateChannelBeta' : 'updateChannelStable')}',
      if ((result.latestVersion ?? '').isNotEmpty)
        '${t.tr('latestVersion')}: \u2066${result.latestVersion}\u2069',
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
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(child: Text(details)),
            ),
            actions: [
              if (result.artifactSha256 != null && result.hasUpdate)
                TextButton.icon(
                  onPressed: () => _verifyInstaller(ctx, ref, result),
                  icon: const Icon(Icons.verified_outlined),
                  label: Text(t.tr('updateVerifyInstaller')),
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.tr('close')),
              ),
              if (result.hasUpdate && (result.downloadUrl ?? '').isNotEmpty)
                FilledButton.icon(
                  onPressed: () async {
                    final uri = Uri.parse(result.downloadUrl!);
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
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
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed:
                      isConfigured
                          ? () => _checkForUpdates(context, ref)
                          : null,
                  icon: const Icon(Icons.system_update_alt),
                  label: Text(
                    t.tr(
                      isConfigured
                          ? 'checkForUpdates'
                          : 'appUpdatesUnavailable',
                    ),
                  ),
                ),
                if (UpdateService.downloadsPage != null)
                  TextButton.icon(
                    onPressed:
                        () => launchUrl(
                          Uri.parse(UpdateService.downloadsPage!),
                          mode: LaunchMode.externalApplication,
                        ),
                    icon: const Icon(Icons.open_in_new),
                    label: Text(t.tr('updateDownloadsPage')),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
