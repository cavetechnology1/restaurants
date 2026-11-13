import 'dart:convert';

import 'package:cave_restaurants/core/services/preferences_service.dart';

/// Coordinates in the usable canvas area, independent of window dimensions.
class TablePosition {
  const TablePosition(this.x, this.y);
  final double x;
  final double y;

  TablePosition clamped() => TablePosition(
    x.isFinite ? x.clamp(0.0, 1.0) : 0,
    y.isFinite ? y.clamp(0.0, 1.0) : 0,
  );

  Map<String, double> toJson() => {'x': clamped().x, 'y': clamped().y};
}

/// Layout metadata only. This never renames a table or changes an open bill.
class RestaurantFloorPlan {
  static const preferenceKey = 'restaurant_floor_plan_v1';
  static Map<String, TablePosition> decode(String? raw) {
    if (raw == null) return {};
    try {
      final value = jsonDecode(raw);
      if (value is! Map || value['version'] != 1 || value['tables'] is! Map) {
        return {};
      }
      final result = <String, TablePosition>{};
      for (final entry in (value['tables'] as Map).entries) {
        final p = entry.value;
        if (entry.key is String && p is Map && p['x'] is num && p['y'] is num) {
          final x = (p['x'] as num).toDouble();
          final y = (p['y'] as num).toDouble();
          if (x.isFinite && y.isFinite) {
            result[entry.key as String] = TablePosition(x, y).clamped();
          }
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  static String encode(Map<String, TablePosition> positions) => jsonEncode({
    'version': 1,
    'tables': positions.map((name, p) => MapEntry(name, p.toJson())),
  });

  static Future<Map<String, TablePosition>> load() async =>
      decode(await PreferencesService().getString(preferenceKey));

  static Future<void> save(Map<String, TablePosition> positions) =>
      PreferencesService().setString(preferenceKey, encode(positions));

  static TablePosition defaultPosition(int index, int total) {
    const columns = 4;
    final rows = (total / columns).ceil();
    return TablePosition(
      (index % columns) / (columns - 1),
      rows <= 1 ? 0 : (index ~/ columns) / (rows - 1),
    );
  }
}
