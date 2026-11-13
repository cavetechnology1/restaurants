import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show ConflictAlgorithm;
import 'package:cave_restaurants/core/database/app_database.dart';
import 'preferences_service.dart';

abstract class SecretBackend {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class _PlatformSecretBackend implements SecretBackend {
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(useDataProtectionKeyChain: false),
  );
  @override
  Future<String?> read(String key) => _storage.read(key: "restaurants_$key");
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: "restaurants_$key", value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: "restaurants_$key");
}

/// New sessions use verified vault envelopes. Retained legacy credentials are
/// eligible for compatibility/proof reads only before migration retires them.
class SecretStore {
  SecretStore({
    SecretBackend? backend,
    PreferencesService? prefs,
    this.allowLegacyFallback = false,
  }) : _backend = backend ?? _PlatformSecretBackend(),
       _prefs = prefs ?? PreferencesService();
  final SecretBackend _backend;
  final PreferencesService _prefs;
  final bool allowLegacyFallback;
  static const sessionKeys = [
    'cloud_sync_id_token',
    'cloud_sync_refresh_token',
  ];
  static const activeSessionKey = 'cloud_sync_vault_session_key';
  static const legacyRetiredKey = 'cloud_sync_legacy_fallback_retired';
  static const sessionDisabledKey = 'cloud_sync_session_disabled';
  static const credentialRevisionKey = 'cloud_sync_credential_revision';
  static const knownVaultKeysKey = 'cloud_sync_known_vault_keys';

  Future<String?> get(String key) async {
    final revision = await _prefs.getString(credentialRevisionKey);
    if (sessionKeys.contains(key) &&
        await _prefs.getBool(sessionDisabledKey) == true) {
      return null;
    }
    final active = await _prefs.getString(activeSessionKey);
    String? value;
    if (sessionKeys.contains(key) && active?.isNotEmpty == true) {
      try {
        final raw = await _backend.read(active!);
        if (raw == null) return null;
        final envelope = jsonDecode(raw) as Map;
        if (sessionKeys.any(
          (k) => envelope[k] is! String || (envelope[k] as String).isEmpty,
        )) {
          return null;
        }
        value = envelope[key] as String;
      } catch (_) {
        return null;
      }
    } else {
      try {
        value = await _backend.read(key);
      } catch (_) {}
      if ((value == null || value.isEmpty) &&
          allowLegacyFallback &&
          await _prefs.getBool(legacyRetiredKey) != true) {
        value = await _prefs.getString(key);
      }
    }
    if (await _prefs.getString(credentialRevisionKey) != revision ||
        (sessionKeys.contains(key) &&
            await _prefs.getBool(sessionDisabledKey) == true)) {
      return null;
    }
    return value?.isEmpty == true ? null : value;
  }

  /// A dedicated proof read never bypasses vault-required or signed-out mode.
  Future<String?> migrationProof(String key) async {
    final revision = await _prefs.getString(credentialRevisionKey);
    if (!sessionKeys.contains(key) ||
        await _prefs.getBool(sessionDisabledKey) == true) {
      return null;
    }
    final active = await _prefs.getString(activeSessionKey);
    final retired = await _prefs.getBool(legacyRetiredKey) == true;
    final value = await get(key);
    if (await _prefs.getString(credentialRevisionKey) != revision ||
        await _prefs.getBool(sessionDisabledKey) == true) {
      return null;
    }
    if (value != null || active?.isNotEmpty == true || retired) return value;
    final legacy = await _prefs.getString(key);
    return await _prefs.getString(credentialRevisionKey) == revision &&
            await _prefs.getBool(sessionDisabledKey) != true
        ? legacy
        : null;
  }

  /// Compatibility setter, always vault-only. Session activation uses the
  /// complete-pair method below; this cannot undo an explicit signed-out mode.
  Future<void> set(String key, String value) async {
    if (value.isEmpty) return delete(key);
    if (!await _writeSecure(key, value)) {
      throw StateError('secure_storage_unavailable');
    }
    await _prefs.setBool(legacyRetiredKey, true);
    await _prefs.setString(credentialRevisionKey, const Uuid().v4());
  }

