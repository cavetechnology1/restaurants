import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/core/services/register_identity.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/connectivity_service.dart';

/// Makes cloud sync behave like an always-on app instead of something that
/// only happens when a cashier remembers to click "Retry"/"Full Sync" in
/// Settings. Two cadences:
///  - a cheap **push sweep** (every [pushInterval]) that just re-pushes
///    whatever's sitting `sync_status = 'pending'` locally - normally an
///    empty or tiny set, so this is cheap even run often.
///  - a pricier **pull sweep** (every [pullInterval]) that runs the same
///    full pull+push pass the manual "Full Sync" button already does
///    ([CloudSyncService.fullSync]).
/// Also listens for connectivity coming back and immediately runs a push
/// sweep instead of waiting for the next tick - this is the actual
/// "recovers on its own" behavior, not just periodic polling.
///
/// A shop that's never linked to the cloud (`isSyncEnabled() == false`)
/// sees zero behavior change: every tick bails out immediately after that
/// one cheap local check, so nothing here ever touches the network for an
/// offline-only shop.
class SyncScheduler {
  SyncScheduler(this._cloudSync);
  static final _instances = <SyncScheduler>{};
  static bool _paused = false;
  Completer<void>? _pushDone, _pullDone;
  static Future<T> withPaused<T>(Future<T> Function() action) async {
    if (_paused) throw StateError('SYNC_MAINTENANCE_BUSY');
    _paused = true;
    try {
      await Future.wait([
        for (final scheduler in _instances) ...[
          if (scheduler._pushDone != null) scheduler._pushDone!.future,
          if (scheduler._pullDone != null) scheduler._pullDone!.future,
        ],
      ]).timeout(const Duration(seconds: 30));
      return await action();
    } finally {
      _paused = false;
    }
  }

  final CloudSyncService _cloudSync;

  static const pushInterval = Duration(seconds: 25);
  static const pullInterval = Duration(minutes: 4);

  Timer? _pushTimer;
  Timer? _pullTimer;
  StreamSubscription<bool>? _connectivitySub;
  bool _pushInFlight = false;
  bool _pullInFlight = false;
  bool _started = false;

  void start() {
    if (!PosProductBoundary.legacyShopsEnabled) return;
    if (_started) return;
    _started = true;
    _instances.add(this);

    // The sweeps skip while offline, so the connection check has to run
    // from launch - not only once some screen happens to watch it.
    ConnectivityService.instance.start();
    _pushTimer = Timer.periodic(pushInterval, (_) => runPushSweep());
    _pullTimer = Timer.periodic(pullInterval, (_) => runPullSweep());

    // Recover the moment the network comes back, rather than waiting up to
    // pushInterval for the next tick.
    _connectivitySub = ConnectivityService.instance.onStatusChanged.listen((
      online,
    ) {
      if (online) runPushSweep();
    });
  }

  void dispose() {
    _pushTimer?.cancel();
    _pullTimer?.cancel();
    _connectivitySub?.cancel();
    _started = false;
    _instances.remove(this);
  }

  Future<void> runPushSweep() async {
    if (!PosProductBoundary.legacyShopsEnabled) return;
    if (_paused ||
        _pushInFlight ||
        _pullInFlight ||
        CloudSyncService.fullSyncRunning) {
      return;
    }
    _pushInFlight = true;
    _pushDone = Completer<void>();
    try {
      if (!ConnectivityService.instance.lastKnownOnline) return;
      if (!await _cloudSync.isSyncEnabled()) return;
      if (_paused) return;

      await _cloudSync.retryPendingOrders();
      await _cloudSync.pushPendingShopSettings();
      await _cloudSync.retryPendingDuePayments();
      await _cloudSync.pushAllLocalProductEdits();
      await _cloudSync.pushAllLocalCustomerEdits();
      await _cloudSync.pushAllLocalCategoryEdits();
      await _cloudSync.pushAllLocalBrandEdits();
      await _cloudSync.pushAllLocalCurrencyEdits();
      await _cloudSync.pushAllLocalExpenseEdits();
      await _cloudSync.pushAllLocalPurchases();
      await _cloudSync.syncOrdersFromCloud();
      await _cloudSync.syncSaleReturns();
      await _cloudSync.syncProductsFromCloud();
      // Tell the cloud this till just synced (the owner sees it on the web).
      await _reportTill();
    } catch (e) {
      debugPrint('[SyncScheduler] push sweep error: $e');
    } finally {
      _pushInFlight = false;
      _pushDone?.complete();
      _pushDone = null;
    }
  }

  Future<void> _reportTill() async {
    final branch = await ThisBranch.load();
    final register = await RegisterIdentity.loadOrCreate();
    final info = await PackageInfo.fromPlatform();
    await _cloudSync.reportTillSync(
      tillId: register.id,
      name: register.name,
      branchId: branch?.id,
      branchName: branch?.localizedName(arabic: false),
      pendingCount: await _cloudSync.getTotalPendingCount(),
      appVersion: '${info.version}+${info.buildNumber}',
    );
  }

  Future<void> runPullSweep() async {
    if (!PosProductBoundary.legacyShopsEnabled) return;
    if (_paused ||
        _pullInFlight ||
        _pushInFlight ||
        CloudSyncService.fullSyncRunning) {
      return;
    }
    _pullInFlight = true;
    _pullDone = Completer<void>();
    try {
      if (!ConnectivityService.instance.lastKnownOnline) return;
      if (!await _cloudSync.isSyncEnabled()) return;
      if (_paused) return;

      await _cloudSync.fullSync();
    } catch (e) {
      debugPrint('[SyncScheduler] pull sweep error: $e');
    } finally {
      _pullInFlight = false;
      _pullDone?.complete();
      _pullDone = null;
    }
  }
}
