import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:cave_restaurants/core/utils/order_date_time.dart';

void main() {
  test(
    'SQLite UTC and explicit ISO zones identify the same original instant',
    () {
      final expected = DateTime.utc(2026, 11, 19, 16, 41, 38);
      for (final raw in [
        '2026-11-19 16:41:38',
        '2026-11-19T16:41:38Z',
        '2026-11-19T18:41:38+02:00',
        '2026-11-19T11:41:38-0500',
      ]) {
        final parsed = parseOrderLocalDateTime(raw)!;
        expect(parsed.isUtc, isFalse);
        expect(parsed.millisecondsSinceEpoch, expected.millisecondsSinceEpoch);
        expect(
          formatOrderDateTime(raw),
          DateFormat('yyyy-MM-dd  HH:mm').format(expected.toLocal()),
        );
      }
    },
  );

  test(
    'historical naive ISO remains local and date-only retains midnight layout',
    () {
      const raw = '2026-11-19T18:42:09.491562';
      final expected = DateTime(2026, 11, 19, 18, 42, 9, 491, 562);
      expect(parseOrderLocalDateTime(raw), expected);
      expect(formatOrderDateTime(raw), '2026-11-19  18:42');
      expect(formatOrderDateTime('2026-11-19'), '2026-11-19  00:00');
      for (final raw in ['2026-11-19T18:42', '2026-11-19 18:42']) {
        expect(parseOrderLocalDateTime(raw), DateTime(2026, 11, 19, 18, 42));
        expect(formatOrderDateTime(raw), '2026-11-19  18:42');
      }
    },
  );

  test(
    'invalid timestamps are displayed exactly and never normalized to now',
    () {
      for (final raw in [
        '',
        'bad-date',
        '2026-02-30 12:00:00',
        '2026-13-01T12:00:00',
        '2026-11-19 24:00:00',
        '2026-11-19T16:60:00Z',
        '2026-11-19T16:00:00+24:00',
        '2026-11-19 16:41:38\n',
      ]) {
        expect(parseOrderLocalDateTime(raw), isNull);
        expect(formatOrderDateTime(raw), raw);
      }
    },
  );

  final context = Platform.environment['CAVE_TEST_ORDER_TIME_CONTEXT'];
  if (context != null) {
    test('explicit timezone context has independent expected local labels', () {
      expect({'utc_plus_2', 'utc_minus_5'}, contains(context));
      final expectedOffset =
          context == 'utc_plus_2'
              ? const Duration(hours: 2)
              : const Duration(hours: -5);
      expect(DateTime(2026, 11, 19).timeZoneOffset, expectedOffset);
      expect(
        formatOrderDateTime('2026-11-19 16:41:38'),
        context == 'utc_plus_2' ? '2026-11-19  18:41' : '2026-11-19  11:41',
      );
    });
  }
}
