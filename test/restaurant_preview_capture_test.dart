import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';
import 'package:cave_restaurants/features/restaurant/table_floor_plan.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_adapter.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_ui.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_payment_recovery_panel.dart';

void main() {
  testWidgets('capture actual production widgets with fake fixture', (
    tester,
  ) async {
    const output = String.fromEnvironment('RESTAURANTS_PREVIEW_OUT');
    if (output.isEmpty) return;
    final fonts = FontLoader('IBMPlexSans')
      ..addFont(rootBundle.load('assets/fonts/IBMPlexSans-Regular.ttf'));
    await fonts.load();
    await (FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final boundary = GlobalKey();
    Future<void> capture(String name, String title, Widget body) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: PosTheme.light(fontFamily: 'IBMPlexSans'),
            home: Scaffold(
              appBar: AppBar(title: Text('Cave Restaurants  /  $title')),
              body: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'ACTUAL WIDGET TEST RENDER  •  FAKE DATA  •  NOT A DEPLOYED APP',
                      style: TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 24),
                    Expanded(child: SingleChildScrollView(child: body)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final img = await (boundary.currentContext!.findRenderObject()
                as RenderRepaintBoundary)
            .toImage(pixelRatio: 1.5);
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '$output/$name.png',
        ).writeAsBytes(data!.buffer.asUint8List());
        img.dispose();
      });
    }

    await capture(
      'restaurants-floor-plan',
      'Floor plan',
      TableFloorPlan(
        canEdit: true,
        tables: const ['1', '2', '3', '4', '5', '6', 'Garden 1', 'Garden 2'],
        positions: const {
          '1': TablePosition(.05, .08),
          '2': TablePosition(.32, .08),
          '3': TablePosition(.59, .08),
          '4': TablePosition(.86, .08),
          '5': TablePosition(.05, .90),
          '6': TablePosition(.32, .90),
          'Garden 1': TablePosition(.59, .90),
          'Garden 2': TablePosition(.86, .90),
        },
        onSave: (_) async {},
        onOpen: (_) {},
        tableDetails:
            (n) =>
                n == '2'
                    ? '24 USD · 3 items'
                    : n == 'Garden 1'
                    ? '18 USD · 2 items'
                    : 'Available',
        busyTables: const {'2', 'Garden 1'},
        labels: const {
          'title': 'Floor plan',
          'edit': 'Arrange tables',
          'save': 'Save',
          'cancel': 'Cancel',
          'hint': 'Drag tables to match your restaurant',
          'openHint': 'Select a table to open its bill',
          'failed': 'Save failed',
          'table': 'Table',
        },
      ),
    );
    final basis = IngredientCheckoutPayload(
      items: const [],
      userId: 1,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: 0,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1,
      decimalPlaces: 2,
      ingredientRecipeVersions: const {},
    );
    await capture(
      'restaurants-payment-review',
      'Safe payment recovery',
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: IngredientPaymentRecoveryPanel(
            payment: IngredientPaymentRecovery(
              entry: IngredientPaymentJournalEntry({
                'request_key': 'fake-preview',
                'basis': '{}',
                'actor_id': 1,
              }),
              basis: basis,
              summary: const IngredientCheckoutRecovery(
                requestKey: 'fake-preview',
                userId: 1,
                amount: '24.00',
                currencyCode: 'USD',
                itemsSummary: 'Grilled sandwich × 2\nFresh juice × 2',
                tableNumber: '2',
              ),
            ),
            busy: false,
            onNoCash: (_) async {},
            onRecordReceived: (_, __) async {},
            onRetry: () async {},
            onReview: () async {},
          ),
        ),
      ),
    );
  });
}
