import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Read only the existing language before the first Flutter frame. This never
/// creates, migrates, seeds or repairs a shop database; normal startup owns that.
Future<Locale> loadStartupLocale() async {
  Database? db;
  try {
    final root = await getApplicationSupportDirectory();
    var file = File(p.join(root.path, 'cave_restaurants.db'));
    if (!await file.exists()) {
      file = File(p.join(root.path, 'restaurants_legacy_disabled.db'));
      if (!await file.exists()) return const Locale('en');
    }
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(
      file.path,
      options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
    );
    await db.execute('PRAGMA busy_timeout = 100');
    final rows = await db.query(
      'app_settings',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['locale'],
    );
    return startupLocale(rows.isEmpty ? null : rows.first['value']);
  } catch (_) {
    return const Locale('en'); // The POS's existing first-run default.
  } finally {
    try {
      await db?.close();
    } catch (_) {
      /* A read failure must still reach localized recovery. */
    }
  }
}

Locale startupLocale(Object? value) =>
    value == 'ar' ? const Locale('ar') : const Locale('en');
