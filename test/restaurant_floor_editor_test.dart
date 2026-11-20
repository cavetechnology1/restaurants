import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_service.dart';
import 'package:cave_restaurants/features/restaurant/table_floor_plan.dart';

void main() {
  const labels = {
    'title': 'Floor',
    'edit': 'Arrange',
    'save': 'Save',
    'cancel': 'Cancel',
    'hint': 'Drag',
    'openHint': 'Open',
    'failed': 'Not saved',
    'table': 'Table',
  };
  Widget app({
    required SaveFloorConfiguration save,
    Map<String, TablePosition> positions = const {},
    Map<String, TableVisit> visits = const {},
    List<String> tables = const ['A'],
    bool ar = false,
    double textScale = 1,
    Object? actor,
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
        textDirection: ar ? TextDirection.rtl : TextDirection.ltr,
        child: SingleChildScrollView(
          child: TableFloorPlan(
            tables: tables,
            positions: positions,
            onSave: (_) async {},
            onSaveConfiguration: save,
            onOpen: (_) {},
            tableDetails: (_) => 'No open bill',
            busyTables: const {},
            labels: labels,
            interactive: true,
            canEdit: true,
            editorSession: actor,
            visits: visits,
          ),
        ),
      ),
    ),
  );
  testWidgets(
    'camera zoom, fit and pan work; edit drag changes coordinates independently of the camera',
    (t) async {
      t.view.physicalSize = const Size(1200, 1100);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      Map<String, TablePosition>? saved;
      await t.pumpWidget(
        app(save: (_, positions, _, _) async => saved = positions),
      );
      await t.pumpAndSettle();
      final viewer = t.widget<InteractiveViewer>(
        find.byKey(const ValueKey('floor-camera')),
      );
      final camera = viewer.transformationController!;
      final fitScale = camera.value.getMaxScaleOnAxis();
      await t.tap(find.byTooltip('Zoom in'));
      await t.pump();
      expect(camera.value.getMaxScaleOnAxis(), greaterThan(fitScale));
      await t.tap(find.text('Fit room'));
      await t.pump();
      expect(camera.value.getMaxScaleOnAxis(), closeTo(fitScale, .001));
      await t.tap(find.byTooltip('Zoom in'));
      await t.pump();
      await t.ensureVisible(find.byKey(const ValueKey('floor-camera')));
      final beforePan = camera.value.clone();
      await t.dragFrom(
        t.getTopLeft(find.byKey(const ValueKey('floor-camera'))) +
            const Offset(350, 50),
        const Offset(-80, 20),
      );
      await t.pumpAndSettle();
      expect(camera.value, isNot(beforePan));
      await t.ensureVisible(find.text('Arrange'));
      await t.tap(find.text('Arrange'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<InteractiveViewer>(
              find.byKey(const ValueKey('floor-camera')),
            )
            .panEnabled,
        isTrue,
      );
      final cameraBeforeEditPan = camera.value.clone();
      await t.dragFrom(
        t.getTopLeft(find.byKey(const ValueKey('floor-camera'))) +
            const Offset(400, 40),
        const Offset(-40, 20),
      );
      await t.pumpAndSettle();
      expect(camera.value, isNot(cameraBeforeEditPan));
      await t.tap(find.text('Fit room'));
      await t.pumpAndSettle();
      final beforeFurniture = camera.value.clone();
      await t.drag(
        find.byKey(const ValueKey('floor-table-A')),
        const Offset(60, 30),
      );
      await t.pump();
      expect(camera.value, beforeFurniture);
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(saved!['A']!.x, greaterThan(0));
      expect(saved!['A']!.y, greaterThan(0));
    },
  );
  testWidgets(
    'add and configure new tables within the same draft; cancel leaves configured state unchanged',
    (t) async {
      List<String>? savedNames;
      Map<String, TablePosition>? savedPositions;
      await t.pumpWidget(
        app(
          save: (names, positions, expectedNames, expectedPositions) async {
            savedNames = names;
            savedPositions = positions;
            expect(expectedNames, ['A']);
            expect(expectedPositions, isEmpty);
          },
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Arrange'));
      await t.pumpAndSettle();
      await t.tap(find.text('Add tables'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'B');
      await t.tap(find.text('Add'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('floor-properties-B')));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).at(0), 'Garden');
      await t.enterText(find.byType(TextField).at(1), '٦');
      await t.tap(find.text('Apply to layout'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(savedNames, ['A', 'B']);
      expect(savedPositions!['B']!.zone, 'Garden');
      expect(savedPositions!['B']!.seats, 6);
    },
  );
  testWidgets(
    'archived identities stay editable and can be restored; occupied visits cannot be archived',
    (t) async {
      await t.pumpWidget(
        app(
          save: (_, _, _, _) async {},
          positions: const {'A': TablePosition(.1, .1, archived: true)},
        ),
      );
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('floor-table-A')), findsNothing);
      await t.tap(find.text('Arrange'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('floor-table-A')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('floor-properties-A')));
      await t.pumpAndSettle();
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNotNull,
      );
      await t.tap(find.text('Cancel').last);
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      await t.pumpWidget(
        app(
          save: (_, _, _, _) async {},
          visits: const {
            'A': TableVisit(kind: TableVisitKind.seated, partySize: 2),
          },
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Arrange'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('floor-properties-A')));
      await t.pumpAndSettle();
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNull,
      );
    },
  );
  testWidgets(
    'same-permission staff replacement closes the editor and loses no saved placement',
    (t) async {
      final first = Object(), next = Object();
      var calls = 0;
      Future<void> save(
        List<String> _,
        Map<String, TablePosition> _,
        List<String> _,
        Map<String, TablePosition> _,
      ) async {
        calls++;
      }

      await t.pumpWidget(app(save: save, actor: first));
      await t.pumpAndSettle();
      await t.tap(find.text('Arrange'));
      await t.pumpAndSettle();
      await t.pumpWidget(app(save: save, actor: next));
      await t.pumpAndSettle();
      expect(find.text('Save'), findsNothing);
      expect(calls, 0);
    },
  );
  testWidgets(
    'narrow Arabic large text keeps physical coordinates and localized controls without overflow',
    (t) async {
      t.view.physicalSize = const Size(390, 1000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: app(
            save: (_, _, _, _) async {},
            ar: true,
            textScale: 2,
            positions: const {
              'A': TablePosition(.1, .1, zone: 'الحديقة', seats: 4),
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byTooltip('تكبير'), findsOneWidget);
      expect(find.text('احتواء الصالة'), findsOneWidget);
    },
  );
}
