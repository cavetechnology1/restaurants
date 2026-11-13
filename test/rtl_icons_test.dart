// Arrows and chevrons (Icons.arrow_back, arrow_forward_ios, chevron_right ...)
// mirror by themselves when the text direction is right-to-left. Choosing one by
// language on top of that flips it twice, so the arrow points the wrong way in
// Arabic. This keeps that from coming back.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no screen swaps a directional icon by language', () {
    final swap = RegExp(
      r'(isArabic|isAr|isRtl|isRTL|rtl)\s*\?\s*Icons\.(arrow_|chevron_|navigate_|keyboard_arrow_)',
    );
    final offenders = <String>[];
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final text = file.readAsStringSync();
      if (swap.hasMatch(text)) offenders.add(file.path);
    }
    expect(offenders, isEmpty, reason: 'Use one icon; Flutter mirrors it in RTL.');
  });
}
