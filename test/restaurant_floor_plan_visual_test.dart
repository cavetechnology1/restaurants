import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';
import 'package:cave_restaurants/features/restaurant/table_floor_plan.dart';

const labels = {
  'title': 'Dining room',
  'edit': 'Arrange',
  'save': 'Save',
  'cancel': 'Cancel',
  'hint': 'Drag tables',
  'openHint': 'Tap a table',
  'failed': 'Not saved',
  'table': 'Table',
  'status': 'Service status',
};
void main() {
  Widget app({
    required ValueChanged<String> open,
    required ValueChanged<String> status,
    bool canEdit = false,
    Future<void> Function(Map<String, TablePosition>)? save,
    TextDirection direction = TextDirection.ltr,
    Brightness brightness = Brightness.light,
  }) => MaterialApp(
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: Colors.teal,
        brightness: brightness,
      ),
    ),
    home: Scaffold(
      body: Directionality(
        textDirection: direction,
        child: SingleChildScrollView(
          child: TableFloorPlan(
            tables: const ['A1'],
            positions: const {'A1': TablePosition(.2, .3)},
            onSave: save ?? (_) async {},
            onOpen: open,
            tableDetails: (_) => 'Open bill · 24 USD',
            busyTables: const {'A1'},
            labels: labels,
            canEdit: canEdit,
            attentionTables: const {'A1'},
            readyTables: const {'A1'},
            statusDetails:
                (_) =>
                    'Waiter attention · staff. Kitchen ready 2. Full long state retained.',
            onStatus: status,
          ),
        ),
      ),
    ),
  );
  testWidgets(
    'topdown table and separate service control remain keyboard usable',
    (t) async {
      var opened = 0, reviewed = 0;
      await t.pumpWidget(app(open: (_) => opened++, status: (_) => reviewed++));
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(opened, 1);
      expect(reviewed, 0);
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pump();
      expect(opened, 2);
      await t.ensureVisible(find.text('Service status'));
      await t.pump();
      await t.tap(find.text('Service status'));
      expect(reviewed, 1);
      expect(opened, 2);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'full status semantics survive compact labels; decoration has no seat claim',
    (t) async {
      final handle = t.ensureSemantics();

      await t.pumpWidget(app(open: (_) {}, status: (_) {}));
      expect(
        find.bySemanticsLabel(
          RegExp('Table A1, Open bill.*Full long state retained.'),
        ),
        findsOneWidget,
      );
      expect(
        find.text('Chair shapes are decorative, not seat counts.'),
        findsOneWidget,
      );
      expect(find.textContaining('4 seats'), findsNothing);
      handle.dispose();
    },
  );
  testWidgets('physical saved placement does not mirror in RTL or dark theme', (
    t,
  ) async {
    t.view.physicalSize = const Size(1200, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(app(open: (_) {}, status: (_) {}));
    final before = t.getRect(find.byKey(const ValueKey('floor-table-A1')));
    await t.pumpWidget(
      app(
        open: (_) {},
        status: (_) {},
        direction: TextDirection.rtl,
        brightness: Brightness.dark,
      ),
    );
    final after = t.getRect(find.byKey(const ValueKey('floor-table-A1')));
    expect(after.left, before.left);
    expect(after.top, before.top);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'save singleflight blocks editing and revoked role ends editor safely',
    (t) async {
      var canEdit = true, calls = 0;
      final gate = Completer<void>();
      late StateSetter rebuild;
      await t.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return app(
              open: (_) {},
              status: (_) {},
              canEdit: canEdit,
              save: (_) async {
                calls++;
                await gate.future;
              },
            );
          },
        ),
      );
      await t.tap(find.text('Arrange'));
      await t.pump();
      await t.tap(find.text('Save'));
      await t.pump();
      expect(calls, 1);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed,
        isNull,
      );
      rebuild(() => canEdit = false);
      await t.pump();
      expect(find.text('Save'), findsNothing);
      expect(find.text('Arrange'), findsNothing);
      gate.complete();
      await t.pumpAndSettle();
      expect(calls, 1);
      expect(t.takeException(), isNull);
    },
  );
}
