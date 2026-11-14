import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_window_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'till close releases guard then closes window, never destroys process',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('window_manager'), (
            call,
          ) async {
            calls.add(call);
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('window_manager'),
              null,
            ),
      );
      await closeCustomerDisplayWindow(preview: true);
      expect(calls.map((c) => c.method), ['setPreventClose', 'close']);
      expect(calls.first.arguments, {'isPreventClose': false});
    },
  );
  for (final preview in [false, true]) {
    test(
      'failed close restores kiosk guard only; retry allowed preview=$preview',
      () async {
        final calls = <MethodCall>[];
        var fail = true;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel('window_manager'), (
              call,
            ) async {
              calls.add(call);
              if (call.method == 'close' && fail) {
                throw PlatformException(code: 'fake-close-failed');
              }
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('window_manager'),
                null,
              ),
        );
        await expectLater(
          closeCustomerDisplayWindow(preview: preview),
          throwsA(isA<PlatformException>()),
        );
        expect(
          calls.map((c) => c.method),
          preview
              ? ['setPreventClose', 'close']
              : ['setPreventClose', 'close', 'setPreventClose'],
        );
        if (!preview) expect(calls.last.arguments, {'isPreventClose': true});
        fail = false;
        calls.clear();
        await closeCustomerDisplayWindow(preview: preview);
        expect(calls.map((c) => c.method), ['setPreventClose', 'close']);
      },
    );
  }
  test('concurrent requests share one close operation', () async {
    final release = Completer<void>();
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), (
          call,
        ) async {
          calls.add(call.method);
          if (call.method == 'close') await release.future;
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            null,
          ),
    );
    final first = closeCustomerDisplayWindow(preview: false);
    final second = closeCustomerDisplayWindow(preview: false);
    expect(identical(first, second), isTrue);
    release.complete();
    await Future.wait([first, second]);
    expect(calls, ['setPreventClose', 'close']);
  });
}
