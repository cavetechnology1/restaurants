import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import 'package:cave_restaurants/core/services/api_route.dart';

/// Real internet reachability, not just "a network interface is up."
///
/// `connectivity_plus` alone only reports whether this device is attached
/// to *some* network (e.g. Wi-Fi) - a shop's router can be connected with
/// no working internet behind it, which would still read as "online" from
/// that signal alone. This combines it with a lightweight connection probe
/// against the host every cloud sync call actually talks to, so
/// "online" here means "cloud sync can plausibly work," not just "there's
/// a Wi-Fi icon."
class ConnectivityService {
  ConnectivityService._();
  static final ConnectivityService instance = ConnectivityService._();

  /// Same host `CloudSyncService` talks to for every push/pull - reachability
  /// against it is a more honest signal than an arbitrary third party.
  static const _probeHost = 'disabled.invalid';
  static const _probeTimeout = Duration(seconds: 5);
  static const _pollInterval = Duration(seconds: 15);

  final _connectivity = Connectivity();
  final _controller = StreamController<bool>.broadcast();
  Timer? _pollTimer;
  StreamSubscription<List<ConnectivityResult>>? _interfaceSub;
  bool _lastKnown = false;
  bool _started = false;

  /// Emits `true`/`false` whenever real reachability changes. Does not
  /// replay the current value on listen - callers wanting the current
  /// state immediately should call [checkNow] first.
  Stream<bool> get onStatusChanged => _controller.stream;

  bool get lastKnownOnline => _lastKnown;

  /// Whether at least one probe has finished - before that,
  /// [lastKnownOnline] is only a placeholder.
  bool get hasChecked => _checked;
  bool _checked = false;

  /// Starts watching. Safe to call more than once - only the first call
  /// does anything.
  void start() {
    if (!PosProductBoundary.legacyShopsEnabled) return;
    if (_started) return;
    _started = true;

    // Re-probe on every interface change (Wi-Fi connect/disconnect etc.) -
    // catches the common case fast without waiting for the next poll tick.
    _interfaceSub = _connectivity.onConnectivityChanged.listen((results) {
      if (results.contains(ConnectivityResult.none) && results.length == 1) {
        _updateStatus(false);
      } else {
        checkNow();
      }
    });

    _pollTimer = Timer.periodic(_pollInterval, (_) => checkNow());
    checkNow();
  }

  void dispose() {
    _pollTimer?.cancel();
    _interfaceSub?.cancel();
    _controller.close();
    _started = false;
  }

  /// Probes reachability immediately and updates [lastKnownOnline] /
  /// [onStatusChanged]. Returns the fresh result.
  Future<bool> checkNow() async {
    if (!PosProductBoundary.legacyShopsEnabled) return false;
    // Google, or (where Google is blocked) Cave's proxy: either is "online".
    final online =
        await _connects(_probeHost) || await _connects(ApiRoute.proxyHost);
    // Online: make sure requests take the way that works here.
    if (online) await ApiRoute.checkIfDue();
    _checked = true;
    _updateStatus(online);
    return online;
  }

  /// A real connection, not a DNS lookup: the operating system answers
  /// lookups from its cache, which read as "online" with the cable out.
  Future<bool> _connects(String host) async {
    try {
      final socket = await Socket.connect(host, 443, timeout: _probeTimeout);
      socket.destroy();
      return true;
    } catch (e) {
      debugPrint('[Connectivity] probe $host failed: $e');
      return false;
    }
  }

  void _updateStatus(bool online) {
    if (online == _lastKnown) return;
    _lastKnown = online;
    if (!_controller.isClosed) _controller.add(online);
  }
}
