/// Calendar dates exactly as saved, not instants or recovered timezones.
class SavedCalendarDate implements Comparable<SavedCalendarDate> {
  SavedCalendarDate(this.year, this.month, this.day) {
    if (year < 1 ||
        year > 9999 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > _daysInMonth(year, month)) {
      throw ArgumentError('Invalid saved Gregorian calendar date');
    }
  }
  final int year, month, day;

  factory SavedCalendarDate.fromDateTime(DateTime value) =>
      SavedCalendarDate(value.year, value.month, value.day);

  String get key =>
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

  // UTC here is only calendar arithmetic, never an interpretation of a record.
  SavedCalendarDate shiftDays(int count) {
    final value = DateTime.utc(year, month, day + count);
    return SavedCalendarDate(value.year, value.month, value.day);
  }

  /// Picker presentation only. Never use this value as an SQL instant bound.
  DateTime toLocalDateTime() => DateTime(year, month, day);

  @override
  int compareTo(SavedCalendarDate other) => key.compareTo(other.key);
  @override
  bool operator ==(Object other) =>
      other is SavedCalendarDate &&
      year == other.year &&
      month == other.month &&
      day == other.day;
  @override
  int get hashCode => Object.hash(year, month, day);
  @override
  String toString() => key;
}

int _daysInMonth(int year, int month) => switch (month) {
  2 => year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28,
  4 || 6 || 9 || 11 => 30,
  _ => 31,
};

/// Inclusive chosen dates represented by half-open, sortable day-key bounds.
class SavedDateRange {
  SavedDateRange({required this.start, required this.end})
    : endExclusive = end.shiftDays(1) {
    if (start.compareTo(end) > 0) {
      throw ArgumentError('Saved calendar range is reversed');
    }
  }
  final SavedCalendarDate start, end, endExclusive;

  factory SavedDateRange.fromDateTimes(DateTime start, DateTime end) =>
      SavedDateRange(
        start: SavedCalendarDate.fromDateTime(start),
        end: SavedCalendarDate.fromDateTime(end),
      );

  /// Today is the device's displayed civil date, captured once by the caller.
  factory SavedDateRange.trailingDays(DateTime today, int count) {
    if (count < 1) throw ArgumentError.value(count, 'count');
    final end = SavedCalendarDate.fromDateTime(today);
    return SavedDateRange(start: end.shiftDays(1 - count), end: end);
  }

  int get dateCount =>
      DateTime.utc(
        end.year,
        end.month,
        end.day,
      ).difference(DateTime.utc(start.year, start.month, start.day)).inDays +
      1;

  bool contains(SavedCalendarDate date) =>
      date.compareTo(start) >= 0 && date.compareTo(endExclusive) < 0;
  @override
  bool operator ==(Object other) =>
      other is SavedDateRange && start == other.start && end == other.end;
  @override
  int get hashCode => Object.hash(start, end);
}

/// A valid date-only, SQLite timestamp or ISO timestamp's original date.
/// A missing suffix is unknown timezone provenance, not evidence of UTC/local.
class SavedRecordDate {
  const SavedRecordDate({required this.date, required this.hasExplicitOffset});
  final SavedCalendarDate date;
  final bool hasExplicitOffset;

  static final _syntax = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(Z|[+-]\d{2}:\d{2})?)?$',
  );

  /// Validates the entire original value. No trim, normalization, conversion,
  /// zone inference, fallback-to-now or modification of the stored string.
  /// Numeric offsets have hours 00..23 and minutes 00..59; no named zone is
  /// inferred. Fractions preserve the date regardless of digit count.
  static SavedRecordDate? tryParse(Object? raw) {
    if (raw is! String) return null;
    final match = _syntax.firstMatch(raw);
    // RegExp $ can match before a terminal newline. Require complete coverage.
    if (match == null || match.end != raw.length) return null;
    final year = int.parse(match[1]!);
    final month = int.parse(match[2]!);
    final day = int.parse(match[3]!);
    if (year < 1 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > _daysInMonth(year, month)) {
      return null;
    }
    if (match[4] != null &&
        (int.parse(match[4]!) > 23 ||
            int.parse(match[5]!) > 59 ||
            int.parse(match[6]!) > 59)) {
      return null;
    }
    final offset = match[7];
    if (offset != null &&
        offset != 'Z' &&
        (int.parse(offset.substring(1, 3)) > 23 ||
            int.parse(offset.substring(4, 6)) > 59)) {
      return null;
    }
    return SavedRecordDate(
      date: SavedCalendarDate(year, month, day),
      hasExplicitOffset: offset != null,
    );
  }
}
