import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/web_order_projection_store.dart';
import 'package:cave_restaurants/features/orders/widgets/web_order_projection_receipt.dart';

void main() {
  late Database db;
  late WebOrderReceiptProjection projection;
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    final fixture =
        jsonDecode(
              File(
                'test/fixtures/pos-order-projection-v1.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final receipt = Map<String, Object?>.from(fixture['receipt'] as Map);
    final req = WebOrderProjectionRequest(
      shopId: 'shop',
      orderId: 'order',
      registerId: 'till',
      actorUid: 'owner',
      branchId: 'main',
      sourceVersion: '1:2',
    );
    final store = WebOrderProjectionStore(db);
    await store.prepare(req);
    projection = await store.recordAcknowledgement(req, receipt);
  });
  tearDown(() async => db.close());

  Future<void> mount(
    WidgetTester tester, {
    String language = 'en',
    double scale = 1,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: WebOrderProjectionReceipt(projection: projection),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('original snapshot is read only and not a local sale', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('Original Cave Shops order'), findsOneWidget);
    expect(find.text('SYNTHETIC-001'), findsOneWidget);
    expect(find.textContaining('not a new POS sale'), findsOneWidget);
    expect(find.text('Unpaid'), findsOneWidget);
    expect(find.text('Synthetic'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(ElevatedButton), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(projection.canFinalize, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Arabic receipt uses RTL and localized saved-state labels', (
    tester,
  ) async {
    await mount(tester, language: 'ar');
    final title = find.text('طلب متاجر كهف الأصلي');
    expect(title, findsOneWidget);
    expect(Directionality.of(tester.element(title)), TextDirection.rtl);
    expect(find.text('غير مدفوع'), findsOneWidget);
    expect(find.textContaining('للقراءة فقط'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final language in ['en', 'ar']) {
    testWidgets('$language narrow window and large text remain scrollable', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 480));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await mount(tester, language: language, scale: 2);
      expect(tester.takeException(), isNull);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -2000),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          language == 'ar' ? 'ليست رسوماً جديدة' : 'not a new charge',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
