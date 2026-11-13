// Expenses on this computer, against a real temp database: adding,
// editing and deleting (kept as 'deleted' until the cloud has it when
// linked), the monthly copies (same rule and ids as the server), and the
// v18 upgrade.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/utils/expenses.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  group('monthly copies (same rule as the server)', () {
    final aug31 = DateTime(2026, 8, 31, 12);
    test('not in its own month, nor before its day', () {
      expect(dueMonthlyCopy(aug31, DateTime(2026, 8, 31, 15)), isNull);
      expect(
        dueMonthlyCopy(DateTime(2026, 8, 15), DateTime(2026, 9, 14)),
        isNull,
      );
    });
    test('the last day in a shorter month', () {
      final c = dueMonthlyCopy(aug31, DateTime(2026, 9, 30, 9))!;
      expect(c.month, '2026-09');
      expect(c.date, DateTime(2026, 9, 30, 12));
      expect(dueMonthlyCopy(aug31, DateTime(2026, 9, 29, 23)), isNull);
    });
    test('once a month', () {
      expect(
        dueMonthlyCopy(
          aug31,
          DateTime(2026, 9, 30),
          lastCopiedMonth: '2026-09',
        ),
        isNull,
      );
      expect(
        dueMonthlyCopy(
          aug31,
          DateTime(2026, 10, 31),
          lastCopiedMonth: '2026-09',
        )!.month,
        '2026-10',
      );
    });
  });

  group('on this computer', () {
    late Directory temp;
    final service = ExpenseService();

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('cave_expenses_');
      PathProviderPlatform.instance = _FakePathProvider(temp.path);
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      await AppDatabase.instance.init();
    });

    tearDown(() async {
      await AppDatabase.instance.close();
      await temp.delete(recursive: true);
    });

    test('add, edit, list by period, and delete', () async {
      final rent = await service.save(
        date: DateTime(2026, 9, 1, 23, 30),
        category: 'rent',
        amount: 500,
        note: ' Shop rent ',
        recurring: true,
      );
      await service.save(
        date: DateTime(2026, 8, 20),
        category: 'nonsense',
        amount: 20,
      );
      final sep = await service.list(
        from: DateTime(2026, 9),
        to: DateTime(2026, 10),
      );
      expect(sep.single.note, 'Shop rent');
      // Kept at midday, so the day never shifts.
      expect(sep.single.date, DateTime(2026, 9, 1, 12));
      expect(sep.single.cloudId, startsWith('desk_'));
      expect(sep.single.syncStatus, 'pending');
      final all = await service.list();
      expect(all.map((e) => e.category), ['rent', 'other']);

      await service.save(
        id: rent,
        date: DateTime(2026, 9, 2),
        category: 'rent',
        amount: 550,
        branchId: 'b1',
      );
      final edited = (await service.list()).first;
      expect(
        [edited.amount, edited.branchId, edited.recurring],
        [550, 'b1', false],
      );

      // Linked: kept until the cloud has the delete. Not linked: gone.
      await service.delete(rent, cloudLinked: true);
      expect((await service.list()).length, 1);
      final kept = await AppDatabase.instance.db.query(
        'expenses',
        where: 'id = ?',
        whereArgs: [rent],
      );
      expect(kept.single['sync_status'], 'deleted');
      final other = (await service.list()).single;
      await service.delete(other.id, cloudLinked: false);
      expect(
        await AppDatabase.instance.db.query(
          'expenses',
          where: 'id = ?',
          whereArgs: [other.id],
        ),
        isEmpty,
      );
    });

    test('monthly copies are made once, with the server ids', () async {
      final id = await service.save(
        date: DateTime(2026, 8, 31),
        category: 'rent',
        amount: 500,
        recurring: true,
      );
      final original = (await service.list()).single;
      expect(await service.copyDueRecurring(DateTime(2026, 9, 29)), 0);
      expect(await service.copyDueRecurring(DateTime(2026, 9, 30)), 1);
      expect(await service.copyDueRecurring(DateTime(2026, 9, 30)), 0);
      final copy =
          (await service.list(
            from: DateTime(2026, 9),
            to: DateTime(2026, 10),
          )).single;
      expect(copy.cloudId, '${original.cloudId}_2026-09');
      expect(
        [copy.amount, copy.recurring, copy.recurringOf],
        [500, false, original.cloudId],
      );
      expect(copy.date, DateTime(2026, 9, 30, 12));

      // Deleting a copy doesn't bring it back.
      await service.delete(copy.id, cloudLinked: false);
      expect(await service.copyDueRecurring(DateTime(2026, 9, 30)), 0);
      // Stopping the repeat stops the copies.
      await service.save(
        id: id,
        date: DateTime(2026, 8, 31),
        category: 'rent',
        amount: 500,
      );
      expect(await service.copyDueRecurring(DateTime(2026, 10, 31)), 0);
    });

    test('v18 adds the expenses table to an older database', () async {
      final db = AppDatabase.instance.db;
      await db.execute('DROP TABLE expenses');
      await db.execute('PRAGMA user_version = 17');
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      expect(await service.list(), isEmpty);
      await service.save(
        date: DateTime(2026, 9, 1),
        category: 'rent',
        amount: 1,
      );
      expect((await service.list()).single.amount, 1);
    });
  });
}