  Future<void> _remember(String key) async {
    await AppDatabase.instance.db.transaction((tx) async {
      final row =
          (await tx.query(
            'app_settings',
            where: 'key=?',
            whereArgs: [knownVaultKeysKey],
          )).firstOrNull;
      final keys =
          row == null
              ? <String>[]
              : (jsonDecode(row['value'] as String) as List).cast<String>();
      if (!keys.contains(key)) keys.add(key);
      await tx.insert('app_settings', {
        'key': knownVaultKeysKey,
        'value': jsonEncode(keys),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<void> _cleanup(String key) async {
    if (!(key.startsWith('cloud_sync_session_') || sessionKeys.contains(key))) {
      return;
    }
    if (await _prefs.getString(activeSessionKey) == key) return;
    try {
      await _backend.delete(key);
    } catch (_) {
      await _remember(key);
      debugPrint('[SecretStore] vault cleanup pending');
      return;
    }
    await AppDatabase.instance.db.transaction((tx) async {
      final row =
          (await tx.query(
            'app_settings',
            where: 'key=?',
            whereArgs: [knownVaultKeysKey],
          )).firstOrNull;
      if (row == null) return;
      final keys =
          (jsonDecode(row['value'] as String) as List).cast<String>()
            ..remove(key);
      if (keys.isEmpty) {
        await tx.delete(
          'app_settings',
          where: 'key=?',
          whereArgs: [knownVaultKeysKey],
        );
      } else {
        await tx.update(
          'app_settings',
          {'value': jsonEncode(keys)},
          where: 'key=?',
          whereArgs: [knownVaultKeysKey],
        );
      }
    });
  }

  /// Stage one complete pair, verify it, then atomically commit its pointer and
  /// metadata. Old/new auth attempts compare revision and intent generation.
  Future<void> storeSession({
    required String idToken,
    required String refreshToken,
    Map<String, String> metadata = const {},
    bool Function()? shouldAccept,
    String? expectedRevision,
    bool requireUnchangedRevision = false,
  }) async {
    if (idToken.isEmpty ||
        refreshToken.isEmpty ||
        metadata.keys.any(sessionKeys.contains)) {
      throw ArgumentError('Invalid session');
    }
    final key = 'cloud_sync_session_${const Uuid().v4()}';
    final envelope = jsonEncode({
      sessionKeys[0]: idToken,
      sessionKeys[1]: refreshToken,
    });
    await _remember(key); // Nonsecret staging journal survives interruption.
    if (!await _writeSecure(key, envelope)) {
      await _cleanup(key);
      throw StateError('secure_storage_unavailable');
    }
    String? previous;
    try {
      await AppDatabase.instance.db.transaction((tx) async {
        final revision =
            (await tx.query(
              'app_settings',
              where: 'key=?',
              whereArgs: [credentialRevisionKey],
            )).firstOrNull?['value'];
        if ((requireUnchangedRevision && revision != expectedRevision) ||
            shouldAccept?.call() == false) {
          throw StateError('session_changed');
        }
        previous =
            (await tx.query(
                  'app_settings',
                  where: 'key=?',
                  whereArgs: [activeSessionKey],
                )).firstOrNull?['value']
                as String?;
        for (final entry
            in {
              ...metadata,
              activeSessionKey: key,
              legacyRetiredKey: 'true',
              sessionDisabledKey: 'false',
              credentialRevisionKey: const Uuid().v4(),
            }.entries) {
          await tx.insert('app_settings', {
            'key': entry.key,
            'value': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
          if (shouldAccept?.call() == false) {
            throw StateError('session_changed');
          }
        }
      });
    } catch (_) {
      await _cleanup(key);
      rethrow;
    }
    if (previous?.isNotEmpty == true && previous != key) {
      await _cleanup(previous!);
    }
  }

  Future<void> delete(String key) async {
    if (sessionKeys.contains(key)) {
      await clearSession();
      return;
    }
    try {
      await _backend.delete(key);
    } catch (_) {}
    await _prefs.setString(key, '');
  }

  /// Disable reads and clear metadata before best-effort deletion. A new unique
  /// envelope committed later is never among these captured cleanup targets.
  Future<void> clearSession({
    Map<String, String> metadata = const {},
    bool Function()? shouldAccept,
  }) async {
    final cleanup = <String>{...sessionKeys};
    await AppDatabase.instance.db.transaction((tx) async {
      if (shouldAccept?.call() == false) throw StateError('session_changed');
      final active =
          (await tx.query(
                'app_settings',
                where: 'key=?',
                whereArgs: [activeSessionKey],
              )).firstOrNull?['value']
              as String?;
      if (active?.isNotEmpty == true) cleanup.add(active!);
      final known =
          (await tx.query(
            'app_settings',
            where: 'key=?',
            whereArgs: [knownVaultKeysKey],
          )).firstOrNull;
      if (known != null) {
        cleanup.addAll(
          (jsonDecode(known['value'] as String) as List).cast<String>(),
        );
      }
      for (final entry
          in {
            ...metadata,
            for (final key in sessionKeys) key: '',
            activeSessionKey: '',
            legacyRetiredKey: 'true',
            sessionDisabledKey: 'true',
            credentialRevisionKey: const Uuid().v4(),
          }.entries) {
        await tx.insert('app_settings', {
          'key': entry.key,
          'value': entry.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        if (shouldAccept?.call() == false) throw StateError('session_changed');
      }
    });
    for (final key in cleanup) {
      await _cleanup(key);
    }
  }

  Future<bool> _writeSecure(String key, String value) async {
    try {
      await _backend.write(key, value);
      return await _backend.read(key) == value;
    } catch (_) {
      return false;
    }
  }
}
