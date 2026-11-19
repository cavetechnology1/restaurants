import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'cloud_commercial_status.dart';

/// Non-secret, immutable attempt descriptor persisted BEFORE any accept request.
/// Never rebase an uncertain retry to a newer generation. Single-isolate private
/// paths only; no power-cut or multi-isolate durability guarantee is claimed.
class FileCloudEnrollmentAttemptStore {
  FileCloudEnrollmentAttemptStore(this.file, {this.targetBinding}) {
    if (targetBinding != null &&
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(targetBinding!)) {
      throw ArgumentError('Invalid target binding');
    }
  }
  final File file;
  final String? targetBinding;
  static final Map<String, Future<void>> _tails = {};
  Future<int> prepare(
    CloudProductBinding binding,
    String plan,
    int revision,
    Future<int> Function() loadGeneration,
  ) async {
    if (binding.targetBinding != targetBinding) {
      throw StateError('Wrong enrollment target');
    }
    await file.parent.create(recursive: true);
    final key = path.join(
      await file.parent.resolveSymbolicLinks(),
      path.basename(file.path),
    );
    final task = (_tails[key] ?? Future<void>.value()).then(
      (_) => _prepare(binding, plan, revision, loadGeneration),
    );
    final tail = task.then<void>((_) {}, onError: (_) {});
    _tails[key] = tail;
    tail.then((_) {
      if (identical(_tails[key], tail)) _tails.remove(key);
    });
    return task;
  }

  Future<int> _prepare(
    CloudProductBinding binding,
    String plan,
    int revision,
    Future<int> Function() loadGeneration,
  ) async {
    final descriptor = <String, Object>{
      'schema': targetBinding == null ? 1 : 2,
      if (targetBinding != null) 'targetBinding': targetBinding!,
      ...binding.toQuery(),
      'plan': plan,
      'revision': revision,
    };
    if (!{'pos', 'restaurants'}.contains(binding.product) ||
        ![
          ...binding.toQuery().values,
          plan,
        ].every((v) => RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(v)) ||
        revision < 1 ||
        revision > 9007199254740991) {
      throw StateError('Invalid enrollment attempt');
    }
    final lock = await File('${file.path}.lock').open(mode: FileMode.append);
    var locked = false;
    try {
      await lock.lock(FileLock.exclusive);
      locked = true;
      final kind = await FileSystemEntity.type(file.path, followLinks: false);
      final pending = File('${file.path}.pending');
      if ((kind != FileSystemEntityType.file &&
              kind != FileSystemEntityType.notFound) ||
          await FileSystemEntity.type(pending.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
        throw StateError('Enrollment attempt recovery required');
      }
      if (kind == FileSystemEntityType.file) {
        if (await file.length() > 8192) {
          throw StateError('Invalid enrollment attempt');
        }
        final row = jsonDecode(await file.readAsString());
        if (row is! Map<String, dynamic> ||
            row.length != descriptor.length + 1 ||
            descriptor.entries.any((e) => row[e.key] != e.value) ||
            row['generation'] is! int ||
            row['generation'] < 0 ||
            row['generation'] >= 9007199254740991) {
          throw StateError(
            'Existing enrollment attempt requires reconciliation',
          );
        }
        return row['generation'] as int;
      }
      final generation = await loadGeneration();
      if (generation < 0 || generation >= 9007199254740991) {
        throw StateError('Invalid enrollment generation');
      }
      await pending.writeAsString(
        jsonEncode({...descriptor, 'generation': generation}),
        flush: true,
      );
      await pending.rename(file.path);
      return generation;
    } finally {
      if (locked) await lock.unlock();
      await lock.close();
    }
  }
}
