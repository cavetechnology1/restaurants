import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/core/utils/restaurant.dart';

/// Kitchen tickets, one per kitchen station (shop.restaurant.stations):
/// each goes to that station's printer on this computer (Settings >
/// Hardware), else the kitchen printer, else the receipt printer.
class KitchenTickets {
  KitchenTickets(this._print, [PreferencesService? prefs])
    : _prefs = prefs ?? PreferencesService();

  final PrintService _print;
  final PreferencesService _prefs;

  static String stationPrinterKey(String stationId) =>
      'station_printer_$stationId';

  /// The cloud category of a product on this computer (stations use the
  /// cloud's category ids).
  static Future<String?> cloudCategoryOf(int? productId) async {
    if (productId == null) return null;
    final rows = await AppDatabase.instance.db.rawQuery(
      'SELECT c.cloud_id FROM products p '
      'JOIN categories c ON c.id = p.category_id WHERE p.id = ?',
      [productId],
    );
    return rows.isEmpty ? null : rows.first['cloud_id'] as String?;
  }

  /// Cloud product id -> its cloud category id, for every product on this
  /// computer (the kitchen board's stations).
  static Future<Map<String, String>> cloudCategoriesByProduct() async {
    final rows = await AppDatabase.instance.db.rawQuery(
      'SELECT p.cloud_id AS product, c.cloud_id AS category FROM products p '
      'JOIN categories c ON c.id = p.category_id '
      'WHERE p.cloud_id IS NOT NULL AND c.cloud_id IS NOT NULL',
    );
    return {
      for (final r in rows) '${r['product']}': '${r['category']}',
    };
  }

  /// Prints [lines] for [title] ("Table 4"), split by station. True when
  /// every ticket printed.
  Future<bool> printAll({
    required String title,
    required List<KitchenLine> lines,
    String? note,
    required bool rtl,
    String? preferredPrinterName,
    bool dialogFallback = true,
  }) async {
    final stations = await RestaurantSettings.stations();
    final items = <KitchenItem>[
      for (final l in lines)
        (
          name: l.name,
          qty: l.qty,
          note: l.note ?? '',
          categoryId: await cloudCategoryOf(l.productId),
        ),
    ];
    final kitchen = await _prefs.getString('kitchen_printer_name');
    var ok = true;
    for (final ticket in ticketsByStation(items, stations)) {
      final station = ticket.station;
      final own =
          station == null
              ? null
              : await _prefs.getString(stationPrinterKey(station.id));
      ok &= await _print.printKitchenTicket(
        title: station == null ? title : '$title · ${station.name}',
        lines: [
          for (final l in ticket.lines)
            (qty: l.qty, name: l.name, note: l.note.isEmpty ? null : l.note),
        ],
        note: note,
        rtl: rtl,
        kitchenPrinterName: (own == null || own.isEmpty) ? kitchen : own,
        preferredPrinterName: preferredPrinterName,
        dialogFallback: dialogFallback,
      );
    }
    return ok;
  }
}
