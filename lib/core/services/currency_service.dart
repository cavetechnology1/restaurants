import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';

class CurrencyService {
  final _db = AppDatabase.instance;

  Future<List<CurrencyEntity>> listCurrencies() async {
    final rows = await _db.db.query('currencies', orderBy: 'code');
    return rows.map(CurrencyEntity.fromMap).toList();
  }

  Future<CurrencyEntity?> getByCode(String code) async {
    final rows = await _db.db.query(
      'currencies',
      where: 'code = ?',
      whereArgs: [code],
    );
    return rows.isEmpty ? null : CurrencyEntity.fromMap(rows.first);
  }

  Future<void> upsert(CurrencyEntity c) async {
    await _db.db.insert(
      'currencies',
      c.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> delete(String code) async {
    await _db.db.delete('currencies', where: 'code = ?', whereArgs: [code]);
  }

  /// Whether any past order was denominated in [code]. Unlike products
  /// (a real foreign key), orders/order_tenders have no FK on currency_code
  /// - a sale must never be blocked or rewritten by an unrelated currency
  /// list edit, so deleting an already-used currency is allowed, but the
  /// caller should warn: reprinting/viewing that old receipt afterward
  /// falls back to an unconverted, mislabeled amount (see currency_utils.
  /// dart's convertAmount) since the currency it was priced in is gone.
  Future<bool> isUsedByPastOrders(String code) async {
    final rows = await _db.db.rawQuery(
      'SELECT 1 FROM orders WHERE currency_code = ? LIMIT 1',
      [code],
    );
    return rows.isNotEmpty;
  }

  Future<String> baseCurrency() async {
    final rows = await _db.db.query('shop_profile', columns: ['base_currency']);
    return rows.first['base_currency'] as String;
  }

  /// Convert [amount] from [fromCode] to [toCode] using stored rates.
  Future<double> convert(double amount, String fromCode, String toCode) async {
    if (fromCode == toCode) return amount;
    final from = await getByCode(fromCode);
    final to = await getByCode(toCode);
    if (from == null || to == null) return amount;
    // Convert via base: amount in base = amount / from.rateToBase
    // then amount in target = amountInBase * to.rateToBase
    return (amount / from.rateToBase) * to.rateToBase;
  }
}
