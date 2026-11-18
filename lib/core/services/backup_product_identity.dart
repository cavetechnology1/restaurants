import 'isolated_beta_runtime.dart';
import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// An accidental cross-product import boundary, not a signature or proof of origin.
/// Neither a filename, a ZIP label nor shared SQLite tables identify a till.
abstract final class BackupProductIdentity {
  static const metadataFormat =
      IsolatedBetaRuntime.enabled
          ? 'cave-restaurants-beta-backup-metadata'
          : 'cave-restaurants-backup-metadata';
  static const archiveFormat =
      IsolatedBetaRuntime.enabled
          ? 'cave-restaurants-beta-backup'
          : 'cave-restaurants-backup';
  static const format = 'cave-restaurants-backup-metadata';
  static const appId = 'technology.cave.restaurants';
  static const appName = 'Cave Restaurants';
  static const unknown = 'BACKUP_PRODUCT_UNIDENTIFIED';
  static const mismatch = 'BACKUP_PRODUCT_MISMATCH';

  static void requireMatching(Object? value) {
    if (IsolatedBetaRuntime.enabled) {
      if (value is! Map ||
          value['format'] != metadataFormat ||
          value['version'] is! int ||
          value['version'] != 1 ||
          value['appName'] != 'Cave Restaurants Beta' ||
          value['appId'] != 'technology.cave.restaurants.beta') {
        throw const FormatException(mismatch);
      }
      return;
    }
    if (value is! Map ||
        value['format'] != format ||
        value['version'] is! int ||
        value['version'] != 1 ||
        !{appName, 'cave_restaurants'}.contains(value['appName']) ||
        // Older fallback metadata predates PackageInfo, so appId may be
        // absent. Windows PackageInfo used the executable internal name.
        (value.containsKey('appId') &&
            !{appId, 'cave_restaurants'}.contains(value['appId']))) {
      throw const FormatException(mismatch);
    }
  }

  static Future<Map<String, dynamic>?> readEmbedded(
    Database db, {
    bool allowMissing = false,
  }) async {
    final objects = await db.rawQuery(
      "SELECT type FROM sqlite_master WHERE name = 'backup_metadata' COLLATE NOCASE",
    );
    if (objects.isEmpty) {
      if (allowMissing) return null;
      throw const FormatException(unknown);
    }
    if (objects.length != 1 || objects.single['type'] != 'table') {
      throw const FormatException(mismatch);
    }
    final rows = await db.query('backup_metadata', limit: 2);
    if (rows.length != 1 ||
        rows.single['id'] != 1 ||
        rows.single['metadata_json'] is! String) {
      throw const FormatException(mismatch);
    }
    Object? metadata;
    try {
      metadata = jsonDecode(rows.single['metadata_json'] as String);
    } on FormatException {
      throw const FormatException(mismatch);
    }
    requireMatching(metadata);
    return metadata as Map<String, dynamic>;
  }
}
