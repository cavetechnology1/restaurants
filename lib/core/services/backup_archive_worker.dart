import 'isolated_beta_runtime.dart';
import 'backup_product_identity.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

class BackupProgress {
  const BackupProgress(
    this.stage, {
    this.completedBytes = 0,
    this.totalBytes = 0,
    this.completedSteps = 0,
    this.totalSteps = 0,
  });
  final String stage;
  final int completedBytes, totalBytes;
  final int completedSteps, totalSteps;
  double? get fraction =>
      totalBytes > 0
          ? (completedBytes / totalBytes).clamp(0, 1).toDouble()
          : totalSteps > 0
          ? (completedSteps / totalSteps).clamp(0, 1).toDouble()
          : stage == 'done'
          ? 1
          : null;
}

typedef BackupProgressCallback = void Function(BackupProgress progress);

class BackupCancelled implements Exception {}

class BackupCancellation {
  bool cancelled = false;
  void Function()? _stop;
  void cancel() {
    cancelled = true;
    _stop?.call();
  }

  void check() {
    if (cancelled) throw BackupCancelled();
  }
}

Future<Map<String, dynamic>> runBackupArchiveWorker(
  Map<String, dynamic> job, {
  BackupProgressCallback? onProgress,
  BackupCancellation? cancellation,
}) async {
  cancellation?.check();
  IsolatedBetaRuntime.requireReady();
  final trustedJob = Map<String, dynamic>.from(job);
  // Never trust a caller-supplied worker root, even for an otherwise valid job.
  trustedJob.remove('betaRoot');
  if (IsolatedBetaRuntime.enabled) {
    trustedJob['betaRoot'] = IsolatedBetaRuntime.rootPath;
    await _guardJobPaths(trustedJob);
  }
  final port = ReceivePort();
  final complete = Completer<Map<String, dynamic>>();
  final subscription = port.listen((dynamic event) {
    if (event is! Map) {
      if (!complete.isCompleted) {
        complete.completeError(FileSystemException('Backup worker failed'));
      }
      return;
    }
    if (event['error'] != null) {
      if (!complete.isCompleted) {
        complete.completeError(
          FileSystemException('Backup verification failed: ${event['error']}'),
        );
      }
    } else if (event['done'] != null) {
      if (!complete.isCompleted) {
        complete.complete(Map<String, dynamic>.from(event['done'] as Map));
      }
    } else {
      onProgress?.call(
        BackupProgress(
          '${event['stage']}',
          completedBytes: event['completed'] as int? ?? 0,
          totalBytes: event['total'] as int? ?? 0,
        ),
      );
    }
  });
  final isolate = await Isolate.spawn(_archiveWorker, {
    ...trustedJob,
    'reply': port.sendPort,
  }, onError: port.sendPort);
  void stop() {
    isolate.kill(priority: Isolate.immediate);
    if (!complete.isCompleted) complete.completeError(BackupCancelled());
  }

  if (cancellation != null) {
    cancellation._stop = stop;
    if (cancellation.cancelled) stop();
  }
  try {
    return await complete.future;
  } finally {
    cancellation?._stop = null;
    isolate.kill();
    await subscription.cancel();
    port.close();
  }
}

Future<String> backupFileChecksum(String path) async {
  await IsolatedBetaRuntime.guardOwnedPath(path);
  return _checkedWorkerChecksum(path);
}

// Worker callers have already checked each path against the transferred root.
Future<String> _checkedWorkerChecksum(String path) async =>
    (await sha256.bind(File(path).openRead()).first).toString();
String? _safeName(String name) {
  final normalized = p.posix.normalize(name.replaceAll('\\', '/'));
  if (normalized == 'cave_restaurants.db' ||
      normalized == 'restaurants_legacy_disabled.db' ||
      normalized == 'backup-manifest.json') {
    return normalized;
  }
  if (normalized.startsWith('/') ||
      normalized.contains('..') ||
      normalized.contains(':')) {
    return null;
  }
  return [
        'product_images/',
        'logos/',
        'archives/',
        'portable_exports/',
      ].any(normalized.startsWith)
      ? normalized
      : null;
}

