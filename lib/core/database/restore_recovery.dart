import 'dart:convert';
import '../services/isolated_beta_runtime.dart';
import 'dart:io';
import 'package:path/path.dart' as p;

/// A durable restore journal keeps the previous data until the new database
/// opens successfully. Startup rolls back an interrupted replacement.
class RestoreRecovery {
  static const names = [
    'cave_restaurants.db',
    'restaurants_legacy_disabled.db',
    'product_images',
    'logos',
    'archives',
  ];
  static Future<void> remove(String path) async {
    await IsolatedBetaRuntime.guardRestoreRemoval(path);
    await _remove(path);
  }

  static Future<void> _remove(String path) async {
    await IsolatedBetaRuntime.guardOwnedPath(path);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      await Directory(path).delete(recursive: true);
    } else if (type != FileSystemEntityType.notFound) {
      await File(path).delete();
    }
  }

  static Future<void> move(String from, String to) async {
    await IsolatedBetaRuntime.guardRestoreMove(from, to);
    await _move(from, to);
  }

  static Future<void> _move(String from, String to) async {
    await IsolatedBetaRuntime.guardOwnedPath(from);
    await IsolatedBetaRuntime.guardOwnedPath(to);
    final type = await FileSystemEntity.type(from, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      await Directory(from).rename(to);
    } else if (type == FileSystemEntityType.file) {
      await File(from).rename(to);
    } else {
      throw FileSystemException('Unsupported restore entry', from);
    }
  }

  static Future<void> recover(String root) async {
    if (IsolatedBetaRuntime.enabled) {
      await IsolatedBetaRuntime.guardOwnedPath(root);
      if (root != IsolatedBetaRuntime.rootPath) {
        throw FileSystemException('BETA_RESTORE_ROOT_MISMATCH', root);
      }
      await IsolatedBetaRuntime.guardDataFiles();
    }
    final marker = File(p.join(root, '.restore-state.json'));
    if (!await marker.exists()) return;
    final state =
        jsonDecode(await marker.readAsString()) as Map<String, dynamic>;
    final work = p.normalize(p.join(root, state['work'] as String));
    if (state['version'] != 1 ||
        !p.isWithin(root, work) ||
        !p.basename(work).startsWith('.restore_')) {
      throw const FormatException('Invalid restore journal');
    }
    final previous = p.join(work, 'previous');
    for (final entry in (state['entries'] as List).cast<Map>()) {
      final name = entry['name'] as String;
      if (!names.contains(name)) {
        throw const FormatException('Invalid restore entry');
      }
      final live = p.join(root, name), saved = p.join(previous, name);
      final savedType = await FileSystemEntity.type(saved, followLinks: false);
      if (savedType != FileSystemEntityType.notFound) {
        await _remove(live);
        await _move(saved, live);
      } else if (entry['existed'] == false) {
        await _remove(live);
      }
    }
    for (final suffix in ['-wal', '-shm']) {
      await _remove(p.join(root, 'cave_restaurants.db$suffix'));
    }
    await marker.delete();
    if (await Directory(work).exists()) {
      await Directory(work).delete(recursive: true);
    }
  }
}
