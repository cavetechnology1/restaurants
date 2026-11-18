import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_window_app.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/restaurant/kitchen_window/kitchen_window_protocol.dart';

Future<bool> _dispatch(
  String raw,
  Future<void> Function() child,
  void Function() rejected,
) => dispatchSecondaryWindowArguments(
  raw,
  kitchen: (_) async => child(),
  customer: (value) async {
    if (CustomerDisplayWindowArgs.tryParse(value) == null) return false;
    await child();
    return true;
  },
  rejected: rejected,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final valid =
      CustomerDisplayWindowArgs(
        preview: true,
        bounds: null,
        config: const DisplayConfig(),
      ).encode();
  for (final raw in [
    'not-json',
    jsonEncode({'type': customerDisplayWindowType, 'config': 'bad'}),
    valid,
  ]) {
    test(
      'secondary startup failure is consumed without a second till: $raw',
      () async {
        var children = 0, rejected = 0, tills = 0;
        final consumed = await _dispatch(
          raw,
          () async {
            children++;
            throw StateError('owned child startup failure');
          },
          () {
            rejected++;
          },
        );
        if (!consumed) tills++;
        expect(consumed, isTrue);
        expect(tills, 0);
        expect(rejected, 1);
        expect(children, raw == valid ? 1 : 0);
      },
    );
  }
  test(
    'empty main engine and successful child retain their distinct routes',
    () async {
      var children = 0, rejected = 0;
      expect(
        await _dispatch(
          '',
          () async {
            children++;
          },
          () {
            rejected++;
          },
        ),
        isFalse,
      );
      expect(
        await _dispatch(
          valid,
          () async {
            children++;
          },
          () {
            rejected++;
          },
        ),
        isTrue,
      );
      expect(children, 1);
      expect(rejected, 0);
    },
  );
  test(
    'native identity plugin is wired to both main and secondary registrars',
    () {
      final source =
          File('macos/Runner/MainFlutterWindow.swift').readAsStringSync();
      expect(
        RegExp(
          r'BuildIdentityPlugin\.register\(with:',
        ).allMatches(source).length,
        2,
      );
      expect(source, contains('betaSupportCandidate'));
      expect(source, contains('NSSearchPathForDirectoriesInDomains'));
      // Source-wiring proof only, not Swift compilation or native engine acceptance.
    },
  );
}
