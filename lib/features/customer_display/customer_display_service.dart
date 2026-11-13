import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart';
import 'package:screen_retriever/screen_retriever.dart';

import 'package:cave_restaurants/features/customer_display/customer_display_settings.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_window_app.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/lan/lan_display_server.dart';

/// A monitor attached to this computer.
class MonitorInfo {
  const MonitorInfo({
    required this.id,
    required this.name,
    required this.bounds,
    required this.primary,
  });

  final String id;
  final String name;

  /// Where the monitor is on the desktop (logical pixels).
  final Rect bounds;
  final bool primary;
}

/// What the customer display is doing, for the settings page.
enum DisplayStatus {
  /// Not switched on (or not part of the plan).
  off,

  /// Switched on, but there is no second monitor to put it on.
  noSecondMonitor,

  /// The window is being opened.
  opening,

  /// The window is showing on [CustomerDisplayService.monitorName].
  showing,

  /// Something went wrong; see [CustomerDisplayService.lastError].
  error,
}

/// Owns the customer display: its window on the second monitor, the optional
/// tablet display, and what they are showing. One per app.
///
/// The till calls [apply] when the settings or the plan change and [publish]
/// whenever the bill changes. Everything else (finding the monitor, putting
/// the window back after a cable is replugged, closing it on exit) is here.
class CustomerDisplayService {
  CustomerDisplayService._() : _monitorsOverride = null;
  static final CustomerDisplayService instance = CustomerDisplayService._();

  /// For tests.
  @visibleForTesting
  CustomerDisplayService.forTest({
    Future<List<MonitorInfo>> Function()? monitors,
  }) : _monitorsOverride = monitors;

  final Future<List<MonitorInfo>> Function()? _monitorsOverride;

  final status = ValueNotifier<DisplayStatus>(DisplayStatus.off);
  final lanStatus = ValueNotifier<LanDisplayStatus>(LanDisplayStatus.off);
  String? monitorName;
  String? lastError;

  // One channel per window: a channel has a single handler, and the preview
  // can be open next to the real display.
  static const _channel = WindowMethodChannel(
    '$customerDisplayChannelName/screen',
    mode: ChannelMode.unidirectional,
  );
  static const _previewChannel = WindowMethodChannel(
    '$customerDisplayChannelName/preview',
    mode: ChannelMode.unidirectional,
  );

  bool _active = false;
  CustomerDisplaySettings _settings = const CustomerDisplaySettings();
  DisplayConfig _config = const DisplayConfig();
  DisplaySnapshot _snapshot = DisplaySnapshot.idle;
  String? _lastSent;
  String? _windowId;
  bool _previewOpen = false;
  Timer? _watch;
  Timer? _previewWatch;
  Future<void> _queue = Future.value();
  LanDisplayServer? _lan;

  bool get supported =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  /// The monitors on this computer, the main one first.
  Future<List<MonitorInfo>> monitors() async {
    if (_monitorsOverride != null) return _monitorsOverride();
    if (!supported) return const [];
    try {
      final primary = await screenRetriever.getPrimaryDisplay();
      final all = await screenRetriever.getAllDisplays();
      final list = <MonitorInfo>[
        for (final d in all)
          MonitorInfo(
            id: d.id,
            name: (d.name == null || d.name!.trim().isEmpty) ? 'Display' : d.name!,
            bounds:
                (d.visiblePosition ?? Offset.zero) &
                (d.visibleSize ?? d.size),
            primary: d.id == primary.id,
          ),
      ];
      list.sort((a, b) => a.primary == b.primary ? 0 : (a.primary ? -1 : 1));
      return list;
    } catch (e) {
      debugPrint('[CustomerDisplay] monitors failed: $e');
      return const [];
    }
  }

  /// The monitor the display goes on: the chosen one, else the first that
  /// isn't the main monitor.
  MonitorInfo? pickMonitor(List<MonitorInfo> all, String? chosen) {
    if (chosen != null) {
      for (final m in all) {
        if (m.id == chosen) return m;
      }
    }
    for (final m in all) {
      if (!m.primary) return m;
    }
    return null;
  }

  /// Brings the display in line with [settings] and the plan. Safe to call as
  /// often as you like: only what changed is touched.
  Future<void> apply({
    required bool active,
    required CustomerDisplaySettings settings,
    required DisplayConfig config,
  }) {
    _queue = _queue.then((_) => _apply(active, settings, config)).catchError((
      Object e,
    ) {
      lastError = '$e';
      status.value = DisplayStatus.error;
    });
    return _queue;
  }

  Future<void> _apply(
    bool active,
    CustomerDisplaySettings settings,
    DisplayConfig config,
  ) async {
    final configChanged = config != _config;
    _active = active;
    _settings = settings;
    _config = config;

    // The tablet display.
    await _syncTablet();

    if (!active || !settings.enabled || !supported) {
      _stopWatching();
      await _closeWindow();
      status.value = DisplayStatus.off;
      return;
    }
    _startWatching();
    await _syncWindow(configChanged: configChanged);
  }

  Future<void> _syncTablet() async {
    final wanted = _active && _settings.tabletEnabled && _settings.tabletCode.isNotEmpty;
    if (!wanted) {
      await _lan?.stop();
      _lan = null;
      lanStatus.value = LanDisplayStatus.off;
      return;
    }
    final current = _lan;
    if (current != null &&
        current.port == _settings.tabletPort &&
        current.code == _settings.tabletCode) {
      current.setConfig(_config);
      return;
    }
    await current?.stop();
    final server = LanDisplayServer(
      port: _settings.tabletPort,
      code: _settings.tabletCode,
      status: lanStatus,
    );
    _lan = server;
    server.setConfig(_config);
    server.setSnapshot(_snapshot);
    await server.start();
  }

