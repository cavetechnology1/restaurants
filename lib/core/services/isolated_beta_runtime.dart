import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// Normal-app storage channel, not a paid grant or an online integration flag.
/// Real entrypoints use native Bundle.main identity, never a HOME/root override.
abstract final class IsolatedBetaRuntime {
  static const enabled = bool.fromEnvironment('CAVE_ISOLATED_BETA');
  static const incompatibleFlagsRequested =
      bool.fromEnvironment('CAVE_ACCOUNTS_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_CANONICAL_PROFILE_ENABLED') ||
      bool.fromEnvironment('CAVE_RESTAURANTS_CANONICAL_PROFILE_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_LEGACY_SHOPS_ENABLED') ||
      bool.fromEnvironment('CAVE_NATIVE_CLOUD_SETUP_ENABLED') ||
      bool.fromEnvironment('CAVE_NATIVE_PAID_DELIVERY_ENABLED') ||
      String.fromEnvironment('CAVE_NATIVE_PAID_TRUST_MANIFEST') != '' ||
      String.fromEnvironment(
            'CAVE_RESTAURANTS_PAID_DELIVERY_ACCEPTANCE_SHA256',
          ) !=
          '' ||
      String.fromEnvironment('CAVE_POS_PAID_DELIVERY_ACCEPTANCE_SHA256') !=
          '' ||
      bool.fromEnvironment('CAVE_POS_RESTAURANT_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_QA') ||
      bool.fromEnvironment('CAVE_NATIVE_INGREDIENT_RESTART_QA') ||
      bool.fromEnvironment('CAVE_QA_INGREDIENT_ACTIVATION');
  static const canonicalAppId = 'technology.cave.restaurants';
  static const canonicalAppName = 'Cave Restaurants';
  static const betaAppId = 'technology.cave.restaurants.beta';
  static const betaAppName = 'Cave Restaurants Beta';
  static const appId = enabled ? betaAppId : canonicalAppId;
  static const appName = enabled ? betaAppName : canonicalAppName;
  static const databaseFileName = 'cave_restaurants.db';
  static const identityChannel = 'technology.cave.restaurants/build_identity';
  static const markerName = '.isolated-beta-owner.json';

  static bool _ready = false;
  static int _networkAttempts = 0;
  static int get networkAttemptCount => _networkAttempts;
  @visibleForTesting
  static void resetNetworkDiagnosticsForTesting() {
    _networkAttempts = 0;
  }

  static String? _root;
  static Map<String, String>? _identity;
  static Future<void>? _preparing;
  static PathProviderPlatform? _previousPaths;
  static HttpOverrides? _previousHttp;

  static Map<String, String> get packageIdentity {
    requireReady();
    if (_identity == null) throw StateError('BETA_IDENTITY_UNAVAILABLE');
    return Map.unmodifiable(_identity!);
  }

  static String get rootPath {
    requireReady();
    if (_root == null) throw StateError('BETA_ROOT_UNAVAILABLE');
    return _root!;
  }

  static void requireReady() {
    if (enabled && !_ready) throw StateError('BETA_NOT_INITIALIZED');
  }

  /// Test seams supply metadata/noncreating lookup callbacks, not a runtime root option.
  /// On macOS even canonical mode proves its bundle before any business IO.
  /// Other canonical platforms retain their existing startup and label fallback.
  static Future<void> prepare({
    Future<Map<String, String>> Function()? identityProbe,
    Future<String?> Function()? supportCandidateProbe,
    bool? isMacOS,
    bool? isWeb,
  }) {
    if (_ready) return Future.value();
    if (_preparing != null) return _preparing!;
    final operation = _prepare(
      identityProbe,
      supportCandidateProbe,
      isMacOS,
      isWeb,
    );
    _preparing = operation;
    return operation.whenComplete(() {
      _preparing = null;
    });
  }