Future<Map<String, dynamic>> _extractVerified(
  String source,
  String destination,
  SendPort reply, {
  String? betaRoot,
}) async {
  if (IsolatedBetaRuntime.enabled) {
    await guardIsolatedBetaWorkerPath(source, betaRoot!);
    await guardIsolatedBetaWorkerPath(destination, betaRoot);
  }
  final input = InputFileStream(source);
  try {
    final archive = ZipDecoder().decodeStream(input);
    final files = <String, ArchiveFile>{};
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final name = _safeName(file.name);
      if (name == null) {
        continue; // Legacy backups can contain unsupported entries.
      }
      if (file.isSymbolicLink || files.containsKey(name)) {
        throw const FormatException('Duplicate or linked archive entry');
      }
      files[name] = file;
    }
    if (!files.containsKey('cave_restaurants.db') &&
        !files.containsKey('restaurants_legacy_disabled.db')) {
      throw const FormatException('Missing database');
    }
    if (files.containsKey('cave_restaurants.db') &&
        files.containsKey('restaurants_legacy_disabled.db')) {
      throw const FormatException(BackupProductIdentity.mismatch);
    }
    if (IsolatedBetaRuntime.enabled &&
        files.containsKey('restaurants_legacy_disabled.db')) {
      throw const FormatException(BackupProductIdentity.mismatch);
    }
    Map<String, dynamic>? manifest;
    final manifestFile = files.remove('backup-manifest.json');
    if (IsolatedBetaRuntime.enabled && manifestFile == null) {
      throw const FormatException(BackupProductIdentity.mismatch);
    }
    if (manifestFile != null) {
      manifest =
          jsonDecode(utf8.decode(manifestFile.content as List<int>))
              as Map<String, dynamic>;
      if (manifest['format'] != BackupProductIdentity.archiveFormat ||
          ![2, 3].contains(manifest['version'])) {
        throw const FormatException('Unsupported backup manifest');
      }
      if (IsolatedBetaRuntime.enabled ||
          manifest.containsKey('metadata') ||
          manifest['version'] == 3) {
        BackupProductIdentity.requireMatching(manifest['metadata']);
      }
      final expected =
          (manifest['files'] as List)
              .map((row) => (row as Map)['path'])
              .toSet();
      if (expected.length != files.length ||
          !expected.containsAll(files.keys)) {
        throw const FormatException('Archive file list mismatch');
      }
    }
    final total = files.values.fold<int>(0, (sum, file) => sum + file.size);
    var completed = 0;
    for (final entry in files.entries) {
      // Backups made by beta builds name the database restaurants_legacy_disabled.db.
      final outputName =
          entry.key == 'restaurants_legacy_disabled.db'
              ? 'cave_restaurants.db'
              : entry.key;
      final outputPath = p.joinAll([destination, ...outputName.split('/')]);
      if (IsolatedBetaRuntime.enabled) {
        await guardIsolatedBetaWorkerPath(outputPath, betaRoot!);
      }
      await File(outputPath).parent.create(recursive: true);
      final output = OutputFileStream(outputPath);
      try {
        entry.value.writeContent(output);
      } finally {
        await output.close();
      }
      if (manifest != null) {
        final record = (manifest['files'] as List).cast<Map>().firstWhere(
          (row) => row['path'] == entry.key,
        );
        if (await File(outputPath).length() != record['bytes'] ||
            await _checkedWorkerChecksum(outputPath) != record['sha256']) {
          throw const FormatException('File checksum mismatch');
        }
      }
      completed += entry.value.size;
      reply.send({
        'stage': 'verifying',
        'completed': completed,
        'total': total,
      });
    }
    return {
      'manifest': manifest,
      'files': [
        for (final name in files.keys)
          name == 'restaurants_legacy_disabled.db'
              ? 'cave_restaurants.db'
              : name,
      ],
      'totalBytes': total,
    };
  } finally {
    await input.close();
  }
}

