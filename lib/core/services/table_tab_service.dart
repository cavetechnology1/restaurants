import 'table_operation_queue.dart';
import 'dart:convert';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/utils/restaurant.dart';
import 'package:cave_restaurants/core/utils/money.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';

/// Table ordering settings. The cloud list (shop.restaurant, set on the
/// web or mobile) wins when there is one; a computer that isn't linked can
/// keep its own list.
class RestaurantSettings {
  static const _kCloudEnabled = 'restaurant_enabled';
  static const _kCloudTables = 'restaurant_tables';
  static const _kLocalTables = 'restaurant_local_tables';
  static const _kServiceCharge = 'restaurant_service_charge';
  static const _kQuickNotes = 'restaurant_quick_notes';
  static const _kStations = 'restaurant_stations';
  static const _kAutoPrint = 'restaurant_auto_print';

  /// Saves the cloud's settings (shop.restaurant, set on the web or phone).
  static Future<void> saveCloud({
    required bool enabled,
    required List<String> tables,
    double serviceChargePercent = 0,
    List<String> quickNotes = const [],
    List<Map<String, dynamic>> stations = const [],
    bool autoPrint = false,
  }) async {
    final prefs = PreferencesService();
    await prefs.setString(_kCloudEnabled, enabled ? '1' : '0');
    await prefs.setString(_kCloudTables, jsonEncode(tables));
    await prefs.setString(_kServiceCharge, '$serviceChargePercent');
    await prefs.setString(_kQuickNotes, jsonEncode(quickNotes));
    await prefs.setString(_kStations, jsonEncode(stations));
    await prefs.setString(_kAutoPrint, autoPrint ? '1' : '0');
  }

  /// The service charge on table bills, in percent (0 = none).
  static Future<double> serviceChargePercent() async =>
      double.tryParse(
        await PreferencesService().getString(_kServiceCharge) ?? '',
      ) ??
      0;

  /// One-tap notes for a line ("No onions").
  static Future<List<String>> quickNotes() => _list(_kQuickNotes);

