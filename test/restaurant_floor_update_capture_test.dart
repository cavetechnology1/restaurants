// Actual production floor/editor/visit widgets with fictional data only.
// No normal app initialization, personal profile, network or printer is used.
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_service.dart';
import 'package:cave_restaurants/features/restaurant/table_floor_plan.dart';
import 'package:cave_restaurants/features/restaurant/table_visit_dialog.dart';

void main() {
  for (final ar in [false, true]) {
    for (final mode in ['light', 'dark', 'black']) {
      testWidgets('floor/editor/visit ${ar ? 'ar' : 'en'} $mode actual widget captures', (
        t,
      ) async {
        const output = String.fromEnvironment('RESTAURANTS_FLOOR_UPDATE_OUT');
        if (output.isEmpty) return;
        await (FontLoader('IBMPlexSans')..addFont(
          rootBundle.load('assets/fonts/IBMPlexSans-Regular.ttf'),
        )).load();
        await (FontLoader('IBMPlexSansArabic')..addFont(
          rootBundle.load('assets/fonts/IBMPlexSansArabic-Regular.ttf'),
        )).load();
        await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
        await t.binding.setSurfaceSize(const Size(1440, 1100));
        addTearDown(() => t.binding.setSurfaceSize(null));
        const actor = UserSession(
          id: 1,
          username: 'fixture-owner',
          displayName: 'Demo owner',
          role: 'owner',
        );
        final scope = ProviderContainer();
        scope.read(currentUserProvider.notifier).state = actor;
        sqfliteFfiInit();
        late Database db;
        await t.runAsync(() async {
          final root = await Directory.systemTemp.createTemp(
            'floor-capture-fictional-',
          );
          db = await databaseFactoryFfi.openDatabase('${root.path}/fixture.db');
          await db.execute(
            'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
          );
          await db.insert('users', {'id': 1, 'role': 'owner', 'is_active': 1});
          await db.execute(
            'CREATE TABLE app_settings(key TEXT PRIMARY KEY,value TEXT NOT NULL)',
          );
          await db.insert('app_settings', {
            'key': 'restaurant_local_tables',
            'value': '["A1","A2","A3","A4"]',
          });
          await db.execute(
            'CREATE TABLE table_tabs(table_name TEXT PRIMARY KEY,items TEXT NOT NULL)',
          );
        });
        final boundary = GlobalKey();
        final tableNames =
            ar ? const ['١', '٢', '٣', '٤'] : const ['A1', 'A2', 'A3', 'A4'];
        final visits = {
          tableNames[0]: const TableVisit(
            kind: TableVisitKind.seated,
            partySize: 2,
          ),
          tableNames[1]: TableVisit(
            kind: TableVisitKind.reserved,
            partySize: 2,
            guest: ar ? 'سارة' : 'Sarah',
            reservedFor: DateTime(2026, 11, 21, 18),
          ),
          tableNames[2]: const TableVisit(
            kind: TableVisitKind.seated,
            partySize: 4,
          ),
          tableNames[3]: const TableVisit(kind: TableVisitKind.cleaning),
        };
        final font = ar ? 'IBMPlexSansArabic' : 'IBMPlexSans';
        final theme = switch (mode) {
          'dark' => PosTheme.dark(fontFamily: font),
          'black' => PosTheme.black(fontFamily: font),
          _ => PosTheme.light(fontFamily: font),
        };
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: theme,
                locale: Locale(ar ? 'ar' : 'en'),
                supportedLocales: const [Locale('en'), Locale('ar')],
                localizationsDelegates: const [
                  AppLocalizations.delegate,
                  ...GlobalMaterialLocalizations.delegates,
                ],
                home: Scaffold(
                  appBar: AppBar(
                    title: Builder(
                      builder:
                          (context) => Text(
                            '${AppLocalizations.of(context).tr('appTitle')} · ${ar ? 'صالة المطعم' : 'Dining room'}',
                          ),
                    ),
                  ),
                  body: Padding(
                    padding: const EdgeInsets.all(24),
                    child: SingleChildScrollView(
                      child: Builder(
                        builder:
                            (context) => TableFloorPlan(
                              tables: tableNames,
                              canEdit: true,
                              interactive: true,
                              editorSession: actor,
                              positions: {
                                for (var i = 0; i < 4; i++)
                                  tableNames[i]: TablePosition(
                                    i / 3,
                                    .08,
                                    seats: 4,
                                    shape:
                                        i == 1
                                            ? 'round'
                                            : i == 2
                                            ? 'square'
                                            : 'rectangle',
                                  ),
                              },
                              visits: visits,
                              busyTables: {tableNames[0]},
                              readyTables: const {},
                              onSave: (_) async {},
                              onSaveConfiguration: (_, _, _, _) async {},
                              onOpen: (_) {},
                              onStatus: (_) {},
                              onVisit:
                                  (name) => showDialog<bool>(
                                    context: context,
                                    builder:
                                        (_) => TableVisitDialog(
                                          actor: actor,
                                          table: name,
                                          visit: visits[name]!,
                                          store: RestaurantFloorService(db),
                                          arabic: ar,
                                          hasBill: name == tableNames[0],
                                          capacity: 4,
                                        ),
                                  ),
                              tableDetails:
                                  (name) =>
                                      name == tableNames[0]
                                          ? (ar
                                              ? 'صنفان · ٢٤٫٠٠ دولار'
                                              : '2 items · USD 24.00')
                                          : (ar
                                              ? 'لا توجد فاتورة مفتوحة'
                                              : 'No open bill'),
                              statusDetails:
                                  (name) =>
                                      name == tableNames[0]
                                          ? (ar
                                              ? 'قيد التحضير · تذكرة واحدة'
                                              : 'Preparing · 1 ticket')
                                          : (ar
                                              ? 'لا توجد طلبات مطبخ معلّقة'
                                              : 'No pending kitchen tickets'),
                              labels:
                                  ar
                                      ? const {
                                        'title': 'صالة المطعم',
                                        'edit': 'تعديل الصالة',
                                        'save': 'حفظ',
                                        'cancel': 'إلغاء',
                                        'hint':
                                            'اسحب الطاولات أو افتح إعداداتها، ثم احفظ.',
                                        'openHint':
                                            'اختر طاولة لفتح فاتورتها. استخدم زر الضيوف للجلوس والحجز.',
                                        'failed': 'تعذّر الحفظ',
                                        'table': 'طاولة',
                                        'status': 'حالة الخدمة',
                                      }
                                      : const {
                                        'title': 'Dining room',
                                        'edit': 'Edit floor',
                                        'save': 'Save',
                                        'cancel': 'Cancel',
                                        'hint':
                                            'Drag tables or open their settings, then save.',
                                        'openHint':
                                            'Select a table to open its bill. Use the guest button to seat or reserve.',
                                        'failed': 'Could not save',
                                        'table': 'Table',
                                        'status': 'Service status',
                                      },
                            ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        Future<void> capture(String kind) async {
          await t.runAsync(() async {
            await Directory(output).create(recursive: true);
            final picture = await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage(pixelRatio: 1.5);
            final png = await picture.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await File(
              '$output/floor-$kind-${ar ? 'ar' : 'en'}-$mode.png',
            ).writeAsBytes(png!.buffer.asUint8List());
            picture.dispose();
          });
        }

        await capture('service');
        await t.tap(find.byKey(ValueKey('floor-visit-${tableNames[1]}')));
        await t.pumpAndSettle();
        expect(find.byType(TableVisitDialog), findsOneWidget);
        expect(t.takeException(), isNull);
        await capture('reservation');
        await t.tap(find.text(ar ? 'إغلاق' : 'Close'));
        await t.pumpAndSettle();
        await t.tap(find.text(ar ? 'تعديل الصالة' : 'Edit floor'));
        await t.pumpAndSettle();
        await capture('editor');
        await t.tap(find.byKey(ValueKey('floor-properties-${tableNames[1]}')));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        await capture('settings');
        await t.pumpWidget(const SizedBox());
        await t.pumpAndSettle();
        scope.dispose();
        await t.runAsync(() => db.close());
      });
    }
  }
}
