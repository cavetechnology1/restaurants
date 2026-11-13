import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';

/// What the sync status card should say. Ordered by how fundamental the
/// problem is: no account beats no shop beats plan beats no internet.
enum SyncCardKind {
  offlineMode,
  signedInNoShop,
  planLacksSync,
  syncOff,
  noInternet,
  uploading,
  neverSynced,
  incomplete,
  synced,
}

/// "Synced" is only ever claimed when sync is on, the computer is online,
/// nothing is waiting and a sync has actually completed.
SyncCardKind computeSyncCardKind({
  required bool signedIn,
  required bool shopLinked,
  required bool posSyncEnabled,
  required bool syncOn,
  required bool online,
  required int pendingCount,
  required DateTime? lastSync,
  bool syncIncomplete = false,
}) {
  if (!signedIn) return SyncCardKind.offlineMode;
  if (!shopLinked) return SyncCardKind.signedInNoShop;
  if (!posSyncEnabled) return SyncCardKind.planLacksSync;
  if (!syncOn) return SyncCardKind.syncOff;
  if (!online) return SyncCardKind.noInternet;
  if (syncIncomplete) return SyncCardKind.incomplete;
  if (pendingCount > 0) return SyncCardKind.uploading;
  if (lastSync == null) return SyncCardKind.neverSynced;
  return SyncCardKind.synced;
}

/// "Sync now" only makes sense when a push/pull can actually happen.
bool canSyncNow(SyncCardKind kind) =>
    kind == SyncCardKind.incomplete ||
    kind == SyncCardKind.uploading ||
    kind == SyncCardKind.neverSynced ||
    kind == SyncCardKind.synced;

/// Only a completed full pass can establish that everything is synced.
DateTime? latestSync(CloudSyncStatus? status) => status?.lastFullSync;

String formatSyncAgo(AppLocalizations t, DateTime? when, DateTime now) {
  if (when == null) return t.tr('syncAgoNever');
  final diff = now.difference(when);
  if (diff.inMinutes < 1) return t.tr('syncAgoJustNow');
  if (diff.inMinutes < 60) {
    return t.tr('syncAgoMinutes').replaceAll('{n}', '${diff.inMinutes}');
  }
  if (diff.inHours < 24) {
    return t.tr('syncAgoHours').replaceAll('{n}', '${diff.inHours}');
  }
  return t.tr('syncAgoDays').replaceAll('{n}', '${diff.inDays}');
}
