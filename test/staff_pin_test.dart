// Quick switch with a PIN, against a real temp database: a PIN is 4 to 6
// digits, a wrong one or a disabled person can't switch in, removing the
// PIN removes them from the switch list, and a v16 database gets the
// pin_hash column on upgrade.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;
  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  late Directory temp;
  final auth = AuthService();

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_pin_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    await auth.completeFirstRunSetup(
      displayName: 'Rita',
      username: 'rita',
      password: 'correct-horse-1',
    );
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  test('PIN rules', () {
    expect(AuthService.isValidPin('1234'), isTrue);
    expect(AuthService.isValidPin('123456'), isTrue);
    expect(AuthService.isValidPin('123'), isFalse);
    expect(AuthService.isValidPin('1234567'), isFalse);
    expect(AuthService.isValidPin('12a4'), isFalse);
    expect(AuthService.isValidPin('١٢٣٤'), isFalse);
  });

  test('a waiter switches in with their PIN, not a wrong one', () async {
    await auth.createUser(
      username: 'sami',
      displayName: 'Sami',
      role: 'waiter',
      password: 'pass',
    );
    final sami = (await auth.listUsers()).firstWhere(
      (u) => u.username == 'sami',
    );
    expect(sami.hasPin, isFalse);
    expect(await auth.pinUsers(), isEmpty);

    await auth.setPin(sami.id, '4821');
    expect((await auth.pinUsers()).map((u) => u.username), ['sami']);
    expect(await auth.loginWithPin(sami.id, '0000'), isNull);
    final session = await auth.loginWithPin(sami.id, '4821');
    expect(session?.role, 'waiter');
    expect(Routes.landingFor(session?.role), Routes.tables);

    // The PIN is stored hashed, never as typed.
    final raw = await AppDatabase.instance.db.query(
      'users',
      where: 'id = ?',
      whereArgs: [sami.id],
    );
    expect(raw.single['pin_hash'], isNot('4821'));

    // Disabled staff can't switch in; removing the PIN takes them off.
    await auth.updateUser(sami.id, isActive: false);
    expect(await auth.loginWithPin(sami.id, '4821'), isNull);
    await auth.updateUser(sami.id, isActive: true);
    await auth.setPin(sami.id, null);
    expect(await auth.pinUsers(), isEmpty);
    expect(await auth.loginWithPin(sami.id, '4821'), isNull);
    expect(() => auth.setPin(sami.id, '12'), throwsArgumentError);
  });

  test('where each role starts', () {
    expect(Routes.landingFor('owner'), Routes.dashboard);
    expect(Routes.landingFor('manager'), Routes.dashboard);
    expect(Routes.landingFor('cashier'), Routes.pos);
    // The kitchen starts on its board (as on the web).
    expect(Routes.landingFor('kitchen'), Routes.kitchen);
  });

  test('v17 adds pin_hash to an older database', () async {
    final db = AppDatabase.instance.db;
    await db.execute('ALTER TABLE users DROP COLUMN pin_hash');
    await db.execute('PRAGMA user_version = 16');
    await AppDatabase.instance.close();
    await AppDatabase.instance.init();
    final cols = await AppDatabase.instance.db.rawQuery(
      'PRAGMA table_info(users)',
    );
    expect(cols.map((c) => c['name']), contains('pin_hash'));
    expect((await auth.listUsers()).every((u) => !u.hasPin), isTrue);
  });
}
