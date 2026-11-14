import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';
import 'package:cave_restaurants/features/restaurant/table_floor_plan.dart';

const labels = {
  'title': 'Floor plan',
  'edit': 'Arrange tables',
  'save': 'Save',
  'cancel': 'Cancel',
  'hint': 'Drag tables',
  'openHint': 'Open bill',
  'failed': 'Save failed',
  'table': 'Table',
};

void main() {
  test('layout round-trip preserves unknown/open table identities', () {
    final result = RestaurantFloorPlan.decode(
      RestaurantFloorPlan.encode({
        'Garden 1': const TablePosition(.2, .7),
        'Removed but open': const TablePosition(.9, .5),
      }),
    );
    expect(result.keys, containsAll(['Garden 1', 'Removed but open']));
    expect(result['Garden 1']!.x, .2);
    expect(result['Garden 1']!.y, .7);
  });
  test('malformed and unsupported data are safe; coordinates clamp', () {
    expect(RestaurantFloorPlan.decode('bad'), isEmpty);
    expect(RestaurantFloorPlan.decode('{"version":2,"tables":{}}'), isEmpty);
    final result = RestaurantFloorPlan.decode(
      '{"version":1,"tables":{"1":{"x":-4,"y":8},"2":null}}',
    );
    expect(result.length, 1);
    expect(result['1']!.x, 0);
    expect(result['1']!.y, 1);
    expect(const TablePosition(double.nan, double.infinity).clamped().x, 0);
  });
  test('default positions are bounded and distinct for large table sets', () {
    final values = <String>{};
    for (var i = 0; i < 80; i++) {
      final p = RestaurantFloorPlan.defaultPosition(i, 80);
      expect(p.x, inInclusiveRange(0, 1));
      expect(p.y, inInclusiveRange(0, 1));
      values.add('${p.x}/${p.y}');
    }
    expect(values.length, 80);
  });

  Widget app({
    required ValueChanged<String> open,
    required Future<void> Function(Map<String, TablePosition>) save,
    Map<String, TablePosition> positions = const {},
    TextDirection direction = TextDirection.ltr,
    double textScale = 1,
    bool arabic = false,
    bool canEdit = true,
  }) => MaterialApp(
    builder:
        (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
    home: Scaffold(
      body: Directionality(
        textDirection: direction,
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: TableFloorPlan(
              canEdit: canEdit,
              tables: const ['1', 'Old open'],
              positions: positions,
              onSave: save,
              onOpen: open,
              tableDetails:
                  (name) =>
                      arabic
                          ? (name == '1' ? 'متاحة' : '١٢ دولار · منذ دقيقتين')
                          : (name == '1' ? 'Free' : '12 USD'),
              busyTables: const {'Old open'},
              labels:
                  arabic
                      ? {
                        ...labels,
                        'title': 'مخطط الطاولات',
                        'edit': 'ترتيب الطاولات',
                        'table': 'طاولة',
                      }
                      : labels,
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('read-only staff can open bills but cannot edit layouts', (
    tester,
  ) async {
    final opened = <String>[];
    var saved = false;
    await tester.pumpWidget(
      app(
        open: opened.add,
        save: (_) async {
          saved = true;
        },
        canEdit: false,
      ),
    );
    expect(find.text('Arrange tables'), findsNothing);
    await tester.tap(find.text('1'));
    expect(opened, ['1']);
    expect(saved, isFalse);
  });

  testWidgets(
    'activation delegates exact table id; edit drag cannot open bill',
    (tester) async {
      final opened = <String>[];
      Map<String, TablePosition>? saved;
      await tester.pumpWidget(
        app(
          open: opened.add,
          save: (p) async => saved = p,
          positions: const {'hidden': TablePosition(.3, .3)},
        ),
      );
      await tester.tap(find.text('Old open'));
      expect(opened, ['Old open']);
      await tester.tap(find.text('Arrange tables'));
      await tester.pump();
      await tester.tap(find.text('1'));
      expect(opened, ['Old open']);
      await tester.drag(
        find.byKey(const ValueKey('floor-table-1')),
        const Offset(160, 80),
      );
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(saved!['1']!.x, greaterThan(0));
      expect(saved!['1']!.y, greaterThan(0));
      expect(saved!.containsKey('hidden'), isTrue);
      expect(saved!.containsKey('Old open'), isTrue);
    },
  );
  testWidgets('cancel does not persist; failed save keeps editor for retry', (
    tester,
  ) async {
    var saves = 0;
    await tester.pumpWidget(
      app(
        open: (_) {},
        save: (_) async {
          saves++;
          throw StateError('disk unavailable');
        },
      ),
    );
    await tester.tap(find.text('Arrange tables'));
    await tester.pump();
    await tester.drag(
      find.byKey(const ValueKey('floor-table-1')),
      const Offset(80, 30),
    );
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(saves, 0);
    await tester.tap(find.text('Arrange tables'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Save failed'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(saves, 1);
  });
  testWidgets(
    'narrow RTL display has no overflow and table positions remain physical',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        app(
          open: (_) {},
          save: (_) async {},
          direction: TextDirection.rtl,
          arabic: true,
          textScale: 2,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        Directionality.of(tester.element(find.text('متاحة'))),
        TextDirection.rtl,
      );
      await tester.tap(find.text('ترتيب الطاولات'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'service status keeps RTL readable and review separate from open bill',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var opened = 0, reviewed = 0;
      await tester.pumpWidget(
        MaterialApp(
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
          home: Scaffold(
            body: Directionality(
              textDirection: TextDirection.rtl,
              child: SingleChildScrollView(
                child: TableFloorPlan(
                  tables: const ['١'],
                  positions: const {},
                  onSave: (_) async {},
                  onOpen: (_) => opened++,
                  tableDetails: (_) => 'فاتورة مفتوحة',
                  busyTables: const {'١'},
                  attentionTables: const {'١'},
                  readyTables: const {'١'},
                  statusDetails:
                      (_) =>
                          'انتباه النادل · موظف · انتظار ١ · تحضير ٢ · جاهزة ٣',
                  onStatus: (_) => reviewed++,
                  labels: const {...labels, 'status': 'حالة الخدمة'},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('حالة الخدمة'));
      await tester.tap(find.text('حالة الخدمة'));
      expect(reviewed, 1);
      expect(opened, 0);
      expect(
        Directionality.of(tester.element(find.text('حالة الخدمة'))),
        TextDirection.rtl,
      );
    },
  );
}
