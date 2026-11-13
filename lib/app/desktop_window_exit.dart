import 'dart:io';
import 'package:window_manager/window_manager.dart';

import 'package:cave_restaurants/features/customer_display/customer_display_service.dart';

/// Windows must close the HWND after releasing the close interception. The
/// plugin's destroy implementation only posts WM_QUIT to the calling thread.
class DesktopWindowExit {
  DesktopWindowExit({
    bool? windows,
    Future<void> Function(bool)? preventClose,
    Future<void> Function()? close,
    Future<void> Function()? destroy,
    Future<void> Function()? beforeClose,
  }) : windows = windows ?? Platform.isWindows,
       preventClose = preventClose ?? windowManager.setPreventClose,
       close = close ?? windowManager.close,
       destroy = destroy ?? windowManager.destroy,
       beforeClose = beforeClose ?? CustomerDisplayService.shutdownForExit;

  final bool windows;
  final Future<void> Function(bool) preventClose;
  final Future<void> Function() close, destroy;

  /// Closes the customer display first: a second window left open would keep
  /// the app running after the till's window is gone.
  final Future<void> Function() beforeClose;

  Future<void> allowExit() async {
    if (windows) await preventClose(false);
  }

  Future<void> closeWindow() async {
    await beforeClose();
    await allowExit();
    if (windows) {
      await close();
    } else {
      await destroy();
    }
  }
}
