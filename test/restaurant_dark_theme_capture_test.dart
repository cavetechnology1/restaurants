// Reproducible Dark screenshots of the real Restaurants floor-plan widget.
// Fictional records only; not native-app acceptance or hardware evidence.
// flutter test --dart-define=RESTAURANTS_DARK_SCREENS_OUT=/tmp/screens test/restaurant_dark_theme_capture_test.dart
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
      'current Dark floor ${ar ? 'Arabic' : 'English'} production widget render',
      (tester) async {
        const output = String.fromEnvironment('RESTAURANTS_DARK_SCREENS_OUT');
        if (output.isEmpty) return;
        for (final family in ['IBMPlexSans', 'IBMPlexSansArabic']) {
          final loader = FontLoader(family);
          for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
            loader.addFont(rootBundle.load('assets/fonts/$family-$weight.ttf'));
          }
          await loader.load();
        }
        await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
        const size = Size(1280, 1200);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final boundary = GlobalKey();
        final tables =
            ar
                ? const ['١', '٢', '٣', '٤', '٥', '٦', 'حديقة ١', 'حديقة ٢']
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
              theme: PosTheme.dark(
                fontFamily: ar ? 'IBMPlexSansArabic' : 'IBMPlexSans',
              ),
              home: Scaffold(
                appBar: AppBar(
                  title: Text(
                    ar
                        ? 'مطاعم كهف · صالة المطعم'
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

        expect(Theme.of(tester.element(find.byType(TableFloorPlan))).scaffoldBackgroundColor, CaveDark.page);
        expect(Theme.of(tester.element(find.byType(TableFloorPlan))).colorScheme.surface, CaveDark.raised);
        await save('floor-dark-${ar ? 'ar' : 'en'}-desktop');
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