  static Future<void> _prepare(
    Future<Map<String, String>> Function()? probe,
    Future<String?> Function()? candidateProbe,
    bool? macOS,
    bool? web,
  ) async {
    // Never evaluate dart:io Platform getters on canonical web startup.
    if (web ?? kIsWeb) {
      if (enabled) throw UnsupportedError('ISOLATED_BETA_MACOS_ONLY');
      return;
    }
    if (!(macOS ?? Platform.isMacOS)) {
      if (enabled) throw UnsupportedError('ISOLATED_BETA_MACOS_ONLY');
      return;
    }
    if (enabled && incompatibleFlagsRequested) {
      throw StateError('BETA_INCOMPATIBLE_BUILD_FLAGS');
    }
    final info = await (probe ?? _nativeIdentity)();
    if (info['appId'] != appId) throw StateError('APP_IDENTITY_MISMATCH');
    if (!enabled) {
      // Version/name fallback remains the responsibility of AppInfoService.
      _identity = Map.unmodifiable(info);
      _ready = true;
      return;
    }
    if (info['appName'] != betaAppName ||
        !_known(info['appVersion']) ||
        !_known(info['appBuild'])) {
      throw StateError('BETA_PACKAGE_METADATA_UNAVAILABLE');
    }
    // Pinned PathProviderFoundation eagerly mkdirs before returning. Obtain a
    // noncreating native candidate first, then guard all ancestors before IO.
    final raw = await (candidateProbe ?? _nativeSupportCandidate)();
    if (raw == null) throw StateError('BETA_ROOT_UNAVAILABLE');
    _rootSyntax(raw);
    await _noLinks(raw);
    await Directory(raw).create(recursive: true);
    await _noLinks(raw);
    if (await Directory(raw).resolveSymbolicLinks() != raw) {
      throw FileSystemException('BETA_ROOT_ALIAS', raw);
    }
    final marker = File(p.join(raw, markerName));
    if (!await marker.exists()) {
      if (!await Directory(raw).list(followLinks: false).isEmpty) {
        throw FileSystemException('BETA_UNOWNED_EXISTING_ROOT', raw);
      }
      await marker.create(exclusive: true);
      await marker.writeAsString(jsonEncode(_marker), flush: true);
    }
    await _checkMarker(raw);
    await _guardDataPaths(raw);
    for (final name in ['tmp', 'documents', 'exports', 'library', 'cache']) {
      final child = p.join(raw, name);
      await _noLinks(child);
      await Directory(child).create();
      await _noLinks(child);
    }
    // Publish readiness only after all failure-prone identity/root checks.
    _identity = Map.unmodifiable(info);
    _root = raw;
    _previousPaths = PathProviderPlatform.instance;
    _previousHttp = HttpOverrides.current;
    PathProviderPlatform.instance = _PrivatePaths(raw);
    HttpOverrides.global = _NoBetaNetwork();
    _ready = true;
  }

  static bool _known(String? value) =>
      value != null &&
      value.trim().isNotEmpty &&
      value.trim().toLowerCase() != 'unknown';

  static Future<Map<String, String>> _nativeIdentity() async {
    final result = await const MethodChannel(identityChannel)
        .invokeMapMethod<String, dynamic>('identity')
        .timeout(const Duration(seconds: 3));
    if (result == null) throw StateError('APP_IDENTITY_UNAVAILABLE');
    return {
      for (final entry in result.entries)
        if (entry.value is String) entry.key: entry.value as String,
    };
  }

  static Future<String?> _nativeSupportCandidate() =>
      const MethodChannel(identityChannel)
          .invokeMethod<String>('betaSupportCandidate')
          .timeout(const Duration(seconds: 3));

  static Future<void> guardOwnedPath(String path) async {
    if (!enabled) return;
    requireReady();
    await guardIsolatedBetaWorkerPath(path, rootPath);
  }

  static void guardOwnedPathSync(String path) {
    if (!enabled) return;
    requireReady();
    _contained(path, rootPath);
    _noLinksSync(rootPath);
    _noLinksSync(path);
    final marker = File(p.join(rootPath, markerName));
    _noLinksSync(marker.path);
    if (FileSystemEntity.typeSync(marker.path, followLinks: false) !=
            FileSystemEntityType.file ||
        marker.lengthSync() > 4096) {
      throw FileSystemException('BETA_INVALID_ROOT_MARKER', marker.path);
    }
    _validateMarker(jsonDecode(marker.readAsStringSync()));
  }

