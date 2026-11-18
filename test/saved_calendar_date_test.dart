import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/utils/saved_calendar_date.dart';

void main() {
  for (final value in <String>[
    '2024-02-29',
    '2026-11-18 00:00:00',
    '2026-11-18T12:34:56',
    '2026-11-18T23:59:59.999999999Z',
    '2026-11-18 12:34:56.1+05:45',
    '2026-11-18T12:34:56-03:30',
    '2026-11-18T12:34:56+23:59',
  ]) {
    test('strict supported saved date $value', () {
      final result = SavedRecordDate.tryParse(value)!;
      expect(result.date.key, value.substring(0, 10));
      expect(
        result.hasExplicitOffset,
        value.endsWith('Z') || RegExp(r'[+-]\d{2}:\d{2}$').hasMatch(value),
      );
    });
  }
  for (final raw in <Object?>[
    null,
    42,
    '',
    'bad-date',
    '0000-01-01',
    '1900-02-29',
    '2026-02-29',
    '2026-02-30',
    '2026-04-31',
    '2026-13-01',
    '2026-00-10',
    '2026-11-00',
    '2026-11-18T24:00:00',
    '2026-11-18T12:60:00',
    '2026-11-18T12:00:60',
    '2026-11-18T12:00:00+24:00',
    '2026-11-18T12:00:00+00:60',
    '2026-11-18T12:00:00.',
    '2026-11-18T12:00:00.1junk',
    '2026-11-18T12:00',
    '2026-11-18Z',
    '2026-11-18T12:00:00+0200',
    ' 2026-11-18',
    '2026-11-18 ',
    '2026-11-18\n',
  ]) {
    test(
      'invalid or unsupported saved date ${raw.toString().replaceAll('\n', r'\n')}',
      () {
        expect(SavedRecordDate.tryParse(raw), isNull);
      },
    );
  }
  test('equal instants keep different original written dates', () {
    const a = '2026-11-18T23:30:00Z';
    const b = '2026-11-19T01:30:00+02:00';
    expect(DateTime.parse(a), DateTime.parse(b));
    expect(SavedRecordDate.tryParse(a)!.date.key, '2026-11-18');
    expect(SavedRecordDate.tryParse(b)!.date.key, '2026-11-19');
  });
  test('naive gap and fold wall times do not invent timezone conversion', () {
    for (final raw in [
      '2026-03-08T02:30:00',
      '2026-11-01T01:30:00',
      '2026-10-04T02:15:00',
    ]) {
      final parsed = SavedRecordDate.tryParse(raw)!;
      expect(parsed.date.key, raw.substring(0, 10));
      expect(parsed.hasExplicitOffset, isFalse);
    }
  });
  test('half-open successor uses Gregorian components across rollovers', () {
    for (final pair in [
      ('2024-02-28', '2024-02-29'),
      ('2024-02-29', '2024-03-01'),
      ('1900-02-28', '1900-03-01'),
      ('2000-02-28', '2000-02-29'),
      ('2026-11-30', '2026-12-01'),
      ('2026-12-31', '2027-01-01'),
      ('2026-03-08', '2026-03-09'),
      ('2026-11-01', '2026-11-02'),
      ('2026-10-04', '2026-10-05'),
    ]) {
      final start = SavedRecordDate.tryParse(pair.$1)!.date;
      final range = SavedDateRange(start: start, end: start);
      expect(range.endExclusive.key, pair.$2);
      expect(range.contains(start), isTrue);
      expect(range.contains(range.endExclusive), isFalse);
      expect(range.dateCount, 1);
    }
  });
  test('7 and 30 windows count displayed civil dates not elapsed hours', () {
    for (final displayed in [
      DateTime(2026, 3, 10, 23, 59),
      DateTime.utc(2026, 3, 10, 23, 59),
    ]) {
      final seven = SavedDateRange.trailingDays(displayed, 7);
      final thirty = SavedDateRange.trailingDays(displayed, 30);
      expect(seven.start.key, '2026-03-04');
      expect(seven.end.key, '2026-03-10');
      expect(seven.endExclusive.key, '2026-03-11');
      expect(seven.dateCount, 7);
      expect(thirty.start.key, '2026-02-09');
      expect(thirty.dateCount, 30);
    }
  });
  test('range values compare by inclusive date endpoints', () {
    final a = SavedDateRange.fromDateTimes(
      DateTime(2026, 11, 18, 23),
      DateTime(2026, 11, 19, 1),
    );
    final b = SavedDateRange.fromDateTimes(
      DateTime.utc(2026, 11, 18),
      DateTime.utc(2026, 11, 19),
    );
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a.start.toLocalDateTime(), DateTime(2026, 11, 18));
  });
  test('invalid ranges and nonrepresentable successor reject explicitly', () {
    expect(() => SavedCalendarDate(2026, 2, 30), throwsArgumentError);
    expect(() => SavedCalendarDate(10000, 1, 1), throwsArgumentError);
    expect(
      () => SavedDateRange.trailingDays(DateTime(2026), 0),
      throwsArgumentError,
    );
    expect(
      () => SavedDateRange(
        start: SavedCalendarDate(2026, 2, 2),
        end: SavedCalendarDate(2026, 2, 1),
      ),
      throwsArgumentError,
    );
    expect(
      () => SavedDateRange(
        start: SavedCalendarDate(9999, 12, 31),
        end: SavedCalendarDate(9999, 12, 31),
      ),
      throwsArgumentError,
    );
  });
}
