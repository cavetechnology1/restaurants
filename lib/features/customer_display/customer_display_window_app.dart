import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/ui/customer_display_host.dart';

/// The channel the till uses to talk to the customer window.
const customerDisplayChannelName = 'cave_restaurants/customer_display';
const customerDisplayWindowType = 'customer_display';

/// The window arguments of the customer window (JSON).
class CustomerDisplayWindowArgs {
  CustomerDisplayWindowArgs({
    required this.preview,
    required this.bounds,
    required this.config,
  });

  /// A framed, movable window for trying it out on one monitor.
  final bool preview;

  /// Where the window goes (the chosen monitor): x, y, width, height.
  final Rect? bounds;
  final DisplayConfig config;

  String encode() => jsonEncode({
    'type': customerDisplayWindowType,
    'preview': preview,
    if (bounds != null)
      'bounds': [bounds!.left, bounds!.top, bounds!.width, bounds!.height],
    'config': config.toJson(),
  });

  static CustomerDisplayWindowArgs? tryParse(String raw) {
    if (raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map || j['type'] != customerDisplayWindowType) return null;
      final b = j['bounds'];
      return CustomerDisplayWindowArgs(
        preview: j['preview'] == true,
        bounds:
            b is List && b.length == 4
                ? Rect.fromLTWH(
                  (b[0] as num).toDouble(),
                  (b[1] as num).toDouble(),
                  (b[2] as num).toDouble(),
                  (b[3] as num).toDouble(),
                )
                : null,
        config: DisplayConfig.fromJson(
          Map<String, dynamic>.from(j['config'] as Map),
        ),
      );
    } catch (_) {
      return null;
    }
  }
}

/// The customer window's `main`: no database, no cloud, no login. It only
/// draws what the till sends.
Future<void> runCustomerDisplayWindow(CustomerDisplayWindowArgs args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();

  final config = ValueNotifier<DisplayConfig>(args.config);
  final snapshot = ValueNotifier<DisplaySnapshot>(DisplaySnapshot.idle);

  final channel = WindowMethodChannel(
    '$customerDisplayChannelName/${args.preview ? 'preview' : 'screen'}',
    mode: ChannelMode.unidirectional,
  );
  await channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'ping':
        return 'pong';
      case 'snapshot':
        debugPrint('[CustomerDisplayWindow] snapshot');
        snapshot.value = DisplaySnapshot.fromJson(
          Map<String, dynamic>.from(
            jsonDecode(call.arguments as String) as Map,
          ),
        );
        _debugShot(snapshot.value.stage.name);
        return null;
      case 'config':
        config.value = DisplayConfig.fromJson(
          Map<String, dynamic>.from(
            jsonDecode(call.arguments as String) as Map,
          ),
        );
        return null;
      case 'close':
        // Close only this window. macOS destroy() terminates the entire app.
        await closeCustomerDisplayWindow(preview: args.preview);
        return null;
      default:
        throw MissingPluginException('Not implemented: ${call.method}');
    }
  });

  debugPrint('[CustomerDisplayWindow] started (preview: ${args.preview})');
  runApp(
    _CustomerDisplayApp(
      config: config,
      snapshot: snapshot,
      preview: args.preview,
    ),
  );

  // The window is created hidden; place it, then show it WITHOUT taking the
  // keyboard focus from the cashier.
  if (args.preview) {
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: Size(960, 540),
        minimumSize: Size(480, 320),
        center: true,
        title: 'Cave Restaurants - Customer display (preview)',
      ),
      () async => windowManager.show(),
    );
  } else {
    await windowManager.setPreventClose(true);
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        skipTaskbar: true,
        titleBarStyle: TitleBarStyle.hidden,
        title: 'Cave Restaurants - Customer display',
      ),
      () async {
        final b = args.bounds;
        if (b != null) {
          await windowManager.setBounds(b);
        }
        await windowManager.setFullScreen(true);
        await windowManager.show(inactive: true);
      },
    );
  }
}

Future<void>? _closingCustomerDisplay;

/// Authorized till-close is single-flight and never terminates the process.
/// A failed kiosk close restores its user-close guard before surfacing failure.
Future<void> closeCustomerDisplayWindow({required bool preview}) {
  return _closingCustomerDisplay ??= _closeCustomerDisplayWindow(preview);
}

Future<void> _closeCustomerDisplayWindow(bool preview) async {
  try {
    await windowManager.setPreventClose(false);
    await windowManager.close();
  } catch (_) {
    if (!preview) await windowManager.setPreventClose(true);
    rethrow;
  } finally {
    _closingCustomerDisplay = null;
  }
}

final _shotKey = GlobalKey();

/// Debug builds only: with CAVE_DISPLAY_DEMO_SHOTS=a folder path the window saves a
/// picture of itself after each message, so its real rendering can be checked
/// without screen-recording permission. Compiled out of release builds.
void _debugShot(String name) {
  final dir = Platform.environment['CAVE_DISPLAY_DEMO_SHOTS'];
  if (!kDebugMode || dir == null || dir.isEmpty) return;
  Future<void>.delayed(const Duration(milliseconds: 900), () async {
    try {
      final boundary =
          _shotKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      // The app is sandboxed on macOS: "tmp" means its own temporary folder.
      final folder = dir == 'tmp' ? Directory.systemTemp.path : dir;
      final path = '$folder/window_$name.png';
      await File(path).writeAsBytes(bytes!.buffer.asUint8List());
      debugPrint('[CustomerDisplayWindow] saved $path');
    } catch (e) {
      debugPrint('[CustomerDisplayWindow] shot failed: $e');
    }
  });
}

class _CustomerDisplayApp extends StatefulWidget {
  const _CustomerDisplayApp({
    required this.config,
    required this.snapshot,
    required this.preview,
  });
  final ValueNotifier<DisplayConfig> config;
  final ValueNotifier<DisplaySnapshot> snapshot;
  final bool preview;

  @override
  State<_CustomerDisplayApp> createState() => _CustomerDisplayAppState();
}

class _CustomerDisplayAppState extends State<_CustomerDisplayApp> {
  // Native preview close is already allowed by windowShouldClose. Do not issue
  // another close from its notification (recursion), or destroy the process.
  // Kiosk user-close remains blocked by setPreventClose(true).
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<DisplayConfig>(
      valueListenable: widget.config,
      builder:
          (context, config, _) => MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: customerDisplayTheme(config),
            home: MouseRegion(
              // No cursor over a customer's screen.
              cursor:
                  widget.preview ? MouseCursor.defer : SystemMouseCursors.none,
              child: RepaintBoundary(
                key: _shotKey,
                child: CustomerDisplayHost(
                  config: widget.config,
                  snapshot: widget.snapshot,
                ),
              ),
            ),
          ),
    );
  }
}