  /// SQLite may read siblings even for a read-only database handle.
  static Future<void> guardSqliteFile(String path) async {
    if (!enabled) return;
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      await guardOwnedPath('$path$suffix');
    }
  }

  static Future<Directory> createTemporaryDirectory(String prefix) async {
    if (!enabled) return Directory.systemTemp.createTemp(prefix);
    final base = p.join(rootPath, 'tmp');
    await guardOwnedPath(base);
    return Directory(base).createTemp(prefix);
  }

  static Future<void> guardDataFiles() async {
    if (!enabled) return;
    requireReady();
    await _guardDataPaths(rootPath);
  }

  static Future<void> _guardDataPaths(String root) async {
    await _checkMarker(root);
    for (final file in [
      databaseFileName,
      'pos_desktop.db',
      'restaurants_legacy_disabled.db',
    ]) {
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final path = p.join(root, '$file$suffix');
        await _noLinks(path);
        if (await FileSystemEntity.type(path, followLinks: false) ==
            FileSystemEntityType.directory) {
          throw FileSystemException('BETA_INVALID_DATABASE_ENTRY', path);
        }
      }
    }
    for (final name in [
      'backups',
      'receipts',
      'product_images',
      'logos',
      'archives',
      'customer_display',
      'tmp',
      'documents',
      'exports',
      'library',
      'cache',
    ]) {
      final path = p.join(root, name);
      await _noLinks(path);
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.directory) {
        throw FileSystemException('BETA_INVALID_PRIVATE_DIRECTORY', path);
      }
    }
    final temporaryJournal = p.join(root, '.restore-state.json.tmp');
    await _noLinks(temporaryJournal);
    if (await FileSystemEntity.type(temporaryJournal, followLinks: false) ==
        FileSystemEntityType.directory) {
      throw FileSystemException(
        'BETA_INVALID_RESTORE_JOURNAL',
        temporaryJournal,
      );
    }
    final journal = File(p.join(root, '.restore-state.json'));
    await _noLinks(journal.path);
    final journalType = await FileSystemEntity.type(
      journal.path,
      followLinks: false,
    );
    if (journalType == FileSystemEntityType.notFound) return;
    if (journalType != FileSystemEntityType.file ||
        await journal.length() > 65536) {
      throw FileSystemException('BETA_INVALID_RESTORE_JOURNAL', journal.path);
    }
    final state = jsonDecode(await journal.readAsString());
    if (state is! Map ||
        state.length != 3 ||
        state['version'] != 1 ||
        state['work'] is! String ||
        state['entries'] is! List) {
      throw const FormatException('BETA_INVALID_RESTORE_JOURNAL');
    }
    final work = state['work'] as String;
    if (p.basename(work) != work ||
        !work.startsWith('.restore_') ||
        work.length == '.restore_'.length) {
      throw const FormatException('BETA_INVALID_RESTORE_WORK');
    }
    final workPath = p.join(root, work);
    for (final directory in [
      workPath,
      p.join(workPath, 'previous'),
      p.join(workPath, 'candidate'),
    ]) {
      await _noLinks(directory);
      if (await FileSystemEntity.type(directory, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FormatException('BETA_INVALID_RESTORE_WORK');
      }
    }
    final entries = state['entries'] as List;
    final order = [databaseFileName, 'product_images', 'logos', 'archives'];
    final allowed = order.toSet();
    final names = <String>{};
    var lastNameIndex = -1, lastStage = 2;
    var seenMiddle = false;
    if (!{1, 4}.contains(entries.length) ||
        entries.first is! Map ||
        (entries.first as Map)['name'] != databaseFileName) {
      throw const FormatException('BETA_INVALID_RESTORE_ENTRIES');
    }
    Future<bool> present(String path, FileSystemEntityType expected) async {
      await _noLinks(path);
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return false;
      if (type != expected) {
        throw FileSystemException('BETA_INVALID_RESTORE_TYPE', path);
      }
      return true;
    }

    for (final entry in entries) {
      if (entry is! Map ||
          entry.length != 2 ||
          entry['name'] is! String ||
          entry['existed'] is! bool ||
          !allowed.contains(entry['name']) ||
          !names.add(entry['name'] as String)) {
        throw const FormatException('BETA_INVALID_RESTORE_ENTRY');
      }
      final name = entry['name'] as String;
      final nameIndex = order.indexOf(name);
      if (nameIndex <= lastNameIndex) {
        throw const FormatException('BETA_INVALID_RESTORE_ORDER');
      }
      lastNameIndex = nameIndex;
      final expected =
          name == databaseFileName
              ? FileSystemEntityType.file
              : FileSystemEntityType.directory;
      final live = await present(p.join(root, name), expected);
      final previous = await present(
        p.join(workPath, 'previous', name),
        expected,
      );
      final candidate = await present(
        p.join(workPath, 'candidate', name),
        expected,
      );
      if (name == databaseFileName) {
        for (final folder in ['previous', 'candidate']) {
          for (final suffix in ['-wal', '-shm', '-journal']) {
            await present(
              p.join(workPath, folder, '$name$suffix'),
              FileSystemEntityType.file,
            );
          }
        }
      }
      // Only forward states emitted around the two atomic rename operations.
      // A journal has no rollback progress proof: ambiguous rollback remnants
      // are retained for review rather than guessed or destructively repaired.
      final valid =
          entry['existed'] == true
              ? (live && !previous && candidate) ||
                  (!live && previous && candidate) ||
                  (live && previous && !candidate)
              : (!live && !previous && candidate) ||
                  (live && !previous && !candidate);
      if (!valid) throw const FormatException('BETA_AMBIGUOUS_RESTORE_STATE');
      final stage = candidate ? (previous ? 1 : 0) : 2;
      if (stage > lastStage || (stage == 1 && seenMiddle)) {
        throw const FormatException('BETA_IMPOSSIBLE_RESTORE_PROGRESS');
      }
      lastStage = stage;
      if (stage == 1) seenMiddle = true;
    }
  }

  /// Outside validated rollback, recovery only removes known SQLite sidecars.
  static Future<void> guardRestoreRemoval(String path) async {
    if (!enabled) return;
    await guardOwnedPath(path);
    final allowed = {
      for (final suffix in ['-wal', '-shm', '-journal'])
        p.join(rootPath, '$databaseFileName$suffix'),
    };
    if (!allowed.contains(path)) {
      throw FileSystemException('BETA_DESTRUCTIVE_TARGET_REFUSED', path);
    }
  }

  /// Only the forward move pairs emitted by BackupService may use the public
  /// primitive. Recovery uses private operations after one complete validation.
  static Future<void> guardRestoreMove(String from, String to) async {
    if (!enabled) return;
    await guardOwnedPath(from);
    await guardOwnedPath(to);
    final allowed = {databaseFileName, 'product_images', 'logos', 'archives'};
    if (!allowed.contains(p.basename(from)) ||
        p.basename(from) != p.basename(to)) {
      throw FileSystemException('BETA_DESTRUCTIVE_TARGET_REFUSED', to);
    }
    await guardDataFiles();
    final marker = File(p.join(rootPath, '.restore-state.json'));
    if (!await marker.exists()) {
      throw const FormatException('BETA_RESTORE_JOURNAL_REQUIRED');
    }
    final state = jsonDecode(await marker.readAsString()) as Map;
    final work = p.join(rootPath, state['work'] as String);
    final entries = (state['entries'] as List).cast<Map>();
    var permitted = false;
    for (final entry in entries) {
      final name = entry['name'] as String;
      final live = p.join(rootPath, name);
      if ((entry['existed'] == true &&
              from == live &&
              to == p.join(work, 'previous', name)) ||
          (from == p.join(work, 'candidate', name) && to == live)) {
        permitted = true;
        break;
      }
    }
    if (!permitted ||
        await FileSystemEntity.type(to, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw FileSystemException('BETA_DESTRUCTIVE_TARGET_REFUSED', to);
    }
  }

  static Future<void> guardCustomerDisplayDirectory(String path) async {
    if (!enabled) return;
    await guardOwnedPath(path);
    if (path != p.join(rootPath, 'customer_display')) {
      throw FileSystemException('BETA_CUSTOMER_DISPLAY_ASSET_REFUSED', path);
    }
  }

  /// A persisted preference is not fresh picker consent. Fail before creating
  /// FileImage or forwarding a path to another display/LAN configuration.
  static bool customerDisplayAssetReadable(String path) {
    if (!enabled) return true;
    try {
      guardOwnedPathSync(path);
      _customerDisplayAssetSyntax(path);
      return FileSystemEntity.typeSync(path, followLinks: false) ==
          FileSystemEntityType.file;
    } catch (_) {
      return false;
    }
  }

  static void _customerDisplayAssetSyntax(String path) {
    if (p.dirname(path) != p.join(rootPath, 'customer_display') ||
        !p.basename(path).startsWith('promo_')) {
      throw FileSystemException('BETA_CUSTOMER_DISPLAY_ASSET_REFUSED', path);
    }
  }

  static Future<void> guardCustomerDisplayAsset(String path) async {
    if (!enabled) return;
    await guardOwnedPath(path);
    _customerDisplayAssetSyntax(path);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw FileSystemException('BETA_CUSTOMER_DISPLAY_ASSET_REFUSED', path);
    }
  }

  /// Process-state reset only: never removes or rewrites a data directory.
  @visibleForTesting
  static void resetForTesting() {
    if (_previousPaths != null) PathProviderPlatform.instance = _previousPaths!;
    if (_ready && enabled) HttpOverrides.global = _previousHttp;
    _previousPaths = null;
    _previousHttp = null;
    _ready = false;
    _root = null;
    _identity = null;
    _preparing = null;
    _networkAttempts = 0;
  }
}

