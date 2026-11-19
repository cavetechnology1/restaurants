import 'package:intl/intl.dart';

/// Reads Order.createdAt for local customer-facing presentation only.
/// Local orders use SQLite datetime('now'): a space-separated UTC timestamp.
/// Zoned ISO values are instants; unzoned ISO T values retain their historical
/// local interpretation. Minute-only historical forms keep that same local
/// interpretation: they are not the SQLite default shape. This is not the saved financial calendar-date policy.
DateTime? parseOrderLocalDateTime(String raw) {
  final match = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})(?:([ T])(\d{2}):(\d{2})(?::(\d{2})(?:\.\d{1,9})?)?(Z|[+-]\d{2}:?\d{2})?)?$',
    caseSensitive: false,
  ).firstMatch(raw);
  if (match == null || match.end != raw.length) {
    return null;
  }
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  if (year < 1 ||
      month < 1 ||
      month > 12 ||
      day < 1 ||
      day > DateTime.utc(year, month + 1, 0).day) {
    return null;
  }
  if (match[5] != null &&
      (int.parse(match[5]!) > 23 ||
          int.parse(match[6]!) > 59 ||
          (match[7] != null && int.parse(match[7]!) > 59))) {
    return null;
  }
  final zone = match[8];
  if (zone != null && zone.toUpperCase() != 'Z') {
    final digits = zone.substring(1).replaceAll(':', '');
    if (int.parse(digits.substring(0, 2)) > 23 ||
        int.parse(digits.substring(2)) > 59) {
      return null;
    }
  }
  final normalized =
      match[4] == ' ' && match[7] != null && zone == null
          ? '${raw.replaceFirst(' ', 'T')}Z'
          : raw;
  return DateTime.tryParse(normalized)?.toLocal();
}

/// Uses the existing order date layout, preserving invalid raw values.
String formatOrderDateTime(String raw) {
  final value = parseOrderLocalDateTime(raw);
  return value == null ? raw : DateFormat('yyyy-MM-dd  HH:mm').format(value);
}
