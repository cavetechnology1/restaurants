import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'cloud_error.dart';

String cloudSyncFailureText(AppLocalizations t, Map<String, String> failures) =>
    failures.entries
        .map((entry) => '${t.tr(entry.key)}: ${cloudErrorText(t, entry.value)}')
        .join('\n');

String cloudSyncResultText(AppLocalizations t, CloudSyncResult result) {
  if (result.success) return t.tr('cloudSyncFullSyncDone');
  final parts = <String>[t.tr('syncIncompleteTitle')];
  if (result.failures.isNotEmpty) {
    parts.add(cloudSyncFailureText(t, result.failures));
  } else if (result.error != null) {
    parts.add(cloudErrorText(t, result.error));
  }
  if (result.pendingCount > 0) {
    parts.add(
      t
          .tr('cloudSyncPendingItems')
          .replaceAll('{count}', result.pendingCount.toString()),
    );
  }
  return parts.join('\n');
}
