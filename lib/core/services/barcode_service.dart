import 'package:flutter/services.dart';

/// Handles barcode / QR input from USB HID scanners and keyboard.
/// USB barcode scanners in HID mode send characters followed by Enter.
/// This service listens for rapid key input bursts on a FocusNode and
/// dispatches the scanned code to a callback.
class BarcodeService {
  BarcodeService({required this.onBarcodeScanned});

  /// Called when a complete barcode is detected.
  final void Function(String barcode) onBarcodeScanned;

  final StringBuffer _buffer = StringBuffer();
  DateTime _lastEvent = DateTime.now();

  /// Maximum gap between keystrokes considered part of a scan burst (ms).
  static const int _burstGapMs = 80;

  /// Call this from a [KeyboardListener] or [RawKeyboardListener] onKey.
  void handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return;

    final now = DateTime.now();
    if (now.difference(_lastEvent).inMilliseconds > _burstGapMs) {
      _buffer.clear();
    }
    _lastEvent = now;

    final character = event.character;
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      final code = _buffer.toString().trim();
      if (code.isNotEmpty) {
        onBarcodeScanned(code);
      }
      _buffer.clear();
    } else if (character != null && character.isNotEmpty) {
      _buffer.write(character);
    }
  }

  void reset() => _buffer.clear();
}
