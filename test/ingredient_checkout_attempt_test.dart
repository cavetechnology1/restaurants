import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_attempt.dart';

void main() {
  late Directory dir;
  late Database db;
  late IngredientCheckoutAttemptStore store;
  const payload =
      '{"version":1,"cart":[{"qty":2,"product":{"name":"Tea","cost":1}}],"recipes":{"1":"sealed-v1"},"table":{"expected":[4],"remaining":[2]}}';
  setUp(() async {
    sqfliteFfiInit();
    dir = await Directory.systemTemp.createTemp('ingredient_attempt_');
    db = await databaseFactoryFfi.openDatabase('${dir.path}/test.db');
    await db.execute('CREATE TABLE orders(id INTEGER PRIMARY KEY)');
    await db.execute(
      'CREATE TABLE restaurant_sale_requests_v1(request_key TEXT PRIMARY KEY,order_id INTEGER,manifest TEXT)',
    );
    store = IngredientCheckoutAttemptStore(db);
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  test(
    'reopen retains exact payload and stable key, conflicting prepare cannot replace',
    () async {
      final a = await store.prepare(
        scope: 'register:1:user:2',
        payload: payload,
      );
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${dir.path}/test.db');
      store = IngredientCheckoutAttemptStore(db);
      final pending = await store.pending(a.scope);
      expect(pending!.requestKey, a.requestKey);
      expect(pending.payload, a.payload);
      expect(
        (await store.prepare(scope: a.scope, payload: payload)).requestKey,
        a.requestKey,
      );
      await expectLater(
        store.prepare(
          scope: a.scope,
          payload: payload.replaceFirst('sealed-v1', 'sealed-v2'),
        ),
        throwsStateError,
      );
      expect((await store.pendingAll()).length, 1);
    },
  );
  test(
    'concurrent identical prepare has one key, scopes do not overwrite',
    () async {
      final attempts = await Future.wait([
        store.prepare(scope: '1', payload: payload),
        store.prepare(scope: '1', payload: payload),
      ]);
      expect(attempts[0].requestKey, attempts[1].requestKey);
      await store.prepare(scope: '2', payload: payload);
      expect(await store.pendingAll(), hasLength(2));
    },
  );
  test(
    'receipt mapping required, commit replay survives restart, histories stay immutable',
    () async {
      final a = await store.prepare(scope: '1', payload: payload);
      await db.insert('orders', {'id': 4});
      await db.insert('orders', {'id': 5});
      await expectLater(
        store.markCommitted(
          requestKey: a.requestKey,
          orderId: 4,
          expectedManifest: 'manifest-v1',
        ),
        throwsStateError,
      );
      await db.insert('restaurant_sale_requests_v1', {
        'request_key': a.requestKey,
        'order_id': 4,
        'manifest': 'manifest-v1',
      });
      await expectLater(
        store.markCommitted(
          requestKey: a.requestKey,
          orderId: 5,
          expectedManifest: 'manifest-v1',
        ),
        throwsStateError,
      );
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${dir.path}/test.db');
      store = IngredientCheckoutAttemptStore(db);
      expect((await store.pending('1'))!.requestKey, a.requestKey);
      await expectLater(
        store.markCommitted(
          requestKey: a.requestKey,
          orderId: 4,
          expectedManifest: 'changed',
        ),
        throwsStateError,
      );
      final done = await store.markCommitted(
        requestKey: a.requestKey,
        orderId: 4,
        expectedManifest: 'manifest-v1',
      );
      expect(done.orderId, 4);
      expect(
        (await store.markCommitted(
          requestKey: a.requestKey,
          orderId: 4,
          expectedManifest: 'manifest-v1',
        )).orderId,
        4,
      );
      expect(await store.pending('1'), isNull);
      await expectLater(
        db.update('ingredient_checkout_attempts_v1', {'payload': '{}'}),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        db.delete('ingredient_checkout_attempts_v1'),
        throwsA(isA<DatabaseException>()),
      );
      final next = await store.prepare(scope: '1', payload: payload);
      expect(next.requestKey, isNot(a.requestKey));
      await store.markCommitted(
        requestKey: a.requestKey,
        orderId: 4,
        expectedManifest: 'manifest-v1',
      );
      expect((await store.pending('1'))!.requestKey, next.requestKey);
    },
  );
  test(
    'canonical maps preserve list order and invalid versions reject',
    () async {
      final a = await store.prepare(
        scope: '1',
        payload: '{"version":1,"a":1,"list":[1,2]}',
      );
      expect(
        (await store.prepare(
          scope: '1',
          payload: '{"list":[1,2],"a":1,"version":1}',
        )).requestKey,
        a.requestKey,
      );
      await expectLater(
        store.prepare(scope: '1', payload: '{"version":1,"a":1,"list":[2,1]}'),
        throwsStateError,
      );
      await expectLater(
        store.prepare(scope: '2', payload: '{"version":2}'),
        throwsArgumentError,
      );
    },
  );
}
