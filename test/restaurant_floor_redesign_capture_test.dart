// Actual production widget captures. All table/session information is fake;
// these images are not native app, hardware, deployment or payment evidence.
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';
import 'package:cave_restaurants/features/restaurant/table_floor_plan.dart';

void main() {
  for (final ar in [false, true]) {
    testWidgets(
      'production floor redesign ${ar ? 'Arabic narrow' : 'English desktop'} fake render',
      (tester) async {
        const output = String.fromEnvironment('RESTAURANTS_FLOOR_REDESIGN_OUT');
        if (output.isEmpty) return;
        await (FontLoader('IBMPlexSans')..addFont(
          rootBundle.load('assets/fonts/IBMPlexSans-Regular.ttf'),
        )).load();
        await (FontLoader('IBMPlexSansArabic')..addFont(
          rootBundle.load('assets/fonts/IBMPlexSansArabic-Regular.ttf'),
        )).load();
        await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
        final size = ar ? const Size(390, 1100) : const Size(1280, 1200);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final boundary = GlobalKey();
        final tables =
            ar
                ? const ['١', '٢', '٣', '٤']
                : const ['1', '2', '3', '4', '5', '6', 'Garden 1', 'Garden 2'];
        final opened = <String>[], reviewed = <String>[];
        final ready = tables[1], attention = tables[2];
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: Locale(ar ? 'ar' : 'en'),
              supportedLocales: const [Locale('en'), Locale('ar')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: PosTheme.light(
                fontFamily: ar ? 'IBMPlexSansArabic' : 'IBMPlexSans',
              ),
              home: Scaffold(
                appBar: AppBar(
                  title: Text(
                    ar
                        ? 'كهف للمطاعم · صالة المطعم'
                        : 'Cave Restaurants · Dining room',
                  ),
                ),
                body: Padding(
                  padding: EdgeInsets.all(ar ? 12 : 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        ar
                            ? 'عرض اختباري للواجهة الفعلية · بيانات وهمية\nليس تطبيقاً منشوراً أو إثباتاً لجاهزية الأجهزة'
                            : 'ACTUAL PRODUCTION WIDGET · FAKE DATA · NOT A DEPLOYED APP OR HARDWARE TEST',
                        style: const TextStyle(fontSize: 12),
                      ),
                      const SizedBox(height: 16),
                      Expanded(
                        child: SingleChildScrollView(
                          child: TableFloorPlan(
                            canEdit: true,
                            tables: tables,
                            positions: {
                              for (var i = 0; i < tables.length; i++)
                                tables[i]: TablePosition(
                                  (i % 4) / 3,
                                  i < 4 ? .08 : .88,
                                ),
                            },
                            onSave: (_) async {},
                            onOpen: opened.add,
                            onStatus: reviewed.add,
                            busyTables: {tables[0], ready, attention},
                            readyTables: {ready},
                            attentionTables: {attention},
                            tableDetails:
                                (n) =>
                                    n == tables[0]
                                        ? (ar
                                            ? '٤ أصناف · ٣٦ دولار'
                                            : '4 items · 36 USD')
                                        : n == ready
                                        ? (ar
                                            ? 'صنفان · ١٨ دولار'
                                            : '2 items · 18 USD')
                                        : n == attention
                                        ? (ar
                                            ? '٣ أصناف · ٢٧ دولار'
                                            : '3 items · 27 USD')
                                        : (ar
                                            ? 'لا توجد فاتورة مفتوحة'
                                            : 'No open bill'),
                            statusDetails:
                                (n) =>
                                    n == ready
                                        ? (ar
                                            ? 'جاهز للتقديم · تذكرة مطبخ محلية'
                                            : 'Ready to serve · local kitchen ticket')
                                        : n == attention
                                        ? (ar
                                            ? 'طلب النادل · حدده الموظف'
                                            : 'Waiter requested · staff marked')
                                        : n == tables[0]
                                        ? (ar
                                            ? 'قيد التحضير · تذكرة مطبخ محلية'
                                            : 'Preparing · local kitchen ticket')
                                        : (ar
                                            ? 'لا توجد فاتورة مفتوحة'
                                            : 'No open bill'),
                            labels:
                                ar
                                    ? const {
                                      'title': 'صالة المطعم',
                                      'edit': 'ترتيب الطاولات',
                                      'save': 'حفظ',
                                      'cancel': 'إلغاء',
                                      'hint':
                                          'اسحب الطاولات لتطابق صالة المطعم',
                                      'openHint': 'اختر طاولة لفتح فاتورتها',
                                      'failed': 'تعذر الحفظ',
                                      'table': 'طاولة',
                                      'status': 'مراجعة الموظف',
                                      'ready': 'جاهز في المطبخ',
                                      'attention': 'تنبيه حدّده الموظف',
                                      'busy': 'فاتورة مفتوحة',
                                      'free': 'لا توجد فاتورة مفتوحة',
                                      'decorativeSeating':
                                          'أشكال الكراسي توضيحية ولا تحدّد عدد المقاعد.',
                                    }
                                    : const {
                                      'title': 'Dining room',
                                      'edit': 'Arrange tables',
                                      'save': 'Save',
                                      'cancel': 'Cancel',
                                      'hint':
                                          'Drag tables to match your restaurant',
                                      'openHint':
                                          'Select a table to open its bill',
                                      'failed': 'Save failed',
                                      'table': 'Table',
                                      'status': 'Staff review',
                                      'ready': 'Kitchen ready',
                                      'attention': 'Staff-marked attention',
                                      'busy': 'Open bill',
                                      'free': 'No open bill',
                                      'decorativeSeating':
                                          'Chair shapes are illustrative, not seat counts.',
                                    },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(TableFloorPlan), findsOneWidget);
        expect(
          Directionality.of(tester.element(find.byType(TableFloorPlan))),
          ar ? TextDirection.rtl : TextDirection.ltr,
        );
        expect(opened, isEmpty);
        expect(reviewed, isEmpty);
        Future<void> save(String name) async {
          await tester.runAsync(() async {
            await Directory(output).create(recursive: true);
            final image = await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage(pixelRatio: 1.5);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await File(
              '$output/$name.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        await save('floor-${ar ? 'ar-narrow' : 'en-desktop'}');
        if (ar) {
          final target = find.byKey(ValueKey('floor-table-$attention'));
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await save('floor-ar-narrow-attention');
          final action = find.descendant(
            of: target,
            matching: find.byType(TextButton),
          );
          expect(action.hitTestable(), findsOneWidget);
          await tester.tap(action);
          await tester.pump();
          expect(reviewed, [attention]);
          expect(opened, isEmpty);
          expect(tester.takeException(), isNull);
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
