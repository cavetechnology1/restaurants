import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/utils/expiry.dart';

void main() {
  final now = DateTime(2026, 10, 10, 9);

  test('days to an expiry date', () {
    expect(daysLeft('2026-10-10', now: now), 0);
    expect(daysLeft('2026-10-17', now: now), 7);
    expect(daysLeft('2026-10-09', now: now), -1);
    expect(daysLeft('nope', now: now), isNull);
    expect(expiryState(-1), 'expired');
    expect(expiryState(30), 'soon');
    expect(expiryState(31), 'ok');
  });

  test('stock on hand sits in the latest batches (as the web)', () {
    final batches = [
      {'lot': 'A', 'qty': 10, 'expiresAt': '2026-10-20'},
      {'lot': 'B', 'qty': 10, 'expiresAt': '2026-12-01'},
    ];
    expect(remainingBatches(batches, 12, now: now).map((b) => [b.lot, b.qty]), [['A', 2.0], ['B', 10.0]]);
    expect(remainingBatches(batches, 8, now: now).map((b) => [b.lot, b.qty]), [['B', 8.0]]);
    expect(remainingBatches(batches, 0, now: now), isEmpty);
  });

  test('saves only valid batches', () {
    final c = cleanBatches([
      {'lot': 'A', 'qty': 3, 'expiresAt': '2026-11-01'},
      {'qty': 0, 'expiresAt': '2026-11-01'},
      {'qty': 2, 'expiresAt': 'bad'},
    ]);
    expect(c.length, 1);
    expect(c.first['lot'], 'A');
  });
}
