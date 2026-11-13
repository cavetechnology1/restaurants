import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('default theme uses bundled Plex with Arabic fallback and retains owner choice', () {
    final standard = PosTheme.light();
    expect(standard.textTheme.bodyMedium!.fontFamily, 'IBMPlexSans');
    expect(standard.textTheme.bodyMedium!.fontFamilyFallback, contains('IBMPlexSansArabic'));
    expect(PosTheme.light(fontFamily: 'NotoSans').textTheme.bodyMedium!.fontFamily, 'NotoSans');
  });

  testWidgets('brand display uses approved language and heading weight', (tester) async {
    for (final entry in [
      (TextDirection.ltr, 'IBMPlexSans', FontWeight.w600),
      (TextDirection.rtl, 'IBMPlexSansArabic', FontWeight.w700),
    ]) {
      late TextStyle style;
      await tester.pumpWidget(MaterialApp(
        home: Directionality(
          textDirection: entry.$1,
          child: Builder(builder: (context) {
            style = caveDisplayStyle(context);
            return const SizedBox();
          }),
        ),
      ));
      expect(style.fontFamily, entry.$2);
      expect(style.fontWeight, entry.$3);
    }
  });
}
