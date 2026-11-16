import 'dart:convert';
import 'dart:math';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:bcrypt/bcrypt.dart';
import 'package:crypto/crypto.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';

class AuthService {
  AuthService({LicenseService? license})
    : _license = license ?? LicenseService();
  final LicenseService _license;
  final _db = AppDatabase.instance;

  String _privateCredential() =>
      base64UrlEncode(List.generate(32, (_) => Random.secure().nextInt(256)));

  Future<String> localSignInMode() async {
    final prefs = PreferencesService();
    await prefs.ensureTable();
    final mode = await prefs.getString('local_sign_in_mode');
    if (['open', 'pin', 'password'].contains(mode)) return mode!;
    return await prefs.getBool('auth_bypass_enabled') == true
        ? 'open'
        : 'password';
  }

  Future<void> configureLocalSignIn({
    required int ownerId,
    required String mode,
    String? password,
    String? pin,
  }) async {
    if (!['open', 'pin', 'password'].contains(mode)) {
      throw ArgumentError('Choose a local sign-in mode.');
    }
    final owner =
        (await _db.db.query(
          'users',
          where: "id = ? AND role = 'owner' AND is_active = 1",
          whereArgs: [ownerId],
        )).firstOrNull;
    if (owner == null) {
      throw StateError('Only the local owner can change security.');
    }
    final prefs = PreferencesService();
    final hasPassword = await prefs.getBool('local_owner_password_set') ?? true;
    if (mode == 'password' &&
        (password?.isNotEmpty == true ? password!.length < 8 : !hasPassword)) {
      throw ArgumentError('Enter a local password of at least 8 characters.');
    }
    if (mode == 'pin' &&
        (pin?.isNotEmpty == true
            ? !isValidPin(pin!)
            : owner['pin_hash'] == null)) {
      throw ArgumentError('Enter a local PIN of 4 to 6 digits.');
    }
    if (password?.isNotEmpty == true && password!.length < 8) {
      throw ArgumentError('Enter a local password of at least 8 characters.');
    }
    if (pin?.isNotEmpty == true && !isValidPin(pin!)) {
      throw ArgumentError('Enter a local PIN of 4 to 6 digits.');
    }
    final changes = <String, Object?>{};
    if (password?.isNotEmpty == true) {
      changes['password_hash'] = _hashPassword(password!);
    }
    if (pin?.isNotEmpty == true) changes['pin_hash'] = _hashPassword(pin!);
    await _db.db.transaction((txn) async {
      if (changes.isNotEmpty) {
        await txn.update(
          'users',
          changes,
          where: 'id = ?',
          whereArgs: [ownerId],
        );
      }
      for (final entry
          in {
            'local_sign_in_mode': mode,
            'auth_bypass_enabled': mode == 'open' ? 'true' : 'false',
            if (password?.isNotEmpty == true)
              'local_owner_password_set': 'true',
          }.entries) {
        await txn.insert('app_settings', {
          'key': entry.key,
          'value': entry.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
    await _log(ownerId, 'local_security_changed', 'Local sign-in mode: $mode');
  }

  /// Hashes a password with bcrypt (salted, 10 rounds).
  String _hashPassword(String password) =>
      BCrypt.hashpw(password, BCrypt.gensalt());

  /// Verifies a password against a stored hash.
  /// Supports both bcrypt hashes (start with '$2') and legacy SHA256 hashes.
  bool _verifyPassword(String password, String storedHash) {
    if (storedHash.startsWith(r'$2')) {
      return BCrypt.checkpw(password, storedHash);
    }
    // Legacy SHA256 fallback for existing users
    final sha256Hash = sha256.convert(utf8.encode(password)).toString();
    return sha256Hash == storedHash;
  }

  /// Upgrades a legacy SHA256 hash to bcrypt after successful login.
  Future<void> _upgradeHashIfNeeded(
    int userId,
    String password,
    String storedHash,
  ) async {
    if (!storedHash.startsWith(r'$2')) {
      await _db.db.update(
        'users',
        {'password_hash': _hashPassword(password)},
        where: 'id = ?',
        whereArgs: [userId],
      );
    }
  }

  /// The password every fresh install used to ship with. Only kept so an
  /// install that still has it can be detected and forced through setup -
  /// it is never shown to the user.
  static const _factoryAdminPassword = r'P@$$w0rd2026#';

  /// True while the seeded `admin` account still has the factory password,
  /// i.e. a brand-new install (or one that never changed it). The login
  /// screen then makes the owner create their own credentials instead of
  /// letting anyone in with a publicly known password.
  Future<bool> isFirstRunSetupRequired() async {
    final rows = await _db.db.query(
      'users',
      where: 'username = ? AND is_active = 1',
      whereArgs: ['admin'],
      limit: 1,
    );
    if (rows.isEmpty) return false;
    return _verifyPassword(
      _factoryAdminPassword,
      rows.first['password_hash'] as String,
    );
  }

  /// Turns the factory `admin` account into the owner's own account (same
  /// row, so nothing that references it breaks) and signs them in.
  Future<UserSession> completeFirstRunSetup({
    required String displayName,
    required String username,
    required String password,
    String? shopName,
    String signInMode = 'password',
    String? pin,
  }) async {
    final name = displayName.trim();
    final user = username.trim();
    if (name.isEmpty || user.length < 3) {
      throw ArgumentError(
        'Name and a username of at least 3 characters are required.',
      );
    }
    if (!['open', 'pin', 'password'].contains(signInMode)) {
      throw ArgumentError('Choose a local sign-in mode.');
    }
    if (signInMode == 'pin' && !isValidPin(pin ?? '')) {
      throw ArgumentError('A PIN is 4 to 6 digits.');
    }
    if (signInMode == 'password' && password.length < 8) {
      throw ArgumentError('Password must be at least 8 characters.');
    }
    if (password == _factoryAdminPassword) {
      throw ArgumentError('Choose a different password.');
    }
    if (!await isFirstRunSetupRequired()) {
      throw StateError('First-run setup is already complete.');
    }

    final adminRows = await _db.db.query(
      'users',
      where: 'username = ?',
      whereArgs: ['admin'],
      limit: 1,
    );
    final id = adminRows.first['id'] as int;

    final clash = await _db.db.query(
      'users',
      where: 'username = ? AND id <> ?',
      whereArgs: [user, id],
      limit: 1,
    );
    if (clash.isNotEmpty) {
      throw ArgumentError('That username is already taken.');
    }

    final passwordHash = _hashPassword(
      signInMode == 'password' ? password : _privateCredential(),
    );
    final pinHash = signInMode == 'pin' ? _hashPassword(pin!) : null;
    await PreferencesService().ensureTable();
    await _db.db.transaction((txn) async {
      final current =
          (await txn.query('users', where: 'id = ?', whereArgs: [id])).first;
      if (current['password_hash'] != adminRows.first['password_hash']) {
        throw StateError('First-run setup is already complete.');
      }
      await txn.update(
        'users',
        {
          'username': user,
          'display_name': name,
          'role': 'owner',
          'password_hash': passwordHash,
          'pin_hash': pinHash,
          'is_active': 1,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      for (final entry
          in {
            'local_sign_in_mode': signInMode,
            'auth_bypass_enabled': '${signInMode == 'open'}',
            'local_owner_password_set': '${signInMode == 'password'}',
          }.entries) {
        await txn.insert('app_settings', {
          'key': entry.key,
          'value': entry.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final shop = shopName?.trim() ?? '';
      if (shop.isNotEmpty) {
        await txn.update('shop_profile', {'name': shop}, where: 'id = 1');
      }
      await txn.update(
        'shop_profile',
        {'phone': null},
        where: 'id = 1 AND phone = ?',
        whereArgs: [AppDatabase.seedPlaceholderPhone],
      );
      await txn.insert('audit_log', {
        'user_id': id,
        'action': 'first_run_setup',
        'detail': 'Local owner account created; sign-in mode: $signInMode',
      });
    });
    return UserSession(
      id: id,
      username: user,
      displayName: name,
      role: 'owner',
    );
  }

  Future<UserSession?> login(String username, String password) async {
    final rows = await _db.db.query(
      'users',
      where: 'username = ? AND is_active = 1',
      whereArgs: [username],
    );
    return _passwordSession(rows, password);
  }

  Future<UserSession?> loginById(int userId, String password) async {
    final rows = await _db.db.query(
      'users',
      where: 'id = ? AND is_active = 1',
      whereArgs: [userId],
    );
    return _passwordSession(rows, password);
  }

  Future<UserSession?> _passwordSession(
    List<Map<String, Object?>> rows,
    String password,
  ) async {
    if (rows.isEmpty) return null;

    final u = UserEntity.fromMap(rows.first);
    if (!_verifyPassword(password, u.passwordHash)) return null;

    // Auto-upgrade legacy SHA256 hashes to bcrypt on successful login
    await _upgradeHashIfNeeded(u.id, password, u.passwordHash);

    await _log(u.id, 'login', 'User logged in');
    return UserSession(
      id: u.id,
      username: u.username,
      displayName: u.displayName,
      role: u.role,
    );
  }

  Future<int?> firstActiveOwnerId() async {
    final owners = await _db.db.query(
      'users',
      where: 'role = ? AND is_active = 1',
      whereArgs: ['owner'],
      orderBy: 'id ASC',
      limit: 1,
    );
    if (owners.isNotEmpty) {
      return owners.first['id'] as int;
    }

    final activeUsers = await _db.db.query(
      'users',
      where: 'is_active = 1',
      orderBy: 'id ASC',
      limit: 1,
    );
    if (activeUsers.isEmpty) return null;
    return activeUsers.first['id'] as int;
  }

  Future<UserSession?> loginWithoutAuthentication({int? userId}) async {
    if (await localSignInMode() != 'open') return null;
    if (userId != null) {
      final selected =
          (await _db.db.query(
            'users',
            where: 'id = ? AND is_active = 1',
            whereArgs: [userId],
          )).firstOrNull;
      if (selected == null) return null;
      final user = UserEntity.fromMap(selected);
      await _log(
        user.id,
        'local_user_selected_open',
        'Local user selected without authentication in Open mode',
      );
      return UserSession(
        id: user.id,
        username: user.username,
        displayName: user.displayName,
        role: user.role,
      );
    }
    final ownerRows = await _db.db.query(
      'users',
      where: 'role = ? AND is_active = 1',
      whereArgs: ['owner'],
      orderBy: 'id ASC',
      limit: 1,
    );

    final rows =
        ownerRows.isNotEmpty
            ? ownerRows
            : await _db.db.query(
              'users',
              where: 'is_active = 1',
              orderBy: 'id ASC',
              limit: 1,
            );

    if (rows.isEmpty) return null;
    final user = UserEntity.fromMap(rows.first);
    await _log(
      user.id,
      'login_bypass',
      'User session opened with authentication bypass setting enabled',
    );
    return UserSession(
      id: user.id,
      username: user.username,
      displayName: user.displayName,
      role: user.role,
    );
  }

  Future<void> logAction(int userId, String action, String detail) {
    return _log(userId, action, detail);
  }

  /// Shortest password allowed for [role]: owners guard the whole shop
  /// (same rule as first-run setup), staff sign in many times a day.
  static int minPasswordLength(String role) => role == 'owner' ? 8 : 4;

  /// The main owner: the first active owner. They hold the Cave account,
  /// so they can't be removed, disabled or demoted - the shop can never be
  /// locked out of its own settings.
  Future<UserEntity?> mainOwner() async {
    final id = await firstActiveOwnerId();
    if (id == null) return null;
    final rows = await _db.db.query('users', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : UserEntity.fromMap(rows.first);
  }

  Future<bool> usernameTaken(String username, {int? exceptId}) async {
    final rows = await _db.db.query(
      'users',
      where:
          exceptId == null
              ? 'LOWER(username) = LOWER(?)'
              : 'LOWER(username) = LOWER(?) AND id != ?',
      whereArgs: [username, if (exceptId != null) exceptId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<List<UserEntity>> listUsers() async {
    final rows = await _db.db.query('users', orderBy: 'id');
    return rows.map(UserEntity.fromMap).toList();
  }

  Future<void> _checkCashierCapacity(
    DatabaseExecutor db,
    Future<bool> Function(int) allowsCreation, {
    bool addingOwner = false,
  }) async {
    final owners = await db.query(
      'users',
      columns: ['id'],
      where: "is_active = 1 AND role = 'owner'",
      orderBy: 'id',
      limit: 1,
    );
    if (addingOwner && owners.isEmpty) return;
    // Only the main local owner is separate from the employee allowance.
    // Giving another employee the Owner role must not bypass the limit.
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM users WHERE is_active = 1 AND id != ?',
      [owners.firstOrNull?['id'] ?? -1],
    );
    if (!await allowsCreation(rows.first['c'] as int)) {
      throw StateError('CASHIER_LIMIT_REACHED');
    }
  }

  Future<void> createUser({
    required String username,
    required String displayName,
    required String role,
    required String password,
  }) async {
    final allowsCreation = await _license.prepareCreationCheck('cashiers');
    if (password.isEmpty && await localSignInMode() == 'password') {
      throw ArgumentError('A local password is required in Password mode.');
    }
    final passwordHash = _hashPassword(
      password.isEmpty ? _privateCredential() : password,
    );
    await _db.db.transaction((txn) async {
      await _checkCashierCapacity(
        txn,
        allowsCreation,
        addingOwner: role == 'owner',
      );
      await txn.insert('users', {
        'username': username,
        'display_name': displayName,
        'role': role,
        'password_hash': passwordHash,
        'is_active': 1,
      });
    });
  }

  Future<void> updateUser(
    int id, {
    String? username,
    String? displayName,
    String? role,
    bool? isActive,
  }) async {
    final allowsCreation = await _license.prepareCreationCheck('cashiers');
    await _db.db.transaction((txn) async {
      final existing = await txn.query(
        'users',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        final before = existing.first;
        final willBeActive = isActive ?? before['is_active'] == 1;
        if (willBeActive && before['is_active'] != 1) {
          await _checkCashierCapacity(
            txn,
            allowsCreation,
            addingOwner: (role ?? before['role']) == 'owner',
          );
        }
      }
      final map = <String, Object?>{
        if (username != null) 'username': username,
        if (displayName != null) 'display_name': displayName,
        if (role != null) 'role': role,
        if (isActive != null) 'is_active': isActive ? 1 : 0,
      };
      if (map.isNotEmpty) {
        await txn.update('users', map, where: 'id = ?', whereArgs: [id]);
      }
    });
  }

  Future<void> changePassword(int userId, String newPassword) async {
    await _db.db.update(
      'users',
      {'password_hash': _hashPassword(newPassword)},
      where: 'id = ?',
      whereArgs: [userId],
    );
    final user =
        (await _db.db.query(
          'users',
          where: 'id = ?',
          whereArgs: [userId],
        )).firstOrNull;
    if (user?['role'] == 'owner') {
      await PreferencesService().setBool('local_owner_password_set', true);
    }
  }

  /// A valid PIN: 4 to 6 digits.
  static bool isValidPin(String pin) =>
      pin.length >= 4 &&
      pin.length <= 6 &&
      pin.codeUnits.every((c) => c >= 0x30 && c <= 0x39);

  /// Sets [userId]'s quick-switch PIN, or removes it when [pin] is null.
  Future<void> setPin(int userId, String? pin) async {
    if (pin != null && !isValidPin(pin)) {
      throw ArgumentError('A PIN is 4 to 6 digits.');
    }
    await _db.db.update(
      'users',
      {'pin_hash': pin == null ? null : _hashPassword(pin)},
      where: 'id = ?',
      whereArgs: [userId],
    );
  }

  /// Active people who can switch in with a PIN, in the order they were
  /// added.
  Future<List<UserEntity>> pinUsers() async {
    final rows = await _db.db.query(
      'users',
      where: 'is_active = 1 AND pin_hash IS NOT NULL',
      orderBy: 'id',
    );
    return rows.map(UserEntity.fromMap).toList();
  }

  /// Signs [userId] in with their PIN; null when it's wrong.
  Future<UserSession?> loginWithPin(int userId, String pin) async {
    final rows = await _db.db.query(
      'users',
      where: 'id = ? AND is_active = 1 AND pin_hash IS NOT NULL',
      whereArgs: [userId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    if (!BCrypt.checkpw(pin, rows.first['pin_hash'] as String)) return null;
    final u = UserEntity.fromMap(rows.first);
    await _log(u.id, 'login_pin', 'User switched in with a PIN');
    return UserSession(
      id: u.id,
      username: u.username,
      displayName: u.displayName,
      role: u.role,
    );
  }

  Future<DeleteUserResult> deleteUser(int userId) async {
    final rows = await _db.db.query(
      'users',
      where: 'id = ?',
      whereArgs: [userId],
      limit: 1,
    );
    if (rows.isEmpty) return DeleteUserResult.deleted;
    final role = rows.first['role'] as String? ?? 'cashier';

    if (role == 'owner') {
      final owners = await _db.db.rawQuery(
        "SELECT COUNT(*) AS c FROM users WHERE role = 'owner' AND is_active = 1",
      );
      final ownerCount = (owners.first['c'] as int?) ?? 0;
      if (ownerCount <= 1) {
        return DeleteUserResult.blockedLastOwner;
      }
    }

    final hasRefs = await _hasUserReferences(userId);
    if (hasRefs) {
      await updateUser(userId, isActive: false);
      return DeleteUserResult.deactivated;
    }

    await _db.db.delete('users', where: 'id = ?', whereArgs: [userId]);
    return DeleteUserResult.deleted;
  }

  Future<bool> _hasUserReferences(int userId) async {
    // Sales live in `orders` (there is no `sales` table - checking it made
    // every staff delete fail with "no such table").
    final tables = ['orders', 'due_payments', 'shift_sessions', 'audit_log'];
    for (final table in tables) {
      final result = await _db.db.rawQuery(
        'SELECT COUNT(*) AS c FROM $table WHERE user_id = ?',
        [userId],
      );
      final count = (result.first['c'] as int?) ?? 0;
      if (count > 0) return true;
    }
    return false;
  }

  Future<void> _log(int userId, String action, String detail) async {
    await _db.db.insert('audit_log', {
      'user_id': userId,
      'action': action,
      'detail': detail,
    });
  }
}

enum DeleteUserResult { deleted, deactivated, blockedLastOwner }