  /// Kitchen stations (grill, bar...) and the categories they make.
  static Future<List<KitchenStation>> stations() async {
    try {
      final raw = await PreferencesService().getString(_kStations);
      if (raw == null || raw.isEmpty) return const [];
      return [
        for (final s in jsonDecode(raw) as List)
          KitchenStation.fromMap(Map<String, dynamic>.from(s as Map)),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// The shop prints new orders in the kitchen (on print-station tills).
  static Future<bool> autoPrint() async =>
      (await PreferencesService().getString(_kAutoPrint)) == '1';

  static Future<void> saveLocal(List<String> tables) =>
      PreferencesService().setString(_kLocalTables, jsonEncode(tables));

  static Future<List<String>> _list(String key) async {
    try {
      final raw = await PreferencesService().getString(key);
      if (raw == null || raw.isEmpty) return const [];
      return (jsonDecode(raw) as List).map((e) => '$e').toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> cloudEnabled() async =>
      (await PreferencesService().getString(_kCloudEnabled)) == '1';

  /// The tables to show: the cloud's when table ordering is on there,
  /// otherwise this computer's own list.
  static Future<List<String>> tables() async {
    if (await cloudEnabled()) {
      final cloud = await _list(_kCloudTables);
      if (cloud.isNotEmpty) return cloud;
    }
    return _list(_kLocalTables);
  }

  static Future<List<String>> localTables() => _list(_kLocalTables);
}

/// "1-12" -> ['1', ..., '12']; anything else is one name (same as the web).
List<String> expandTableRange(String text) {
  final m = RegExp(r'^(\d{1,3})\s*[-–]\s*(\d{1,3})$').firstMatch(text.trim());
  if (m == null) return text.trim().isEmpty ? const [] : [text.trim()];
  final a = int.parse(m[1]!), b = int.parse(m[2]!);
  if (b < a || b - a >= 200) return const [];
  return [for (var i = a; i <= b; i++) '$i'];
}

/// A table's open bill, as shown on the Tables screen.
class TableTabSummary {
  const TableTabSummary({
    required this.table,
    required this.total,
    required this.items,
    required this.openedAt,
  });
  final String table;
  final double total;
  final double items;
  final DateTime? openedAt;
}

/// One line still to send to the kitchen.
class KitchenLine {
  const KitchenLine(this.qty, this.name, {this.note, this.productId});
  final double qty;
  final String name;
  final String? note;

  /// The product on this computer (for its kitchen station).
  final int? productId;
}

/// Open bills per table, on this computer (works offline). The bill is
/// the cart's lines; `sent` remembers how much of each product already
/// went to the kitchen, so a kitchen ticket only has what's new.
class TableTabService {
  final _db = AppDatabase.instance;
  static final _operations = TableOperationQueue();

  Future<T> exclusive<T>(String table, Future<T> Function() operation) =>
      _operations.run(table, operation);
  int generation(String table) => _operations.epoch(table);
  Future<void> flush(String table) => _operations.flush(table);
  void invalidatePendingWrites(String table) =>
      _operations.invalidatePendingWrites(table);

  Future<List<CartItem>> load(String table) =>
      exclusive(table, () => _loadNow(table));
  Future<void> save(String table, List<CartItem> items) {
    final snapshot = List<CartItem>.unmodifiable(items);
    final epoch = _operations.epoch(table);
    return exclusive(table, () async {
      if (epoch != _operations.epoch(table)) return;
      await _saveNow(table, snapshot);
    });
  }

  Future<Map<String, TableTabSummary>> openTabs() async {
    final rows = await _db.db.query('table_tabs');
    final profile = await _db.db.query(
      'shop_profile',
      columns: ['base_currency'],
      limit: 1,
    );
    final base = profile.firstOrNull?['base_currency'] as String? ?? 'USD';
    final currencies = await _db.db.query(
      'currencies',
      where: 'code=?',
      whereArgs: [base],
    );
    final precision = MoneyPrecision(
      (currencies.firstOrNull?['decimal_places'] as int?) ??
          currencyPreset(base)?.decimalPlaces ??
          2,
    );
    final out = <String, TableTabSummary>{};
    for (final r in rows) {
      final items = _decodeItems(r['items'] as String?);
      if (items.isEmpty) continue;
      final table = r['table_name'] as String;
      out[table] = TableTabSummary(
        table: table,
        total: precision.value(
          items.fold<int>(
            0,
            (sum, item) => sum + precision.units(item.lineTotal),
          ),
        ),
        items: items.fold(0, (a, i) => a + i.qty),
        openedAt: DateTime.tryParse('${r['opened_at']}Z')?.toLocal(),
      );
    }
    return out;
  }

  /// The bill's lines with today's products (missing products are dropped).
  Future<List<CartItem>> _loadNow(String table) async {
    final rows = await _db.db.query(
      'table_tabs',
      where: 'table_name = ?',
      whereArgs: [table],
    );
    if (rows.isEmpty) return const [];
    final saved = _decodeItems(rows.first['items'] as String?);
    final out = <CartItem>[];
    for (final s in saved) {
      final p = await _db.db.query(
        'products',
        where: 'id = ?',
        whereArgs: [s.productId],
      );
      if (p.isEmpty) {
        throw StateError('Table bill contains an unavailable product');
      }
      out.add(
        CartItem(
          product: ProductEntity.fromMap(p.first),
          qty: s.qty,
          unitPrice: s.unitPrice,
          discount: s.discount,
          note: s.note,
          kitchenLineId: s.kitchenLineId,
        ),
      );
    }
    // Reads must not adopt kitchen identities: a legacy immutable checkout
    // request may still reference this exact null-ID table snapshot.
    return out;
  }

  Future<void> _saveNow(String table, List<CartItem> items) async {
    if (items.isEmpty) {
      // Keep nothing for an empty bill (but remember what was sent until
      // the table is paid or cleared).
      await _db.db.update(
        'table_tabs',
        {'items': '[]', 'updated_at': DateTime.now().toIso8601String()},
        where: 'table_name = ?',
        whereArgs: [table],
      );
      return;
    }
    final encoded = jsonEncode([
      for (final i in items)
        {
          'productId': i.product.id,
          'name': i.product.name,
          'qty': i.qty,
          'unitPrice': i.unitPrice,
          'discount': i.discount,
          if (i.note != null) 'note': i.note,
          if (i.kitchenLineId != null) 'kitchenLineId': i.kitchenLineId,
        },
    ]);
    final updated = await _db.db.update(
      'table_tabs',
      {'items': encoded, 'updated_at': DateTime.now().toIso8601String()},
      where: 'table_name = ?',
      whereArgs: [table],
    );
    if (updated == 0) {
      await _db.db.insert('table_tabs', {
        'table_name': table,
        'items': encoded,
      });
    }
  }

  /// What's new since the last kitchen ticket (pure, for tests).
  static List<KitchenLine> newSince(
    List<CartItem> items,
    Map<String, double> sent,
  ) => [
    for (final i in items)
      if (i.qty - (sent['${i.product.id}'] ?? 0) > 0.0001)
        KitchenLine(
          i.qty - (sent['${i.product.id}'] ?? 0),
          i.product.name,
          note: i.note,
          productId: i.product.id,
        ),
  ];

  /// Lines not sent to the kitchen yet.
  Future<List<KitchenLine>> unsent(String table, List<CartItem> items) async =>
      newSince(items, await _sent(table));

  Future<void> markSent(
    String table,
    List<CartItem> items, {
    int? expectedGeneration,
  }) {
    final snapshot = List<CartItem>.unmodifiable(items);
    final epoch = expectedGeneration ?? _operations.epoch(table);
    return exclusive(table, () async {
      if (epoch != _operations.epoch(table)) return;
      final current = await _loadNow(table);
      if (current.isEmpty) {
        if (expectedGeneration != null) return;
        await _saveNow(table, snapshot);
      }
      final items = snapshot;
      await _db.db.update(
        'table_tabs',
        {
          'sent': jsonEncode({for (final i in items) '${i.product.id}': i.qty}),
        },
        where: 'table_name = ?',
        whereArgs: [table],
      );
    });
  }

  /// Adds lines to a table's bill that already went to the kitchen (e.g. a
  /// QR order printed as it was added), keeping the rest of the bill's
  /// "not sent yet" lines as they are.
  Future<void> addSentLines(String table, List<CartItem> add) =>
      exclusive(table, () async {
        final items = [...await _loadNow(table)];
        final sent = Map<String, double>.of(await _sent(table));
        for (final a in add) {
          final i = items.indexWhere((x) => x.product.id == a.product.id);
          if (i >= 0) {
            items[i] = items[i].copyWith(qty: items[i].qty + a.qty);
          } else {
            items.add(a);
          }
          sent['${a.product.id}'] = (sent['${a.product.id}'] ?? 0) + a.qty;
        }
        await _saveNow(table, items);
        await _db.db.update(
          'table_tabs',
          {'sent': jsonEncode(sent)},
          where: 'table_name = ?',
          whereArgs: [table],
        );
      });

  /// Part of the bill was paid (split by items): [rest] stays on the
  /// table, and what went to the kitchen is kept for what's left.
  Future<void> keepRest(String table, List<CartItem> rest) =>
      exclusive(table, () async {
        final sent = await _sent(table);
        await _saveNow(table, rest);
        await _db.db.update(
          'table_tabs',
          {'sent': jsonEncode(restSent(sent, rest))},
          where: 'table_name = ?',
          whereArgs: [table],
        );
      });

  /// What still counts as sent to the kitchen once only [rest] is left on
  /// the bill (pure, for tests).
  static Map<String, double> restSent(
    Map<String, double> sent,
    List<CartItem> rest,
  ) => {
    for (final i in rest)
      if ((sent['${i.product.id}'] ?? 0) > 0)
        '${i.product.id}':
            (sent['${i.product.id}']! < i.qty
                ? sent['${i.product.id}']!
                : i.qty),
  };

  /// Splits [items] into what's paid now ([take]: product id -> qty) and
  /// what stays on the table (pure, for tests).
  static ({List<CartItem> now, List<CartItem> rest}) splitByItems(
    List<CartItem> items,
    Map<int, double> take,
  ) {
    final now = <CartItem>[];
    final rest = <CartItem>[];
    for (final i in items) {
      final t = (take[i.product.id] ?? 0).clamp(0, i.qty).toDouble();
      // A line's discount is shared by quantity.
      final per = i.qty > 0 ? i.discount / i.qty : 0.0;
      if (t > 0) now.add(i.copyWith(qty: t, discount: per * t));
      if (i.qty - t > 0.0001) {
        rest.add(i.copyWith(qty: i.qty - t, discount: per * (i.qty - t)));
      }
    }
    return (now: now, rest: rest);
  }

  static ({List<CartItem> now, List<CartItem> rest}) splitByLineIds(
    List<CartItem> items,
    Map<String, double> take,
  ) {
    final now = <CartItem>[];
    final rest = <CartItem>[];
    for (final i in items) {
      final t = (take[i.kitchenLineId] ?? 0).clamp(0, i.qty).toDouble();
      // A line's discount is shared by quantity.
      final per = i.qty > 0 ? i.discount / i.qty : 0.0;
      if (t > 0) now.add(i.copyWith(qty: t, discount: per * t));
      if (i.qty - t > 0.0001) {
        rest.add(i.copyWith(qty: i.qty - t, discount: per * (i.qty - t)));
      }
    }
    return (now: now, rest: rest);
  }

  /// The table is paid (or cleared): its bill is gone.
  Future<void> close(String table) => exclusive(table, () async {
    await _db.db.delete(
      'table_tabs',
      where: 'table_name = ?',
      whereArgs: [table],
    );
    invalidatePendingWrites(table);
  });

  Future<Map<String, double>> _sent(String table) async {
    final rows = await _db.db.query(
      'table_tabs',
      columns: ['sent'],
      where: 'table_name = ?',
      whereArgs: [table],
    );
    if (rows.isEmpty) return const {};
    try {
      return (jsonDecode(rows.first['sent'] as String? ?? '{}') as Map).map(
        (k, v) => MapEntry('$k', (v as num).toDouble()),
      );
    } catch (_) {
      return const {};
    }
  }

  static List<_Saved> _decodeItems(String? raw) {
    try {
      return [
        for (final e in jsonDecode(raw ?? '[]') as List)
          _Saved(
            (e['productId'] as num).toInt(),
            (e['qty'] as num).toDouble(),
            (e['unitPrice'] as num).toDouble(),
            (e['discount'] as num?)?.toDouble() ?? 0,
            e['note'] as String?,
            e['kitchenLineId'] as String?,
          ),
      ];
    } catch (_) {
      return const [];
    }
  }
}

class _Saved {
  const _Saved(
    this.productId,
    this.qty,
    this.unitPrice,
    this.discount,
    this.note,
    this.kitchenLineId,
  );
  final int productId;
  final double qty;
  final double unitPrice;
  final double discount;
  final String? note;
  final String? kitchenLineId;
  double get lineTotal => unitPrice * qty - discount;
}
