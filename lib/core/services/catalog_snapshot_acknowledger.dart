import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;

/// Exact retained catalog ACK transaction, independent of auth/provider/transport.
Future<bool> acknowledgeCatalogSnapshot(
  Database database,
  String table,
  Object id,
  Map<String, Object?> snapshot, {
  String key = 'id',
}) => database.transaction((tx) async {
  final current = await tx.query(table, where: '$key=?', whereArgs: [id]);
  if (current.isEmpty) return false;
  final matches = snapshot.entries.every(
    (e) => e.key == 'cloud_id' || current.single[e.key] == e.value,
  );
  if (!matches) return false;
  await tx.update(
    table,
    {'sync_status': 'synced'},
    where: '$key=?',
    whereArgs: [id],
  );
  return true;
});
