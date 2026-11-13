// First-run owner setup against a real temp SQLite database: the factory
// admin/password must be replaceable, unusable afterwards, and must never be
// re-seeded on a later launch.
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

const _factoryPassword = r'P@$$w0rd2026#';

Future<int> _userCount() async {
  final rows = await AppDatabase.instance.db.rawQuery(
    'SELECT COUNT(*) AS c FROM users',
  );
  return rows.first['c'] as int;
}

void main() {
  late Directory tempDir;
  late AuthService auth;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_setup_test_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    auth = AuthService();
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('a fresh install requires setup', () async {
    expect(await auth.isFirstRunSetupRequired(), isTrue);
  });

  test('Open local setup needs no password and cannot log in with an empty password', () async {
    final owner = await auth.completeFirstRunSetup(displayName: 'Owner', username: 'owner', password: '', signInMode: 'open');
    expect(await auth.localSignInMode(), 'open');
    expect(await auth.isFirstRunSetupRequired(), isFalse);
    expect((await auth.loginWithoutAuthentication())?.id, owner.id);
    expect(await auth.login('owner', ''), isNull);
    await expectLater(auth.configureLocalSignIn(ownerId: owner.id, mode: 'password'), throwsArgumentError);
    expect(await auth.localSignInMode(), 'open');
    await auth.configureLocalSignIn(ownerId: owner.id, mode: 'password', password: 'new-password-1');
    expect(await auth.localSignInMode(), 'password');
    expect(await auth.loginWithoutAuthentication(), isNull);
    expect((await auth.login('owner', 'new-password-1'))?.id, owner.id);
  });

  test('PIN local setup works without a password and rejects invalid PIN configuration', () async {
    final owner = await auth.completeFirstRunSetup(displayName: 'Owner', username: 'owner', password: '', signInMode: 'pin', pin: '1234');
    expect(await auth.localSignInMode(), 'pin');
    expect((await auth.loginWithPin(owner.id, '1234'))?.id, owner.id);
    expect(await auth.loginWithPin(owner.id, '0000'), isNull);
    await expectLater(auth.configureLocalSignIn(ownerId: owner.id, mode: 'pin', pin: 'abc'), throwsArgumentError);
    expect((await auth.loginWithPin(owner.id, '1234'))?.id, owner.id);
  });

  test('Open mode permits named local users without giving them blank-password access', () async {
    final owner = await auth.completeFirstRunSetup(displayName: 'Owner', username: 'owner', password: '', signInMode: 'open');
    await auth.createUser(username: 'cashier', displayName: 'Cashier', role: 'cashier', password: '');
    final cashier = (await auth.listUsers()).firstWhere((user) => user.username == 'cashier');
    expect((await auth.loginWithoutAuthentication(userId: cashier.id))?.role, 'cashier');
    expect(await auth.login('cashier', ''), isNull);
    await expectLater(auth.configureLocalSignIn(ownerId: cashier.id, mode: 'open'), throwsStateError);
    expect(owner.role, 'owner');
  });

  test('setup replaces the factory account and signs the owner in', () async {
    final session = await auth.completeFirstRunSetup(
      displayName: 'Rita Khoury',
      username: 'rita',
      password: 'correct-horse-1',
    );
    expect(session.username, 'rita');
    expect(session.role, 'owner');
    expect(await auth.isFirstRunSetupRequired(), isFalse);

    expect(await auth.login('rita', 'correct-horse-1'), isNotNull);
    // The factory credentials must no longer work anywhere.
    expect(await auth.login('admin', _factoryPassword), isNull);
    expect(await auth.login('rita', _factoryPassword), isNull);
    expect(await _userCount(), 1);
  });

  test("setup names the shop and drops the placeholder's phone", () async {
    await auth.completeFirstRunSetup(
      displayName: 'Rita Khoury',
      username: 'rita',
      password: 'correct-horse-1',
      shopName: 'Rita Market',
    );
    final shop = (await AppDatabase.instance.db.query('shop_profile')).first;
    expect(shop['name'], 'Rita Market');
    expect(shop['phone'], isNull);
  });

  test('restarting after setup does not resurrect the factory admin', () async {
    await auth.completeFirstRunSetup(
      displayName: 'Rita',
      username: 'rita',
      password: 'correct-horse-1',
    );

    await AppDatabase.instance.close();
    await AppDatabase.instance.init();

    expect(await _userCount(), 1);
    expect(await auth.login('admin', _factoryPassword), isNull);
    expect(await auth.isFirstRunSetupRequired(), isFalse);
  });

  test('rejects weak or invalid setup input', () async {
    expect(
      () => auth.completeFirstRunSetup(displayName: 'A', username: 'ab', password: 'long-enough-1'),
      throwsArgumentError,
    );
    expect(
      () => auth.completeFirstRunSetup(displayName: 'A', username: 'abc', password: 'short'),
      throwsArgumentError,
    );
    expect(
      () => auth.completeFirstRunSetup(displayName: 'A', username: 'abc', password: _factoryPassword),
      throwsArgumentError,
    );
    expect(await auth.isFirstRunSetupRequired(), isTrue);
  });

  test('setup cannot be run a second time', () async {
    await auth.completeFirstRunSetup(
      displayName: 'Rita',
      username: 'rita',
      password: 'correct-horse-1',
    );
    expect(
      () => auth.completeFirstRunSetup(displayName: 'Mallory', username: 'mallory', password: 'another-pass-1'),
      throwsStateError,
    );
  });

  test('an install that already changed the admin password is not asked to set up', () async {
    final owner = await auth.firstActiveOwnerId();
    await auth.changePassword(owner!, 'my-own-password-1');
    expect(await auth.isFirstRunSetupRequired(), isFalse);
    expect(await auth.login('admin', 'my-own-password-1'), isNotNull);
  });
}
