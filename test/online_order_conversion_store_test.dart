import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/core/services/online_order_conversion_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory temp;
  late Database db;
  late OnlineOrderConversionStore store;
  const snapshot = <String, Object?>{
    'version': 'v1',
    'status': 'pending',
    'stockApplied': true,
    'currency': 'USD',
    'items': [
      {'productId': 'p1', 'quantity': 2, 'unitPrice': 5},
    ],
  };
  setUp(() async {
    sqfliteFfiInit();
    temp = await Directory.systemTemp.createTemp('conversion_test_');
    db = await databaseFactoryFfi.openDatabase('${temp.path}/test.db');
    store = OnlineOrderConversionStore(db);
    await db.execute('CREATE TABLE orders (id INTEGER PRIMARY KEY)');
    await db.execute(
      'CREATE TABLE products (id INTEGER PRIMARY KEY, stock INTEGER)',
    );
    await db.insert('products', {'id': 1, 'stock': 8});
  });
  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  Future<OnlineOrderConversionIntent> stage({
    String shop = 's1',
    Map<String, Object?> source = snapshot,
  }) => store.stage(shopId: shop, sourceOrderId: 'o1', sourceSnapshot: source);

  test(
    'repeated and concurrent staging produces one durable intent, not a sale',
    () async {
      final results = await Future.wait(List.generate(12, (_) => stage()));
      expect(results.map((r) => r.operationId).toSet(), hasLength(1));
      expect(await db.query('online_order_conversion_intents'), hasLength(1));
      expect(await db.query('orders'), isEmpty);
      expect((await db.query('products')).single['stock'], 8);
      expect(results.every((r) => !r.canFinalize), isTrue);
      expect(jsonDecode(results.first.sourceSnapshotJson), snapshot);
    },
  );

  test(
    'reopening database retries the same operation after process loss',
    () async {
      final first = await stage();
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${temp.path}/test.db');
      store = OnlineOrderConversionStore(db);
      expect((await stage()).operationId, first.operationId);
      expect(await db.query('online_order_conversion_intents'), hasLength(1));
    },
  );

  test('same order ID in another shop is a different operation', () async {
    expect(
      (await stage()).operationId,
      isNot((await stage(shop: 's2')).operationId),
    );
    expect(await db.query('online_order_conversion_intents'), hasLength(2));
  });

  test(
    'source change fails closed and preserves original reviewed snapshot',
    () async {
      final first = await stage();
      await expectLater(
        stage(source: {...snapshot, 'version': 'v2'}),
        throwsStateError,
      );
      final row = (await db.query('online_order_conversion_intents')).single;
      expect(row['source_snapshot'], first.sourceSnapshotJson);
      expect(row['status'], 'awaiting_server_claim');
      expect(await db.query('orders'), isEmpty);
    },
  );

  test('map key ordering does not make a false source conflict', () async {
    final first = await stage();
    final reordered = {
      for (final key in snapshot.keys.toList().reversed) key: snapshot[key],
    };
    expect((await stage(source: reordered)).operationId, first.operationId);
  });

  test('caller mutation cannot change saved source', () async {
    final source = Map<String, Object?>.from(snapshot);
    final first = await stage(source: source);
    source['version'] = 'changed';
    expect(jsonDecode(first.sourceSnapshotJson)['version'], 'v1');
    expect((await stage()).sourceFingerprint, first.sourceFingerprint);
  });

  test('invalid IDs and nonfinite data never stage', () async {
    for (final id in ['', ' ', ' s1', 's1/order']) {
      await expectLater(stage(shop: id), throwsArgumentError);
    }
    await expectLater(stage(source: {}), throwsArgumentError);
    await expectLater(
      stage(source: {'price': double.nan}),
      throwsArgumentError,
    );
    await expectLater(
      stage(source: {'price': double.infinity}),
      throwsArgumentError,
    );
    await db.execute(OnlineOrderConversionStore.schema);
    expect(await db.query('online_order_conversion_intents'), isEmpty);
  });

  test('database abort cannot leave half a staged intent', () async {
    await db.execute(OnlineOrderConversionStore.schema);
    await db.execute(
      "CREATE TRIGGER reject_stage BEFORE INSERT ON online_order_conversion_intents BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END",
    );
    await expectLater(stage(), throwsA(isA<DatabaseException>()));
    expect(await db.query('online_order_conversion_intents'), isEmpty);
    expect(await db.query('orders'), isEmpty);
    expect((await db.query('products')).single['stock'], 8);
  });
}
