import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/core/services/connectivity_service.dart';

/// Opportunistic, silent upkeep for a computer linked to a shop: confirms
/// the date against the server and refreshes the shop's license (a plan
/// bought or renewed on mobile or web shows up here) - only when the
/// internet happens to be there. Being offline is normal and never an
/// error, and a computer with no linked shop (free tier) is never contacted.
class LicenseMaintenance {
  LicenseMaintenance({TrustedClock? clock, CloudSyncService? cloud})
    : _clock = clock ?? TrustedClock.instance,
      _cloud = cloud ?? CloudSyncService();

  static const interval = Duration(hours: 6);

  final TrustedClock _clock;
  final CloudSyncService _cloud;
  Timer? _timer;
  Timer? _initial;
  Timer? _clockRetry;
  StreamSubscription<bool>? _connectivitySub;
  bool _running = false;

  void start() {
    if (!PosProductBoundary.legacyShopsEnabled) return;
    if (_timer != null) return;
    _initial = Timer(const Duration(seconds: 20), () => unawaited(run()));
    _timer = Timer.periodic(interval, (_) => unawaited(run()));
    _clockRetry = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_clock.lastHealth.rollbackDetected &&
          ConnectivityService.instance.lastKnownOnline) {
        unawaited(run());
      }
    });
    _connectivitySub = ConnectivityService.instance.onStatusChanged.listen((
      online,
    ) {
      if (online) unawaited(run());
    });
  }

  void stop() {
    _timer?.cancel();
    _initial?.cancel();
    _timer = null;
    _clockRetry?.cancel();
    _connectivitySub?.cancel();
  }

  /// Returns true if the license was refreshed from the server.
  Future<bool> run() async {
    if (!PosProductBoundary.legacyShopsEnabled) return false;
    if (_running) return false;
    _running = true;
    try {
      final email = await _cloud.getLinkedEmail();
      if (email == null || email.isEmpty) return false;
      if (await _cloud.getLinkedShopId() == null) return false;
      final reachable = await _clock.verifyOnline();
      if (!reachable) return false;
      await _cloud.refreshRegistration();
      return await _cloud.refreshShopLicense();
    } catch (e) {
      debugPrint('[LicenseMaintenance] $e');
      return false;
    } finally {
      _running = false;
    }
  }
}
