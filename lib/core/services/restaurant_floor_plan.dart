import 'dart:convert';

import 'package:cave_restaurants/core/services/preferences_service.dart';

/// Coordinates in the usable canvas area, independent of window dimensions.
class TablePosition {
  const TablePosition(
    this.x,
    this.y, {
    this.zone = '',
    this.seats = 0,
    this.shape = 'rectangle',
    this.size = 1,
    this.archived = false,
  });
  final double x;
  final double y;
  final String zone, shape;
  final int seats;
  final double size;
  final bool archived;

  TablePosition copyWith({
    double? x,
    double? y,
    String? zone,
    int? seats,
    String? shape,
    double? size,
    bool? archived,
  }) => TablePosition(
    x ?? this.x,
    y ?? this.y,
    zone: zone ?? this.zone,
    seats: seats ?? this.seats,
    shape: shape ?? this.shape,
    size: size ?? this.size,
    archived: archived ?? this.archived,
  );

  TablePosition clamped() => TablePosition(
    x.isFinite ? x.clamp(0.0, 1.0) : 0,
    y.isFinite ? y.clamp(0.0, 1.0) : 0,
    zone: zone.trim().substring(0, zone.trim().length.clamp(0, 60)),
    seats: seats.clamp(0, 30),
    shape:
        ['rectangle', 'square', 'round'].contains(shape) ? shape : 'rectangle',
    size: size.isFinite ? size.clamp(.75, 1.25) : 1,
    archived: archived,
  );

  Map<String, Object> toJson() {
    final p = clamped();
    return {
      'x': p.x,
      'y': p.y,
      'zone': p.zone,
      'seats': p.seats,
      'shape': p.shape,
      'size': p.size,
      'archived': p.archived,
    };
  }
}

/// Layout metadata only. This never renames a table or changes an open bill.
class RestaurantFloorPlan {
  static const preferenceKey = 'restaurant_floor_plan_v1';
  static int? parseCount(String text) {
    const arabic = '٠١٢٣٤٥٦٧٨٩', persian = '۰۱۲۳۴۵۶۷۸۹';
    final normalized =
        text.trim().split('').map((character) {
          final a = arabic.indexOf(character), p = persian.indexOf(character);
          return a >= 0
              ? '$a'
              : p >= 0
              ? '$p'
              : character;
        }).join();
    return int.tryParse(normalized);
  }

  /// Reads may fall back for presentation; writes must never erase a future schema.
  static bool supports(String? raw) {
    if (raw == null) return true;
    try {
      final value = jsonDecode(raw);
      if (value is! Map || value['version'] != 1 || value['tables'] is! Map) {
        return false;
      }
      return (value['tables'] as Map).entries.every((entry) {
        final p = entry.value;
        return entry.key is String &&
            p is Map &&
            p['x'] is num &&
            p['y'] is num &&
            (p['x'] as num).isFinite &&
            (p['y'] as num).isFinite;
      });
    } catch (_) {
      return false;
    }
  }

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
            result[entry.key as String] =
                TablePosition(
                  x,
                  y,
                  zone: p['zone'] is String ? p['zone'] as String : '',
                  seats: p['seats'] is int ? p['seats'] as int : 0,
                  shape:
                      p['shape'] is String ? p['shape'] as String : 'rectangle',
                  size: p['size'] is num ? (p['size'] as num).toDouble() : 1,
                  archived: p['archived'] == true,
                ).clamped();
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
