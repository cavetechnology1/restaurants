import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'package:cave_restaurants/core/services/preferences_service.dart';

/// Saved choice: open the till in full screen. On unless the owner turns it
/// off in Settings > Appearance.
const startFullScreenKey = 'start_fullscreen';

abstract interface class SplashWindow {
  Future<void> begin();
  Future<void> finish();
}

/// Clamp to the usable display, including displays left/above the primary one.
Rect fitStartupBounds(Rect frame, Rect workArea) {
  final width = math.min(frame.width, workArea.width);
  final height = math.min(frame.height, workArea.height);
  return Rect.fromLTWH(
    frame.left.clamp(workArea.left, workArea.right - width),
    frame.top.clamp(workArea.top, workArea.bottom - height),
    width,
    height,
  );
}

/// A temporary compact main window; no saved display choice is changed.
class DesktopSplashWindow implements SplashWindow {
  static const native = MethodChannel('technology.cave.restaurants/startup');
  Rect? _regularBounds;
  bool _maximized = false;
  bool _captured = false;

  Future<Rect> _workArea() async {
    final displays = await screenRetriever.getAllDisplays();
    final cursor = await screenRetriever.getCursorScreenPoint();
    final primary = await screenRetriever.getPrimaryDisplay();
    Rect area(Display d) =>
        (d.visiblePosition ?? Offset.zero) & (d.visibleSize ?? d.size);
    return area(
      displays.cast<Display?>().firstWhere(
        (d) => area(d!).contains(cursor),
        orElse: () => primary,
      )!,
    );
  }

  @override
  Future<void> begin() async {
    if (Platform.isMacOS) {
      await native.invokeMethod<void>('begin');
      return;
    }
    if (!_captured) {
      _regularBounds = await windowManager.getBounds();
      _maximized = await windowManager.isMaximized();
      _captured = true;
    }
    final area = await _workArea();
    if (await windowManager.isFullScreen()) {
      await windowManager.setFullScreen(false);
    }
    if (await windowManager.isMaximized()) await windowManager.unmaximize();
    await windowManager.setMinimumSize(const Size(280, 240));
    // window_manager sizes include the desktop's title bar. Reserve 28 px
    // so the approved content gets 396 px on ordinary desktop decorations.
    final frame = Rect.fromCenter(center: area.center, width: 642, height: 424);
    await windowManager.setBounds(fitStartupBounds(frame, area));
  }

  @override
  Future<void> finish() async {
    if (Platform.isMacOS) {
      var fullScreen = false;
      try {
        fullScreen = await startsFullScreen(PreferencesService());
      } catch (_) {
        /* A failed database still gets a usable recovery window. */
      }
      await native.invokeMethod<void>('finish', {'fullScreen': fullScreen});
      return;
    }
    try {
      final area = await _workArea();
      final regular =
          _regularBounds ??
          Rect.fromCenter(center: area.center, width: 1280, height: 720);
      await windowManager.setBounds(fitStartupBounds(regular, area));
      // Keep the existing till minimum whenever the display can accommodate it.
      await windowManager.setMinimumSize(
        Size(math.min(1000, area.width), math.min(680, area.height)),
      );
      if (_maximized) await windowManager.maximize();
    } finally {
      await applyStartupWindow(PreferencesService());
    }
  }
}

Future<bool> startsFullScreen(PreferencesService prefs) async =>
    await prefs.getBool(startFullScreenKey) ?? true;

/// Puts the main window in full screen when the owner wants it (desktop only).
/// Never stops the app from starting.
Future<void> applyStartupWindow(PreferencesService prefs) async {
  if (kIsWeb || !(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    return;
  }
  try {
    if (await startsFullScreen(prefs)) {
      await windowManager.setFullScreen(true);
    }
  } catch (_) {
    /* A window that cannot go full screen just stays as it is. */
  }
}