void _archiveWorker(Map<String, dynamic> job) async {
  final reply = job['reply'] as SendPort;
  try {
    await _guardJobPaths(job);
    final betaRoot = job['betaRoot'] as String?;
    if (job['action'] == 'extract') {
      final result = await _extractVerified(
        job['source'] as String,
        job['destination'] as String,
        reply,
        betaRoot: betaRoot,
      );
      reply.send({'done': result});
      return;
    }
    final root = job['root'] as String, output = job['output'] as String;
    final entries = <Map<String, dynamic>>[
      {'path': 'cave_restaurants.db', 'source': job['snapshot']},
    ];
    for (final folder in ['product_images', 'logos', 'archives']) {
      final directory = Directory(p.join(root, folder));
      if (IsolatedBetaRuntime.enabled) {
        await guardIsolatedBetaWorkerPath(directory.path, betaRoot!);
      }
      if (!await directory.exists()) continue;
      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File &&
            !p
                .relative(entity.path, from: root)
                .split(p.separator)
                .any(
                  (part) =>
                      part.startsWith('.cave_') || part.startsWith('.restore_'),
                ) &&
            !entity.path.endsWith('.tmp') &&
            !entity.path.endsWith('.zip')) {
          entries.add({
            'path': p.relative(entity.path, from: root).replaceAll('\\', '/'),
            'source': entity.path,
          });
        }
      }
    }
    if (job['exportsRoot'] is String) {
      await for (final entity
          in Directory(job['exportsRoot'] as String).list()) {
        if (entity is File) {
          entries.add({
            'path': 'portable_exports/${p.basename(entity.path)}',
            'source': entity.path,
          });
        }
      }
    }
    var total = 0;
    for (final entry in entries) {
      if (IsolatedBetaRuntime.enabled) {
        await guardIsolatedBetaWorkerPath(entry['source'] as String, betaRoot!);
      }
      final bytes = await File(entry['source'] as String).length();
      entry['bytes'] = bytes;
      total += bytes;
    }
    final encoder = ZipFileEncoder();
    encoder.create(output, level: 1);
    final records = <Map<String, dynamic>>[];
    var completed = 0;
    try {
      for (final entry in entries) {
        if (IsolatedBetaRuntime.enabled) {
          await guardIsolatedBetaWorkerPath(
            entry['source'] as String,
            betaRoot!,
          );
        }
        final file = File(entry['source'] as String);
        final checksum = await _checkedWorkerChecksum(file.path);
        await encoder.addFile(file, entry['path'] as String, 1);
        records.add({
          'path': entry['path'],
          'bytes': entry['bytes'],
          'sha256': checksum,
        });
        completed += entry['bytes'] as int;
        reply.send({'stage': 'saving', 'completed': completed, 'total': total});
      }
      encoder.addArchiveFile(
        ArchiveFile.string(
          'backup-manifest.json',
          jsonEncode({
            'format': BackupProductIdentity.archiveFormat,
            'version': 3,
            'schemaVersion': job['schemaVersion'],
            'createdAt': DateTime.now().toUtc().toIso8601String(),
            'metadata': job['metadata'],
            'folders': [
              'product_images',
              'logos',
              'archives',
              'portable_exports',
            ],
            'files': records,
          }),
        ),
      );
    } finally {
      await encoder.close();
    }
    final verifyDirectory = await Directory(
      p.dirname(output),
    ).createTemp('.cave_verify_backup_');
    try {
      await _extractVerified(
        output,
        verifyDirectory.path,
        reply,
        betaRoot: betaRoot,
      );
    } finally {
      await verifyDirectory.delete(recursive: true);
    }
    reply.send({
      'done': {
        'sha256': await _checkedWorkerChecksum(output),
        'files': records.length,
        'totalBytes': total,
      },
    });
  } catch (error) {
    reply.send({
      'error':
          error is FormatException
              ? error.message
              : error.runtimeType.toString(),
    });
  }
}

// Runs in both caller and worker isolates. The worker independently checks the
// root ownership marker; main-isolate initialization state is not inherited.
Future<void> _guardJobPaths(Map<String, dynamic> job) async {
  if (!IsolatedBetaRuntime.enabled) return;
  final root = job['betaRoot'];
  if (root is! String) throw StateError('BETA_BACKUP_ROOT_REQUIRED');
  await guardIsolatedBetaWorkerPath(root, root);
  for (final key in [
    'source',
    'destination',
    'root',
    'snapshot',
    'output',
    'exportsRoot',
  ]) {
    final path = job[key];
    if (path != null) {
      if (path is! String) throw StateError('BETA_BACKUP_PATH_REQUIRED');
      await guardIsolatedBetaWorkerPath(path, root);
    }
  }
}
