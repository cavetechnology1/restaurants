import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_service.dart';

void main() {
  late Directory root;
  late Database db;
  late RestaurantFloorService store;
  Future<void> mark(
    String operation,
    TableVisitKind kind, {
    int revision = 0,
    int party = 0,
    int actor = 2,
    DateTime? at,
  }) => store.mark(
    actorId: actor,
    table: 'A',
    operationId: operation,
    expectedRevision: revision,
    kind: kind,
    partySize: party,
    reservedFor: at,
  );
  Future<TableVisit> visit() async =>
      (await store.read(actorId: 2, tables: ['A']))['A']!;
  Future<void> config(
    Map<String, TablePosition> positions, {
    List<String> tables = const ['A'],
    Map<String, TablePosition> expected = const {},
    List<String> expectedTables = const ['A'],
    int actor = 1,
  }) => store.saveConfiguration(
    actorId: actor,
    tables: tables,
    positions: positions,
    expectedTables: expectedTables,
    expectedPositions: expected,
  );
  setUp(() async {
    sqfliteFfiInit();
    root = await Directory.systemTemp.createTemp(
      'restaurant-floor-visits-fictional-',
    );
    db = await databaseFactoryFfi.openDatabase('${root.path}/db');
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    for (final user in [(1, 'owner'), (2, 'waiter'), (3, 'kitchen')]) {
      await db.insert('users', {
        'id': user.$1,
        'role': user.$2,
        'is_active': 1,
      });
    }
    await db.execute(
      'CREATE TABLE app_settings(key TEXT PRIMARY KEY,value TEXT NOT NULL)',
    );
    await db.insert('app_settings', {
      'key': 'restaurant_local_tables',
      'value': '["A"]',
    });
    await db.execute(
      'CREATE TABLE table_tabs(table_name TEXT PRIMARY KEY,items TEXT NOT NULL)',
    );
    await db.execute('CREATE TABLE economic_sentinel(value TEXT)');
    await db.insert('economic_sentinel', {
      'value': 'financial,stock,kitchen untouched',
    });
    store = RestaurantFloorService(db);
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  test(
    'unused availability lookup is read-only, never invents a reservation',
    () async {
      final schema = await db.query('sqlite_master');
      expect((await visit()).kind, TableVisitKind.available);
      expect((await visit()).revision, 0);
      expect(await db.query('sqlite_master'), schema);
    },
  );
  test(
    'reservation, seating, cleaning and release retain exact append-only history through reopen',
    () async {
      final sentinel = await db.query('economic_sentinel');
      final at = DateTime.utc(2026, 11, 21, 18);
      await mark('reserve', TableVisitKind.reserved, party: 3, at: at);
      expect((await visit()).reservedFor, at);
      await mark(
        'seat',
        TableVisitKind.seated,
        party: 3,
        revision: (await visit()).revision,
      );
      await mark(
        'clean',
        TableVisitKind.cleaning,
        revision: (await visit()).revision,
      );
      await mark(
        'release',
        TableVisitKind.available,
        revision: (await visit()).revision,
      );
      expect(await db.query(RestaurantFloorService.events), hasLength(4));
      expect(await db.query('economic_sentinel'), sentinel);
      await expectLater(
        db.update(RestaurantFloorService.events, {'kind': 'available'}),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        db.delete(RestaurantFloorService.events),
        throwsA(isA<DatabaseException>()),
      );
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${root.path}/db');
      store = RestaurantFloorService(db);
      expect((await visit()).kind, TableVisitKind.available);
      expect(await db.query(RestaurantFloorService.events), hasLength(4));
    },
  );
  test(
    'same operation replays exactly; stale revision and changed intent cannot overwrite it',
    () async {
      await Future.wait(
        List.generate(6, (_) => mark('one', TableVisitKind.seated, party: 2)),
      );
      expect(await db.query(RestaurantFloorService.events), hasLength(1));
      await expectLater(
        mark('one', TableVisitKind.available),
        throwsStateError,
      );
      await expectLater(
        mark('stale', TableVisitKind.available),
        throwsStateError,
      );
      expect((await visit()).kind, TableVisitKind.seated);
    },
  );
  test(
    'open bills block reservation, cleaning, release and archiving without financial writes',
    () async {
      final bill = {'table_name': 'A', 'items': '[{"productId":9,"qty":1}]'};
      await db.insert('table_tabs', bill);
      await mark('seat', TableVisitKind.seated, party: 2);
      for (final kind in [
        TableVisitKind.available,
        TableVisitKind.cleaning,
        TableVisitKind.reserved,
      ]) {
        await expectLater(
          mark(
            'forbidden-${kind.name}',
            kind,
            revision: (await visit()).revision,
            party: kind == TableVisitKind.reserved ? 2 : 0,
            at:
                kind == TableVisitKind.reserved
                    ? DateTime.utc(2026, 11, 21)
                    : null,
          ),
          throwsStateError,
        );
      }
      await expectLater(
        config({'A': const TablePosition(.1, .2, archived: true)}),
        throwsStateError,
      );
      expect((await db.query('table_tabs')).single, bill);
    },
  );
  test(
    'configuration adds and archives without deleting labels, layout, bills or history; stale editor rejected',
    () async {
      const first = {
        'A': TablePosition(.1, .2, zone: 'Garden', seats: 4, shape: 'round'),
        'B': TablePosition(.6, .7),
      };
      await config(first, tables: ['A', 'B']);
      final archived = {...first, 'A': first['A']!.copyWith(archived: true)};
      await config(
        archived,
        tables: ['A', 'B'],
        expected: first,
        expectedTables: ['A', 'B'],
      );
      await expectLater(
        mark('archived', TableVisitKind.seated, party: 1),
        throwsStateError,
      );
      final stored = RestaurantFloorPlan.decode(
        (await db.query(
              'app_settings',
              where: 'key=?',
              whereArgs: [RestaurantFloorPlan.preferenceKey],
            )).single['value']
            as String,
      );
      expect(stored['A']!.zone, 'Garden');
      expect(stored['A']!.archived, isTrue);
      expect(
        jsonDecode(
          (await db.query(
                'app_settings',
                where: 'key=?',
                whereArgs: [RestaurantFloorService.localTablesKey],
              )).single['value']
              as String,
        ),
        ['A', 'B'],
      );
      await expectLater(
        config(
          first,
          tables: ['A', 'B'],
          expected: first,
          expectedTables: ['A', 'B'],
        ),
        throwsStateError,
      );
      await expectLater(
        config(
          {'B': first['B']!},
          tables: ['B'],
          expected: archived,
          expectedTables: ['A', 'B'],
        ),
        throwsStateError,
      );
      await config(
        first,
        tables: ['A', 'B'],
        expected: archived,
        expectedTables: ['A', 'B'],
      );
      await mark('restored', TableVisitKind.seated, party: 2);
      expect((await visit()).partySize, 2);
    },
  );
  test(
    'reserved/seated visits and guest capacity cannot be hidden by configuration',
    () async {
      const positions = {'A': TablePosition(.1, .2, seats: 4)};
      await config(positions);
      await expectLater(
        mark('too-many', TableVisitKind.seated, party: 5),
        throwsStateError,
      );
      await mark('seated', TableVisitKind.seated, party: 4);
      await expectLater(
        config({
          'A': positions['A']!.copyWith(archived: true),
        }, expected: positions),
        throwsStateError,
      );
      await expectLater(
        config({'A': positions['A']!.copyWith(seats: 2)}, expected: positions),
        throwsStateError,
      );
    },
  );
  test(
    'current stored role and active session are checked inside the transaction',
    () async {
      await expectLater(
        mark('kitchen', TableVisitKind.seated, party: 1, actor: 3),
        throwsStateError,
      );
      await expectLater(
        config({'A': const TablePosition(0, 0)}, actor: 2),
        throwsStateError,
      );
      await db.update('users', {'is_active': 0}, where: 'id=2');
      await expectLater(
        mark('inactive', TableVisitKind.seated, party: 1),
        throwsStateError,
      );
      await db.update('users', {'is_active': 1}, where: 'id=2');
      var guards = 0;
      store = RestaurantFloorService(db, authorize: () => ++guards <= 2);
      await expectLater(
        mark('session-change', TableVisitKind.seated, party: 1),
        throwsStateError,
      );
      expect(
        await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE name='${RestaurantFloorService.events}'",
        ),
        isEmpty,
      );
    },
  );
  test(
    'legacy connected table configuration is not silently overwritten',
    () async {
      await db.insert('app_settings', {
        'key': 'restaurant_enabled',
        'value': '1',
      });
      await db.insert('app_settings', {
        'key': 'restaurant_tables',
        'value': '["A"]',
      });
      await expectLater(
        config({'A': const TablePosition(.1, .1)}),
        throwsStateError,
      );
      expect(
        await db.query(
          'app_settings',
          where: 'key=?',
          whereArgs: [RestaurantFloorPlan.preferenceKey],
        ),
        isEmpty,
      );
    },
  );
  test('invalid names and visit inputs leave no partial records', () async {
    await expectLater(config({}, tables: ['A', 'A']), throwsArgumentError);
    await expectLater(
      mark('empty-party', TableVisitKind.seated),
      throwsArgumentError,
    );
    await expectLater(
      mark('undated-reservation', TableVisitKind.reserved, party: 2),
      throwsArgumentError,
    );
    expect(
      await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE name='${RestaurantFloorService.events}'",
      ),
      isEmpty,
    );
  });
  test(
    'future or corrupt layout bytes survive refused configuration writes',
    () async {
      for (final raw in [
        '{"version":2,"tables":{"A":{"x":0.2,"y":0.3,"future":true}}}',
        'broken',
        '{"version":1,"tables":{"A":null}}',
      ]) {
        await db.insert('app_settings', {
          'key': RestaurantFloorPlan.preferenceKey,
          'value': raw,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await expectLater(
          config({'A': const TablePosition(0, 0)}),
          throwsStateError,
        );
        expect(
          (await db.query(
            'app_settings',
            where: 'key=?',
            whereArgs: [RestaurantFloorPlan.preferenceKey],
          )).single['value'],
          raw,
        );
      }
    },
  );
  test(
    'uncertain complete layout save replays its desired state; unknown positions cannot be dropped',
    () async {
      const positions = {
        'A': TablePosition(.1, .2),
        'historical': TablePosition(.7, .8),
      };
      await config(positions);
      await config(positions);
      await expectLater(
        config({'A': positions['A']!}, expected: positions),
        throwsStateError,
      );
    },
  );
  test('Arabic and Persian guest/seat counts are integer-only', () {
    expect(RestaurantFloorPlan.parseCount(' ٢ '), 2);
    expect(RestaurantFloorPlan.parseCount('۴'), 4);
    expect(RestaurantFloorPlan.parseCount('٢٫٥'), isNull);
    expect(RestaurantFloorPlan.parseCount('two'), isNull);
  });
  test(
    'layout metadata round trips old coordinates and bounds new furniture attributes',
    () {
      final positions = RestaurantFloorPlan.decode(
        '{"version":1,"tables":{"old":{"x":0.1,"y":0.2},"new":{"x":9,"y":-1,"zone":"  Garden  ","seats":200,"shape":"unsupported","size":9,"archived":true}}}',
      );
      expect(positions['old']!.seats, 0);
      expect(positions['old']!.shape, 'rectangle');
      final roundtrip = RestaurantFloorPlan.decode(
        RestaurantFloorPlan.encode(positions),
      );
      expect(roundtrip['new']!.x, 1);
      expect(roundtrip['new']!.y, 0);
      expect(roundtrip['new']!.zone, 'Garden');
      expect(roundtrip['new']!.seats, 30);
      expect(roundtrip['new']!.shape, 'rectangle');
      expect(roundtrip['new']!.size, 1.25);
      expect(roundtrip['new']!.archived, isTrue);
    },
  );
}
