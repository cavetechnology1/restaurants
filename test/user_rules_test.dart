// Users & Roles rules against a real temp database: the main owner is the
// first owner, usernames are unique regardless of case, and deleting staff
// works (it used to fail on a table that doesn't exist) - a staff member
// with sales is disabled instead, so records stay complete.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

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
    temp = await Directory.systemTemp.createTemp('cave_users_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    await auth.completeFirstRunSetup(
      displayName: 'Rita',
      username: 'rita',
      password: 'correct-horse-1',
      shopName: 'Rita Market',
    );
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  test(
    'password sign-in uses the selected employee ID and preserves attribution',
    () async {
      final owner = (await auth.mainOwner())!;
      await auth.createUser(
        username: 'cashier',
        displayName: 'Rita',
        role: 'cashier',
        password: 'correct-horse-1',
      );
      final employee = (await auth.listUsers()).firstWhere(
        (user) => user.role == 'cashier',
      );
      final session = await auth.loginById(employee.id, 'correct-horse-1');
      expect(session?.id, employee.id);
      expect(session?.id, isNot(owner.id));
      expect(session?.username, 'cashier');
      expect(await auth.loginById(employee.id, 'wrong-password'), isNull);
      await auth.updateUser(employee.id, isActive: false);
      expect(await auth.loginById(employee.id, 'correct-horse-1'), isNull);
    },
  );

  test('the first owner is the main owner, even with more owners', () async {
    await auth.createUser(
      username: 'sami',
      displayName: 'Sami',
      role: 'owner',
      password: 'another-pass-1',
    );
    expect((await auth.mainOwner())?.username, 'rita');
  });

  test('usernames are unique regardless of case', () async {
    expect(await auth.usernameTaken('RITA'), isTrue);
    final rita = await auth.mainOwner();
    expect(await auth.usernameTaken('rita', exceptId: rita!.id), isFalse);
    expect(await auth.usernameTaken('nobody'), isFalse);
  });

  test('a staff member without sales is deleted', () async {
    await auth.createUser(
      username: 'cashier1',
      displayName: 'Cashier',
      role: 'cashier',
      password: '1234',
    );
    final id =
        (await auth.listUsers()).firstWhere((u) => u.username == 'cashier1').id;
    expect(await auth.deleteUser(id), DeleteUserResult.deleted);
    expect((await auth.listUsers()).any((u) => u.id == id), isFalse);
  });

  test('a staff member with a sale is disabled instead', () async {
    await auth.createUser(
      username: 'cashier2',
      displayName: 'Cashier',
      role: 'cashier',
      password: '1234',
    );
    final id =
        (await auth.listUsers()).firstWhere((u) => u.username == 'cashier2').id;
    await AppDatabase.instance.db.insert('audit_log', {
      'user_id': id,
      'action': 'sale',
      'detail': 'x',
    });
    expect(await auth.deleteUser(id), DeleteUserResult.deactivated);
    expect(
      (await auth.listUsers()).firstWhere((u) => u.id == id).isActive,
      isFalse,
    );
  });

  test('the last owner can never be deleted', () async {
    final rita = await auth.mainOwner();
    expect(await auth.deleteUser(rita!.id), DeleteUserResult.blockedLastOwner);
  });

  test('owners need 8 characters, staff 4', () {
    expect(AuthService.minPasswordLength('owner'), 8);
    expect(AuthService.minPasswordLength('cashier'), 4);
    expect(AuthService.minPasswordLength('manager'), 4);
  });
}