const _marker = <String, Object>{
  'version': 1,
  'channel': 'isolated-beta',
  'appId': IsolatedBetaRuntime.betaAppId,
  'product': IsolatedBetaRuntime.canonicalAppId,
};

void _validateMarker(Object? value) {
  if (value is! Map ||
      value.length != _marker.length ||
      _marker.entries.any((entry) => value[entry.key] != entry.value)) {
    throw const FormatException('BETA_INVALID_ROOT_MARKER');
  }
}

void _pathSyntax(String path) {
  if (!p.isAbsolute(path) ||
      p.normalize(path) != path ||
      path.contains('\u0000')) {
    throw FileSystemException('BETA_PATH_NOT_CANONICAL', path);
  }
}

void _rootSyntax(String root) {
  _pathSyntax(root);
  final parts = p.split(root);
  if (parts.length < 4 ||
      parts.last != IsolatedBetaRuntime.betaAppId ||
      parts[parts.length - 2] != 'Application Support' ||
      parts[parts.length - 3] != 'Library' ||
      parts.contains(IsolatedBetaRuntime.canonicalAppId) ||
      parts.contains('technology.cave.pos') ||
      parts.contains('technology.cave.restaurants')) {
    throw FileSystemException('BETA_ROOT_NAMESPACE_MISMATCH', root);
  }
}

