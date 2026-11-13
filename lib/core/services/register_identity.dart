import 'dart:io';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:uuid/uuid.dart';

/// A stable identity for this local register, not an account or a branch.
/// Each register owns its own SQLite database; a shared network database is
/// not a supported coordination mechanism. Cloud registration/authorization
/// remains the server's responsibility.
class RegisterIdentity {
  const RegisterIdentity({required this.id, required this.name});

  final String id;
  final String name;

  /// Preserve old IDs so an upgrade doesn't create another cloud register.
  /// The transaction also prevents simultaneous first syncs generating two IDs.
  static Future<RegisterIdentity> loadOrCreate({String? defaultName}) async {
    return AppDatabase.instance.db.transaction((txn) async {
      Future<String?> read(String key) async {
        final rows = await txn.query(
          'app_settings',
          where: 'key = ?',
          whereArgs: [key],
        );
        return rows.isEmpty ? null : rows.single['value'] as String;
      }

      var id = await read('till_id');
      if (id == null || id.trim().isEmpty) {
        id = 'till-${const Uuid().v4()}';
        await txn.rawInsert(
          'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)',
          ['till_id', id],
        );
      }
      final savedName = await read('till_name');
      final candidate =
          savedName?.trim().isNotEmpty == true
              ? savedName!.trim()
              : (defaultName ?? Platform.localHostname).trim();
      return RegisterIdentity(
        id: id,
        name: candidate.isEmpty ? 'POS' : candidate,
      );
    });
  }
}
