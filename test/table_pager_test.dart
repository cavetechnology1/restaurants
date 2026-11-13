import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/features/shared/table_pager.dart';

void main() {
  final rows = List.generate(60, (i) => i + 1);

  test('a page at a time, the last page partly full', () {
    expect(pageOf(rows, 0, 25).rows, rows.sublist(0, 25));
    final last = pageOf(rows, 2, 25);
    expect(last.rows, [51, 52, 53, 54, 55, 56, 57, 58, 59, 60]);
    expect(last.pages, 3);
  });

  test('a page past the end shows the last one; empty is one empty page', () {
    final p = pageOf(rows.sublist(0, 30), 5, 25);
    expect(p.page, 1);
    expect(p.rows, [26, 27, 28, 29, 30]);
    expect(pageOf(<int>[], 3, 25).rows, isEmpty);
  });
}
