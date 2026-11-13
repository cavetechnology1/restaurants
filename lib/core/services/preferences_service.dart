import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Persists user preferences to SQLite (settings key-value table).
class PreferencesService {
  final _db = AppDatabase.instance;

  /// Ensure the settings table exists (called once at startup).
  Future<void> ensureTable() async {
    await _db.db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  Future<String?> getString(String key) async {
    final rows = await _db.db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: [key],
    );
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<void> setString(String key, String value) async {
    await _db.db.insert('app_settings', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<double?> getDouble(String key) async {
    final s = await getString(key);
    return s == null ? null : double.tryParse(s);
  }

  Future<void> setDouble(String key, double value) async {
    await setString(key, value.toString());
  }

  Future<bool?> getBool(String key) async {
    final s = await getString(key);
    return s == null ? null : s == 'true';
  }

  Future<void> setBool(String key, bool value) async {
    await setString(key, value.toString());
  }

  Future<int?> getInt(String key) async {
    final s = await getString(key);
    return s == null ? null : int.tryParse(s);
  }

  Future<void> setInt(String key, int value) async {
    await setString(key, value.toString());
  }
}
