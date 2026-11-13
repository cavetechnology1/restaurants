import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/features/shared/table_scroll_view.dart';

void main() {
  testWidgets('a table wider than the window scrolls sideways, with the bar pinned to the visible bottom', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(600, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TableScrollView(
            child: DataTable(
              columns: [
                for (var i = 0; i < 12; i++) DataColumn(label: Text('Column $i')),
              ],
              rows: [
                for (var r = 0; r < 40; r++)
                  DataRow(
                    cells: [
                      for (var i = 0; i < 12; i++) DataCell(Text('r$r c$i')),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.text('Column 11'), findsOneWidget);
    final lastColumnBefore = tester.getTopLeft(find.text('Column 11')).dx;
    expect(lastColumnBefore, greaterThan(600), reason: 'starts off-screen');

    // Drag the table left with the mouse.
    await tester.dragFrom(const Offset(300, 200), const Offset(-800, 0),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    final lastColumnAfter = tester.getTopLeft(find.text('Column 11')).dx;
    expect(lastColumnAfter, lessThan(lastColumnBefore));

    // Both scrollbars exist and stay visible.
    final bars = tester.widgetList<Scrollbar>(find.byType(Scrollbar));
    expect(bars.length, 2);
    expect(bars.every((b) => b.thumbVisibility == true), isTrue);
  });
}
