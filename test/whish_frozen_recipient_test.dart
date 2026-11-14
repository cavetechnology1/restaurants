import 'dart:convert';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';
import 'package:cave_restaurants/features/sales/whish_till_dialog.dart';

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aX1sAAAAASUVORK5CYII=',
  );
  for (final bytesPresent in [false, true]) {
    testWidgets('frozen recipient ignores later file; bytes=$bytesPresent', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1600, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final dir = Directory.systemTemp.createTempSync('whish-frozen-qa-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/later.png');
      final settings = WhishSettings(
        enabled: true,
        phone: 'ORIGINAL-FAKE',
        qrLocalPath: file.path,
      );
      expect(settings.hasQrFile, isFalse);
      // Simulate a QR appearing after the immutable snapshot was taken.
      file.writeAsBytesSync(png);
      expect(settings.hasQrFile, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Builder(
            builder:
                (context) => Scaffold(
                  body: TextButton(
                    onPressed: () {
                      showWhishTillDialog(
                        context: context,
                        settings: settings,
                        amountText: '2.00 USD',
                        frozenRecipient: true,
                        frozenQrBytes: bytesPresent ? png : null,
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final images = tester.widgetList<Image>(find.byType(Image));
      expect(images.where((image) => image.image is FileImage), isEmpty);
      expect(
        images.where((image) => image.image is MemoryImage).length,
        bytesPresent ? 1 : 0,
      );
      expect(find.text('ORIGINAL-FAKE'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
}
