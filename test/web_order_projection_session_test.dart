import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/web_order_projection_store.dart';
import 'package:cave_restaurants/core/services/web_order_projection_client.dart';
import 'package:cave_restaurants/core/services/web_order_projection_session.dart';
import 'package:flutter_test/flutter_test.dart';

class Operations implements ProjectionAuthenticatedOperations {
  String? actor = 'owner';
  final events = <String>[];
  Map<String, Object?>? fixture;
  bool loseResponse = false;
  bool switchAfterClaim = false;
  Completer<void>? pauseClaim;
  @override
  Future<String?> currentActorUid() async => actor;
  @override
  Future<void> claim(Map<String, Object?> input) async {
    events.add('claim');
    await pauseClaim?.future;
    expect(input.containsKey('actorUid'), false);
    if (switchAfterClaim) actor = 'another';
  }

  @override
  Future<Map<String, Object?>> record(Map<String, Object?> input) async {
    events.add('record');
    if (loseResponse) throw StateError('Synthetic lost response');
    return {
      'receipt': fixture ?? <String, Object?>{},
      'replay': events.length > 2,
    };
  }
}

void main() {
  final input = <String, Object?>{
    'shopId': 'shop',
    'orderId': 'order',
    'registerId': 'till',
    'branchId': 'main',
    'sourceVersion': '1:2',
  };
  test(
    'Shops callable mapping uses only coordinated claim and record',
    () async {
      final names = <String>[];
      final operations = ShopsProjectionCallableOperations(
        actor: () async => 'owner',
        invoke: (name, payload) async {
          names.add(name);
          expect(payload, input);
          return {'receipt': <String, Object?>{}, 'replay': false};
        },
      );
      final adapter = AuthenticatedWebOrderProjectionTransport(
        operations: operations,
        expectedActorUid: 'owner',
        enabled: true,
      );
      await adapter.claimAndRecord(input);
      expect(names, ['claimPosOnlineOrder', 'recordPosOrderProjection']);
    },
  );
  test('fake authenticated session and isolated SQLite acceptance', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute('CREATE TABLE orders (id TEXT PRIMARY KEY, total REAL)');
    await db.insert('orders', {'id': 'order', 'total': 25});
    final payload =
        jsonDecode(
              File(
                'test/fixtures/pos-order-projection-v1.json',
              ).readAsStringSync(),
            )
            as Map;
    final ops =
        Operations()
          ..fixture = Map<String, Object?>.from(payload['receipt'] as Map);
    final store = WebOrderProjectionStore(db);
    final adapter = AuthenticatedWebOrderProjectionTransport(
      operations: ops,
      expectedActorUid: 'owner',
      enabled: true,
    );
    final client = WebOrderProjectionClient(
      store: store,
      transport: adapter,
      isCurrentContext: (r) async => ops.actor == r.actorUid,
    );
    final session = WebOrderProjectionSession();
    final request = WebOrderProjectionRequest(
      shopId: 'shop',
      orderId: 'order',
      registerId: 'till',
      actorUid: 'owner',
      branchId: 'main',
      sourceVersion: '1:2',
    );
    final results = await Future.wait([
      session.record(client, request),
      session.record(client, request),
    ]);
    expect(results.first.receiptId, results.last.receiptId);
    expect(results.first.canFinalize, false);
    expect(await db.query('orders'), [
      {'id': 'order', 'total': 25.0},
    ]);
    expect((await db.query('web_order_receipt_projections')).length, 1);
    await session.transition(() async {
      ops.actor = null;
    });
    await expectLater(session.record(client, request), throwsStateError);
    expect(ops.events, ['claim', 'record', 'claim', 'record']);
  });
  test(
    'disabled adapter performs no authentication or remote operation',
    () async {
      final ops = Operations();
      final adapter = AuthenticatedWebOrderProjectionTransport(
        operations: ops,
        expectedActorUid: 'owner',
      );
      await expectLater(adapter.claimAndRecord(input), throwsStateError);
      expect(ops.events, isEmpty);
    },
  );
  test('hung claim times out and late completion cannot record', () async {
    final ops = Operations()..pauseClaim = Completer<void>();
    final adapter = AuthenticatedWebOrderProjectionTransport(
      operations: ops,
      expectedActorUid: 'owner',
      enabled: true,
      operationTimeout: const Duration(milliseconds: 20),
    );
    final session = WebOrderProjectionSession();
    final attempt = session.transition(() => adapter.claimAndRecord(input));
    final failure = expectLater(attempt, throwsA(isA<TimeoutException>()));
    final signOut = session.transition(() async {
      ops.actor = null;
    });
    await failure;
    await signOut;
    ops.pauseClaim!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(ops.events, ['claim']);
    expect(ops.actor, null);
  });
  test('authenticated claim then record with exact whitelist', () async {
    final ops = Operations();
    final adapter = AuthenticatedWebOrderProjectionTransport(
      operations: ops,
      expectedActorUid: 'owner',
      enabled: true,
    );
    await adapter.claimAndRecord(input);
    expect(ops.events, ['claim', 'record']);
    await expectLater(
      adapter.claimAndRecord({...input, 'actorUid': 'owner'}),
      throwsArgumentError,
    );
    expect(ops.events.length, 2);
  });
  test('signed out or switched actor cannot proceed to record', () async {
    final ops = Operations()..actor = null;
    final adapter = AuthenticatedWebOrderProjectionTransport(
      operations: ops,
      expectedActorUid: 'owner',
      enabled: true,
    );
    await expectLater(adapter.claimAndRecord(input), throwsStateError);
    expect(ops.events, isEmpty);
    ops.actor = 'owner';
    ops.switchAfterClaim = true;
    await expectLater(adapter.claimAndRecord(input), throwsStateError);
    expect(ops.events, ['claim']);
  });
  test(
    'lost response retry repeats same protocol without alternate sale',
    () async {
      final ops = Operations()..loseResponse = true;
      final adapter = AuthenticatedWebOrderProjectionTransport(
        operations: ops,
        expectedActorUid: 'owner',
        enabled: true,
      );
      await expectLater(adapter.claimAndRecord(input), throwsStateError);
      ops.loseResponse = false;
      expect((await adapter.claimAndRecord(input))['replay'], true);
      expect(ops.events, ['claim', 'record', 'claim', 'record']);
    },
  );
  test(
    'context changes wait, and a failure does not block later sign-out',
    () async {
      final session = WebOrderProjectionSession();
      final release = Completer<void>();
      final events = <String>[];
      final first = session.transition(() async {
        events.add('begin');
        await release.future;
        events.add('end');
        throw StateError('synthetic');
      });
      final checkedFailure = expectLater(first, throwsStateError);
      final next = session.transition(() async {
        events.add('sign-out');
      });
      await Future<void>.delayed(Duration.zero);
      expect(events, ['begin']);
      release.complete();
      await checkedFailure;
      await next;
      expect(events, ['begin', 'end', 'sign-out']);
    },
  );
}
