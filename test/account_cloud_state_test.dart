import 'dart:ui' show Locale;
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/features/settings/account_cloud_state.dart';

SyncCardKind _kind({
  bool signedIn = true,
  bool shopLinked = true,
  bool posSync = true,
  bool syncOn = true,
  bool online = true,
  int pending = 0,
  DateTime? lastSync,
  bool neverSynced = false,
}) => computeSyncCardKind(
  signedIn: signedIn,
  shopLinked: shopLinked,
  posSyncEnabled: posSync,
  syncOn: syncOn,
  online: online,
  pendingCount: pending,
  lastSync: neverSynced ? null : (lastSync ?? DateTime(2026, 9, 27)),
);

void main() {
  group('computeSyncCardKind', () {
    test('failed downloads remain incomplete even with no pending uploads', () {
      expect(
        computeSyncCardKind(
          signedIn: true,
          shopLinked: true,
          posSyncEnabled: true,
          syncOn: true,
          online: true,
          pendingCount: 0,
          lastSync: DateTime(2026),
          syncIncomplete: true,
        ),
        SyncCardKind.incomplete,
      );
      expect(canSyncNow(SyncCardKind.incomplete), isTrue);
    });
    test('no account is offline mode, whatever else is true', () {
      expect(
        _kind(signedIn: false, online: false, pending: 9),
        SyncCardKind.offlineMode,
      );
    });

    test('signed in without a shop says so', () {
      expect(_kind(shopLinked: false), SyncCardKind.signedInNoShop);
    });

    test('a plan without POS sync outranks connectivity', () {
      expect(_kind(posSync: false, online: false), SyncCardKind.planLacksSync);
    });

    test('offline with a linked shop is noInternet', () {
      expect(_kind(online: false, pending: 3), SyncCardKind.noInternet);
    });

    test('sync switched off is never shown as synced', () {
      expect(_kind(syncOn: false), SyncCardKind.syncOff);
      expect(_kind(syncOn: false, online: false), SyncCardKind.syncOff);
    });

    test('never synced is not "synced", and offers the first sync', () {
      expect(_kind(neverSynced: true), SyncCardKind.neverSynced);
      expect(canSyncNow(SyncCardKind.neverSynced), isTrue);
      // Offline wins: nothing can sync anyway.
      expect(_kind(neverSynced: true, online: false), SyncCardKind.noInternet);
    });

    test('online with waiting changes is uploading, otherwise synced', () {
      expect(_kind(pending: 2), SyncCardKind.uploading);
      expect(_kind(), SyncCardKind.synced);
    });

    test('Sync now is offered only when a sync can actually run', () {
      expect(canSyncNow(SyncCardKind.synced), isTrue);
      expect(canSyncNow(SyncCardKind.uploading), isTrue);
      for (final k in [
        SyncCardKind.offlineMode,
        SyncCardKind.signedInNoShop,
        SyncCardKind.planLacksSync,
        SyncCardKind.syncOff,
        SyncCardKind.noInternet,
      ]) {
        expect(canSyncNow(k), isFalse, reason: '$k');
      }
    });
  });

  group('latestSync / formatSyncAgo', () {
    test('requires a full pass rather than one successful entity', () {
      final newest = DateTime(2026, 9, 19, 12);
      final status = CloudSyncStatus(
        lastProductSync: DateTime(2026, 9, 18),
        lastOrderPush: newest,
        lastBrandSync: DateTime(2026, 9, 1),
      );
      expect(latestSync(status), isNull);
      expect(latestSync(CloudSyncStatus(lastFullSync: newest)), newest);
      expect(latestSync(const CloudSyncStatus()), isNull);
      expect(latestSync(null), isNull);
    });

    test('reads naturally at each scale', () async {
      final t = AppLocalizations(const Locale('en'));
      await t.load();
      final now = DateTime(2026, 9, 19, 12);
      expect(formatSyncAgo(t, null, now), 'not yet');
      expect(
        formatSyncAgo(t, now.subtract(const Duration(seconds: 20)), now),
        'just now',
      );
      expect(
        formatSyncAgo(t, now.subtract(const Duration(minutes: 7)), now),
        '7 min ago',
      );
      expect(
        formatSyncAgo(t, now.subtract(const Duration(hours: 3)), now),
        '3 h ago',
      );
      expect(
        formatSyncAgo(t, now.subtract(const Duration(days: 2)), now),
        '2 d ago',
      );
    });
  });
}
