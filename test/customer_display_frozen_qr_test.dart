import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_flow.dart';
import 'package:cave_restaurants/features/customer_display/ui/customer_display_screen.dart';
import 'package:cave_restaurants/features/customer_display/ui/customer_display_host.dart';

const png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aS3sAAAAASUVORK5CYII=';
void main() {
  test('frozen QR and original recipient survive builder and transport', () {
    final builder = DisplaySnapshotBuilder(money: (v) => 'USD $v');
    final snapshot = builder.paying(
      DisplaySnapshot.idle,
      payment: DisplayPayment.whish,
      totalText: 'USD 2',
      whishQrBase64: png,
      whishPhone: 'FAKE ORIGINAL RECIPIENT',
    );
    final decoded = DisplaySnapshot.fromJson(jsonDecode(snapshot.encode()));
    expect(decoded.whishQrBytes, base64Decode(png));
    expect(decoded.whishPhone, 'FAKE ORIGINAL RECIPIENT');
    expect(decoded.whishQrPath, isNull);
    expect(
      decoded.toJson().keys.every(DisplaySnapshot.allowedKeys.contains),
      true,
    );
  });
  test(
    'malformed and oversized frozen bytes fail closed; legacy path retained without snapshot',
    () {
      for (final value in ['not-base64!', 'A' * 2800001]) {
        final snapshot = DisplaySnapshot(
          stage: DisplayStage.paying,
          whishQrBase64: value,
          whishQrPath: '/fake/mutable.png',
        );
        expect(snapshot.whishQrBytes, isNull);
        expect(snapshot.toJson().containsKey('whishQr'), false);
        expect(
          DisplaySnapshot.fromJson(jsonDecode(snapshot.encode())).whishQrPath,
          isNull,
        );
        expect(snapshot.toJson().containsKey('whishQrBase64'), false);
      }
      const legacy = DisplaySnapshot(
        stage: DisplayStage.paying,
        whishQrPath: '/fake/legacy.png',
      );
      expect(
        DisplaySnapshot.fromJson(jsonDecode(legacy.encode())).whishQrPath,
        '/fake/legacy.png',
      );
    },
  );
  testWidgets(
    'secondary-screen view uses frozen memory image and original phone',
    (tester) async {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const config = DisplayConfig(shopName: 'Fake shop');
      await tester.pumpWidget(
        MaterialApp(
          theme: customerDisplayTheme(config),
          home: const CustomerDisplayScreen(
            config: config,
            snapshot: DisplaySnapshot(
              stage: DisplayStage.paying,
              payment: DisplayPayment.whish,
              totalText: 'USD 2',
              whishQrBase64: png,
              whishQrPath: '/does-not-exist/changed.png',
              whishPhone: 'FAKE ORIGINAL RECIPIENT',
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('FAKE ORIGINAL RECIPIENT'), findsOneWidget);
      final images = tester.widgetList<Image>(find.byType(Image));
      expect(images.where((i) => i.image is MemoryImage), hasLength(1));
      expect(images.where((i) => i.image is FileImage), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
