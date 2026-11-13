import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/app/desktop_window_exit.dart';

void main() {
  test(
    'Windows releases interception before closing the native window',
    () async {
      final events = <String>[];
      final exit = DesktopWindowExit(
        windows: true,
        preventClose: (value) async => events.add('prevent:$value'),
        close: () async => events.add('close'),
        destroy: () async => events.add('destroy'),
      );
      await exit.closeWindow();
      expect(events, ['prevent:false', 'close']);
    },
  );
  test('other desktop platforms retain native destruction', () async {
    final events = <String>[];
    await DesktopWindowExit(
      windows: false,
      preventClose: (value) async => events.add('prevent:$value'),
      close: () async => events.add('close'),
      destroy: () async => events.add('destroy'),
    ).closeWindow();
    expect(events, ['destroy']);
  });
}