void _contained(String path, String root) {
  _rootSyntax(root);
  _pathSyntax(path);
  if (path != root && !p.isWithin(root, path)) {
    throw FileSystemException('BETA_PATH_OUTSIDE_ROOT', path);
  }
}

Iterable<String> _ancestors(String path) sync* {
  final parts = p.split(path);
  var current = parts.first;
  yield current;
  for (final part in parts.skip(1)) {
    current = p.join(current, part);
    yield current;
  }
}

Future<void> _noLinks(String path) async {
  for (final current in _ancestors(path)) {
    final type = await FileSystemEntity.type(current, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw FileSystemException('BETA_LINK_REFUSED', current);
    }
  }
}

void _noLinksSync(String path) {
  for (final current in _ancestors(path)) {
    if (FileSystemEntity.typeSync(current, followLinks: false) ==
        FileSystemEntityType.link) {
      throw FileSystemException('BETA_LINK_REFUSED', current);
    }
  }
}

Future<void> _checkMarker(String root) async {
  _rootSyntax(root);
  await _noLinks(root);
  final marker = File(p.join(root, IsolatedBetaRuntime.markerName));
  await _noLinks(marker.path);
  if (await FileSystemEntity.type(marker.path, followLinks: false) !=
          FileSystemEntityType.file ||
      await marker.length() > 4096) {
    throw FileSystemException('BETA_INVALID_ROOT_MARKER', marker.path);
  }
  _validateMarker(jsonDecode(await marker.readAsString()));
}

/// Stateless worker-isolate boundary. Never calls Flutter, keychain or SQLite.
Future<void> guardIsolatedBetaWorkerPath(String path, String root) async {
  _contained(path, root);
  await _checkMarker(root);
  await _noLinks(path);
}

class _PrivatePaths extends PathProviderPlatform {
  _PrivatePaths(this.root);
  final String root;
  Future<String> path(String? child) async {
    final value = child == null ? root : p.join(root, child);
    await IsolatedBetaRuntime.guardOwnedPath(value);
    return value;
  }

  @override
  Future<String?> getApplicationSupportPath() => path(null);
  @override
  Future<String?> getTemporaryPath() => path('tmp');
  @override
  Future<String?> getApplicationDocumentsPath() => path('documents');
  @override
  Future<String?> getDownloadsPath() => path('exports');
  @override
  Future<String?> getLibraryPath() => path('library');
  @override
  Future<String?> getApplicationCachePath() => path('cache');
}

class _NoBetaNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    IsolatedBetaRuntime._networkAttempts++;
    throw StateError('ISOLATED_BETA_NETWORK_DISABLED');
  }
}
