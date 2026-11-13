import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/display_sample.dart';
import 'package:cave_restaurants/features/customer_display/ui/customer_display_host.dart';
import 'package:cave_restaurants/features/customer_display/ui/customer_display_screen.dart';

Future<void> show(
  WidgetTester tester, {
  required DisplayConfig config,
  required DisplaySnapshot snapshot,
  Size size = const Size(1366, 768),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: customerDisplayTheme(config),
      home: CustomerDisplayScreen(config: config, snapshot: snapshot),
    ),
  );
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  const en = DisplayConfig(shopName: 'Corner Shop', shopNameAr: 'متجر الزاوية');
  const ar = DisplayConfig(
    language: 'ar',
    shopName: 'Corner Shop',
    shopNameAr: 'متجر الزاوية',
  );

  group('every screen fits every size, in both languages and all themes', () {
    final sizes = <String, Size>{
      'monitor 1366x768': const Size(1366, 768),
      'full HD': const Size(1920, 1080),
      'tablet portrait': const Size(768, 1024),
      'phone portrait': const Size(390, 844),
      'small window': const Size(640, 360),
    };
    final snapshots = <String, DisplaySnapshot>{
      'idle': DisplaySnapshot.idle,
      'selling': DisplaySample.selling(),
      'selling long': DisplaySample.selling(items: 5),
      'paying cash': DisplaySample.paying(),
      'paying whish': DisplaySample.paying(payment: DisplayPayment.whish),
      'paying card': DisplaySample.paying(payment: DisplayPayment.card),
      'thanks': DisplaySample.thanks(),
    };
    for (final lang in ['en', 'ar']) {
      for (final theme in ['light', 'dark', 'black']) {
        for (final size in sizes.entries) {
          for (final snap in snapshots.entries) {
            testWidgets('$lang $theme ${size.key} ${snap.key}', (tester) async {
              final config = DisplayConfig(
                language: lang,
                theme: theme,
                shopName: 'Corner Shop',
                shopNameAr: 'متجر الزاوية',
                shopUrl: 'https://disabled.invalid',
              );
              final snapshot =
                  lang == 'ar' && snap.key.startsWith('selling')
                      ? DisplaySample.selling(
                        arabic: true,
                        items: snap.key == 'selling long' ? 5 : 4,
                      )
                      : snap.value;
              await show(tester, config: config, snapshot: snapshot, size: size.value);
              expect(tester.takeException(), isNull);
            });
          }
        }
      }
    }
  });

  group('what is on the screen', () {
    testWidgets('selling: the items, the lines of the bill and a big total', (tester) async {
      await show(tester, config: en, snapshot: DisplaySample.selling());
      expect(find.text('Your items'), findsOneWidget);
      expect(find.text('Butter Croissant'), findsOneWidget);
      expect(find.text('Cinnamon Roll'), findsOneWidget);
      expect(find.text('Subtotal'), findsOneWidget);
      expect(find.text('Discount'), findsOneWidget);
      expect(find.text('Tax'), findsOneWidget);
      expect(find.text('Total'), findsOneWidget);
      expect(find.text(r'$22.05'), findsOneWidget);
      // A line's own discount and note are shown.
      expect(find.text(r'-$1.00'), findsWidgets);
      expect(find.text('No sugar'), findsOneWidget);
    });

    testWidgets('selling: nothing that is not on the list of what a customer may see', (tester) async {
      await show(tester, config: en, snapshot: DisplaySample.selling());
      for (final word in const ['Cost', 'Stock', 'Profit', 'SKU', 'Barcode', 'Cashier']) {
        expect(find.textContaining(word), findsNothing, reason: word);
      }
    });

    testWidgets('paying cash: the amount due, received and change', (tester) async {
      await show(tester, config: en, snapshot: DisplaySample.paying());
      expect(find.text('Paying cash'), findsOneWidget);
      expect(find.text('Amount due'), findsOneWidget);
      expect(find.text(r'$22.05'), findsOneWidget);
      expect(find.text('Received'), findsOneWidget);
      expect(find.text(r'$25.00'), findsOneWidget);
      expect(find.text('Change'), findsOneWidget);
      expect(find.text(r'$2.95'), findsOneWidget);
    });

    testWidgets('paying with Whish: the code to scan and the number', (tester) async {
      await show(
        tester,
        config: en,
        snapshot: DisplaySample.paying(payment: DisplayPayment.whish),
      );
      expect(find.text('Pay with Whish'), findsOneWidget);
      expect(find.text('+961 70 123 456'), findsOneWidget);
      expect(find.text('Scan the code or send to'), findsOneWidget);
    });

    testWidgets('thank you: change, receipt, points and a rating code', (tester) async {
      await show(tester, config: en, snapshot: DisplaySample.thanks());
      expect(find.text('Thank you'), findsOneWidget);
      expect(find.text('Corner Shop'), findsOneWidget);
      expect(find.text(r'$2.95'), findsOneWidget);
      expect(find.text('INV-2026-00042'), findsOneWidget);
      expect(find.text('4/10'), findsOneWidget);
      expect(find.text('Rate your visit'), findsOneWidget);
    });

    testWidgets('idle: the shop name and a welcome', (tester) async {
      await show(tester, config: en, snapshot: DisplaySnapshot.idle);
      expect(find.text('Corner Shop'), findsOneWidget);
      expect(find.text('Welcome'), findsOneWidget);
    });

    testWidgets('idle: the shop\'s own welcome message and a code of its page', (tester) async {
      await show(
        tester,
        config: const DisplayConfig(
          shopName: 'Corner Shop',
          welcomeEn: 'Fresh bread every morning',
          shopUrl: 'https://disabled.invalid',
        ),
        snapshot: DisplaySnapshot.idle,
      );
      expect(find.text('Fresh bread every morning'), findsOneWidget);
      expect(find.text('Order online'), findsOneWidget);
    });
  });

  group('Arabic', () {
    testWidgets('reads right to left with Arabic words and the Arabic shop name', (tester) async {
      await show(tester, config: ar, snapshot: DisplaySample.selling(arabic: true));
      expect(find.text('المشتريات'), findsOneWidget);
      expect(find.text('الإجمالي'), findsOneWidget);
      expect(find.text('المجموع الفرعي'), findsOneWidget);
      expect(find.text('كرواسون بالزبدة'), findsOneWidget);
      expect(find.text('متجر الزاوية'), findsOneWidget);
      final directionality = tester.widget<Directionality>(
        find
            .descendant(
              of: find.byType(CustomerDisplayScreen),
              matching: find.byType(Directionality),
            )
            .first,
      );
      expect(directionality.textDirection, TextDirection.rtl);
    });

    testWidgets('money stays left to right inside Arabic text', (tester) async {
      await show(tester, config: ar, snapshot: DisplaySample.paying(arabic: true));
      final money = tester.widget<Text>(find.text(r'$22.05'));
      expect(money.textDirection, TextDirection.ltr);
    });

    testWidgets('thank you and payment words', (tester) async {
      await show(tester, config: ar, snapshot: DisplaySample.thanks());
      expect(find.text('شكراً لزيارتكم'), findsOneWidget);
      expect(find.text('الباقي'), findsOneWidget);
      await show(tester, config: ar, snapshot: DisplaySample.paying(arabic: true));
      expect(find.text('الدفع نقداً'), findsOneWidget);
      expect(find.text('المبلغ المطلوب'), findsOneWidget);
    });
  });

  group('the host', () {
    testWidgets('the thank-you goes back to the welcome screen by itself', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1366, 768);
      addTearDown(tester.view.reset);
      final config = ValueNotifier(
        const DisplayConfig(shopName: 'Corner Shop', thanksSeconds: 3),
      );
      final snapshot = ValueNotifier(DisplaySnapshot.idle);
      await tester.pumpWidget(
        MaterialApp(
          theme: customerDisplayTheme(config.value),
          home: CustomerDisplayHost(config: config, snapshot: snapshot),
        ),
      );
      snapshot.value = DisplaySample.thanks();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Thank you'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Thank you'), findsNothing);
      expect(find.text('Welcome'), findsOneWidget);
      // A new sale shows at once, and a second thank-you gets its own time.
      snapshot.value = DisplaySample.selling();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Your items'), findsOneWidget);
    });
  });
}