  Future<void> _syncWindow({bool configChanged = false}) async {
    final all = await monitors();
    final target = pickMonitor(all, _settings.monitorId);
    if (target == null) {
      // Unplugged (or never there): close it, and watch for the monitor.
      await _closeWindow();
      monitorName = null;
      status.value = DisplayStatus.noSecondMonitor;
      return;
    }
    if (_windowId != null && await _windowAlive()) {
      monitorName = target.name;
      status.value = DisplayStatus.showing;
      if (configChanged) await _send('config', _config.encode());
      return;
    }
    status.value = DisplayStatus.opening;
    try {
      final window = await WindowController.create(
        WindowConfiguration(
          hiddenAtLaunch: true,
          arguments:
              CustomerDisplayWindowArgs(
                preview: false,
                bounds: target.bounds,
                config: _config,
              ).encode(),
        ),
      );
      _windowId = window.windowId;
      await _waitUntilReady();
      await _send('snapshot', _snapshot.encode(), force: true);
      monitorName = target.name;
      lastError = null;
      status.value = DisplayStatus.showing;
    } catch (e) {
      lastError = '$e';
      status.value = DisplayStatus.error;
      _windowId = null;
    }
  }

  /// The window starts its own engine; wait until it answers.
  Future<void> _waitUntilReady() async {
    for (var i = 0; i < 40; i++) {
      try {
        final pong = await _channel.invokeMethod<String>('ping');
        if (pong == 'pong') return;
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    throw StateError('The customer display did not start');
  }

  Future<bool> _windowAlive() async {
    try {
      final id = _windowId;
      if (id == null) return false;
      final all = await WindowController.getAll();
      return all.any((w) => w.windowId == id);
    } catch (_) {
      return false;
    }
  }

  Future<void> _closeWindow() async {
    final id = _windowId;
    _windowId = null;
    _lastSent = null;
    if (id == null) return;
    try {
      await _channel.invokeMethod('close');
    } catch (_) {
      // Already gone.
    }
  }

  void _startWatching() {
    _watch ??= Timer.periodic(const Duration(seconds: 2), (_) {
      if (!_active || !_settings.enabled) return;
      _queue = _queue.then((_) => _syncWindow()).catchError((Object _) {});
    });
  }

  void _stopWatching() {
    _watch?.cancel();
    _watch = null;
  }

  /// What the customer should see now. Cheap to call on every rebuild: the
  /// same snapshot twice is sent once.
  void publish(DisplaySnapshot snapshot) {
    _snapshot = snapshot;
    _lan?.setSnapshot(snapshot);
    if (_windowId != null || _previewOpen) {
      unawaited(_send('snapshot', snapshot.encode()));
    }
  }

  Future<void> _send(String method, String payload, {bool force = false}) async {
    final key = '$method:$payload';
    if (!force && method == 'snapshot' && key == _lastSent) return;
    if (method == 'snapshot') _lastSent = key;
    if (_windowId != null) {
      try {
        await _channel.invokeMethod(method, payload);
      } catch (e) {
        // The window is gone or still starting; the watcher puts it back and
        // sends the latest snapshot again.
        if (method == 'snapshot') _lastSent = null;
      }
    }
    if (_previewOpen) {
      try {
        await _previewChannel.invokeMethod(method, payload);
      } catch (_) {}
    }
  }

  /// A framed window on this monitor, to try the display with one monitor.
  Future<void> openPreview(DisplayConfig config) async {
    if (!supported || _previewOpen) return;
    try {
      await WindowController.create(
        WindowConfiguration(
          hiddenAtLaunch: true,
          arguments:
              CustomerDisplayWindowArgs(
                preview: true,
                bounds: null,
                config: config,
              ).encode(),
        ),
      );
      _previewOpen = true;
      for (var i = 0; i < 40; i++) {
        try {
          if (await _previewChannel.invokeMethod<String>('ping') == 'pong') break;
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      await _send('snapshot', _snapshot.encode(), force: true);
      await _send('config', config.encode());
      _previewWatch?.cancel();
      _previewWatch = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (!await _previewAlive()) {
          _previewOpen = false;
          _previewWatch?.cancel();
        }
      });
    } catch (e) {
      lastError = '$e';
      _previewOpen = false;
    }
  }

  Future<bool> _previewAlive() async {
    try {
      final all = await WindowController.getAll();
      return all.any(
        (w) => CustomerDisplayWindowArgs.tryParse(w.arguments)?.preview == true,
      );
    } catch (_) {
      return false;
    }
  }

  /// Closes everything. Called when the till exits, so the customer window
  /// cannot keep the app alive on its own.
  Future<void> shutdown() async {
    _stopWatching();
    await _closeWindow();
    await _lan?.stop();
    _lan = null;
    status.value = DisplayStatus.off;
  }

  /// Best-effort, for the exit path: never blocks the till from closing.
  static Future<void> shutdownForExit() async {
    try {
      await instance.shutdown().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  /// The address a tablet opens, or null when the tablet display is off.
  String? get tabletAddress => _lan?.address;

  /// Why the tablet display could not start, if it could not.
  String? get lanError => _lan?.error;

  /// How many tablets are connected right now.
  ValueNotifier<int> get tabletClients => _lan?.clients ?? _noClients;
  final _noClients = ValueNotifier<int>(0);
}
