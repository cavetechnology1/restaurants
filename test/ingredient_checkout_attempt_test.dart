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
  const ownedPayload = '{"version":1,"userId":7,"items":[1]}';
  Future<IngredientCheckoutAttempt> abandon(
    IngredientCheckoutAttempt a, {
    int actor = 7,
    String reason = 'User canceled before payment',
    String? expected,
  }) => store.abandon(
    expectedRequestKey: a.requestKey,
    expectedPayload: expected ?? a.payload,
    actorId: actor,
    reason: reason,
  );
  test(
    'abandon is immutable audited terminal state and does not affect newer slot',
    () async {
      final a = await store.prepare(
        scope: 'local-register',
        payload: ownedPayload,
      );
      final terminal = await abandon(a);
      expect(terminal.abandonedBy, 7);
      expect(terminal.abandonedReason, 'User canceled before payment');
      expect(terminal.abandonedAt, isNotNull);
      expect(terminal.payload, a.payload);
      expect(await store.pending('local-register'), isNull);
      final newer = await store.prepare(
        scope: 'local-register',
        payload: ownedPayload,
      );
      expect(newer.requestKey, isNot(a.requestKey));
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${dir.path}/test.db');
      store = IngredientCheckoutAttemptStore(db);
      expect((await abandon(a)).abandonedAt, terminal.abandonedAt);
      expect(
        (await store.pending('local-register'))!.requestKey,
        newer.requestKey,
      );
      await expectLater(
        abandon(a, reason: 'different reason'),
        throwsStateError,
      );
      await expectLater(
        store.markCommitted(
          requestKey: a.requestKey,
          orderId: 1,
          expectedManifest: 'x',
        ),
        throwsStateError,
      );
      for (final change in [
        {'abandoned_at': null},
        {'abandoned_reason': 'changed'},
        {'order_id': 1},
        {'payload': '{}'},
      ]) {
        await expectLater(
          db.update(
            'ingredient_checkout_attempts_v1',
            change,
            where: 'request_key=?',
            whereArgs: [a.requestKey],
          ),
          throwsA(isA<DatabaseException>()),
        );
      }
      await expectLater(
        db.delete(
          'ingredient_checkout_attempts_v1',
          where: 'request_key=?',
          whereArgs: [a.requestKey],
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(await db.query('orders'), isEmpty);
    },
  );
  test('wrong actor payload and empty reason cannot release pending', () async {
    final a = await store.prepare(scope: '1', payload: ownedPayload);
    await expectLater(abandon(a, actor: 8), throwsStateError);
    await expectLater(
      abandon(a, expected: '{"version":1,"userId":7,"items":[2]}'),
      throwsStateError,
    );
    await expectLater(abandon(a, reason: ' '), throwsArgumentError);
    expect((await store.pending('1'))!.requestKey, a.requestKey);
  });
  test(
    'sale-first and dangling receipt evidence prohibit abandonment',
    () async {
      final a = await store.prepare(scope: '1', payload: ownedPayload);
      await db.transaction((t) async {
        await t.insert('orders', {'id': 1});
        await t.insert('restaurant_sale_requests_v1', {
          'request_key': a.requestKey,
          'order_id': 1,
          'manifest': 'x',
        });
      });
      await expectLater(abandon(a), throwsStateError);
      await db.delete('orders'); // Fake dangling mapping still MUST block.
      await expectLater(abandon(a), throwsStateError);
      expect((await store.pending('1'))!.requestKey, a.requestKey);
    },
  );
  test('abandon-first guarded sale transaction refuses old key', () async {
    final a = await store.prepare(scope: '1', payload: ownedPayload);
    await abandon(a);
    await expectLater(
      db.transaction((t) async {
        final row =
            (await t.query(
              'ingredient_checkout_attempts_v1',
              where: 'request_key=?',
              whereArgs: [a.requestKey],
            )).single;
        if (row['abandoned_at'] != null) throw StateError('abandoned');
        await t.insert('orders', {'id': 1});
        await t.insert('restaurant_sale_requests_v1', {
          'request_key': a.requestKey,
          'order_id': 1,
          'manifest': 'x',
        });
      }),
      throwsStateError,
    );
    expect(await db.query('orders'), isEmpty);
    expect(await db.query('restaurant_sale_requests_v1'), isEmpty);
  });
  test('legacy schema migrates without replacing unresolved payload', () async {
    await db.execute(
      'CREATE TABLE ingredient_checkout_attempts_v1(request_key TEXT PRIMARY KEY,scope TEXT NOT NULL,payload TEXT NOT NULL,order_id INTEGER UNIQUE,created_at TEXT NOT NULL)',
    );
    await db.execute(
      'CREATE UNIQUE INDEX ingredient_checkout_pending_scope_v1 ON ingredient_checkout_attempts_v1(scope) WHERE order_id IS NULL',
    );
    final canonical = IngredientCheckoutAttemptStore.canonicalPayload(
      ownedPayload,
    );
    await db.insert('ingredient_checkout_attempts_v1', {
      'request_key': 'old-key',
      'scope': '1',
      'payload': canonical,
      'created_at': 'old-time',
    });
    final a = (await store.pending('1'))!;
    expect(a.requestKey, 'old-key');
    expect(a.payload, canonical);
    await abandon(a);
    await store.prepare(scope: '1', payload: ownedPayload);
    expect(await db.query('ingredient_checkout_attempts_v1'), hasLength(2));
  });
}
