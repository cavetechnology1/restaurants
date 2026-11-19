import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/catalog_snapshot_acknowledger.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE catalog(id INTEGER PRIMARY KEY,name TEXT,cloud_id TEXT,sync_status TEXT)',
          );
        },
      ),
    );
    await db.insert('catalog', {
      'id': 1,
      'name': 'Original',
      'cloud_id': null,
      'sync_status': 'pending',
    });
  });
  tearDown(() async => db.close());
  Future<Map<String, Object?>> snapshot() async =>
      (await db.query('catalog')).single;
  test(
    'exact saved catalog snapshot acknowledges once in the same SQLite transaction',
    () async {
      final saved = await snapshot();
      expect(await acknowledgeCatalogSnapshot(db, 'catalog', 1, saved), true);
      expect((await snapshot())['sync_status'], 'synced');
    },
  );
  test(
    'concurrent catalog edit retains pending work and its current value',
    () async {
      final saved = await snapshot();
      await db.update('catalog', {'name': 'Edited while uploading'});
      expect(await acknowledgeCatalogSnapshot(db, 'catalog', 1, saved), false);
      expect((await snapshot())['name'], 'Edited while uploading');
      expect((await snapshot())['sync_status'], 'pending');
    },
  );
  test('mapping-only cloud identity is the sole snapshot exemption', () async {
    final saved = await snapshot();
    await db.update('catalog', {'cloud_id': 'mapped'});
    expect(await acknowledgeCatalogSnapshot(db, 'catalog', 1, saved), true);
    expect((await snapshot())['cloud_id'], 'mapped');
    await db.update('catalog', {'sync_status': 'pending', 'name': 'Changed'});
    expect(await acknowledgeCatalogSnapshot(db, 'catalog', 1, saved), false);
  });
  test('missing catalog row is not recreated or acknowledged', () async {
    final saved = await snapshot();
    await db.delete('catalog');
    expect(await acknowledgeCatalogSnapshot(db, 'catalog', 1, saved), false);
    expect(await db.query('catalog'), isEmpty);
  });
  test('SQLite failure leaves the original pending row unchanged', () async {
    final saved = await snapshot();
    await db.execute(
      "CREATE TRIGGER refuse_ack BEFORE UPDATE ON catalog BEGIN SELECT RAISE(ABORT,'synthetic failure'); END",
    );
    await expectLater(
      acknowledgeCatalogSnapshot(db, 'catalog', 1, saved),
      throwsA(isA<DatabaseException>()),
    );
    expect(await snapshot(), saved);
  });
}
