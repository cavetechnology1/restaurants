import 'dart:convert';
import 'dart:io';
import 'package:uuid/uuid.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'cloud_commercial_status.dart';

/// Local non-secret intent only; never a license, membership or session token.
/// The caller supplies an app-private product-specific file. No default live
/// composition exists. Single-isolate, app-private paths only. No multi-isolate
/// serialization or power-cut/directory-fsync guarantee is claimed. Corruption or mismatched organization fails closed rather
/// than regenerating a key after a possibly successful remote write.
class CloudInstallationIntent {
  const CloudInstallationIntent({required this.binding, required this.key});
  final CloudProductBinding binding;
  final String key;
}

class FileCloudInstallationIntentStore {
  FileCloudInstallationIntentStore(
    this.file, {
    required this.product,
    this.targetBinding,
  }) {
    if (targetBinding != null &&
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(targetBinding!)) {
      throw ArgumentError('Invalid target binding');
    }
  }
  final File file;
  final String product;
  final String? targetBinding;
  static final Map<String, Future<void>> _tails = {};
  Future<CloudInstallationIntent> prepare(String organization) =>
      _schedule(organization, null);

  /// Caller must freshly verify cancellation online. This is local CAS only,
  /// not authority or a remote subscription change.
  Future<CloudInstallationIntent> rotateCanceledRequest(
    CloudProductBinding expected,
  ) {
    if (expected.product != product ||
        expected.targetBinding != targetBinding) {
      throw StateError('Wrong product or target');
    }
    return _schedule(expected.organization, expected);
  }

  Future<CloudInstallationIntent> _schedule(
    String organization,
    CloudProductBinding? rotateFrom,
  ) async {
    if (!{'pos', 'restaurants'}.contains(product) || !_id(organization)) {
      throw StateError('Invalid installation intent');
    }
    await file.parent.create(recursive: true);
    final key = path.join(
      await file.parent.resolveSymbolicLinks(),
      path.basename(file.path),
    );
    final task = (_tails[key] ?? Future<void>.value()).then(
      (_) => _prepare(organization, rotateFrom),
    );
    final tail = task.then<void>((_) {}, onError: (_) {});
    _tails[key] = tail;
    tail.then((_) {
      if (identical(_tails[key], tail)) _tails.remove(key);
    });
    return task;
  }

  Future<CloudInstallationIntent> _prepare(
    String organization,
    CloudProductBinding? rotateFrom,
  ) async {
    if (!{'pos', 'restaurants'}.contains(product) || !_id(organization)) {
      throw StateError('Invalid installation intent');
    }
    // Lock file is distinct so atomic rename never replaces the lock inode.
    await file.parent.create(recursive: true);
    final lock = await File('${file.path}.lock').open(mode: FileMode.append);
    var locked = false;
    try {
      await lock.lock(FileLock.exclusive);
      locked = true;
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw StateError('Invalid installation intent path');
      }
      final temporary = File('${file.path}.pending');
      if (await FileSystemEntity.type(temporary.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw StateError('Installation intent recovery required');
      }
      if (await file.exists()) {
        if (await file.length() > 8192) {
          throw StateError('Invalid installation intent');
        }
        final value = jsonDecode(await file.readAsString());
        if (value is! Map<String, dynamic> ||
            (value.keys.toList()..sort()).join(',') !=
                (targetBinding == null
                    ? 'instance,key,organization,product,schema,subscription'
                    : 'instance,key,organization,product,schema,subscription,targetBinding') ||
            value['schema'] != (targetBinding == null ? 1 : 2) ||
            value['targetBinding'] != targetBinding ||
            value['schema'] is! int ||
            value['product'] != product ||
            value['organization'] != organization ||
            ![
              value['organization'],
              value['instance'],
              value['key'],
              value['subscription'],
            ].every(_id)) {
          throw StateError('Existing installation intent needs reconciliation');
        }
        if (rotateFrom != null) {
          if (rotateFrom.instance != value['instance'] ||
              rotateFrom.subscription != value['subscription']) {
            throw StateError('Installation intent changed');
          }
          value['subscription'] = const Uuid().v4();
          await temporary.writeAsString(jsonEncode(value), flush: true);
          await temporary.rename(file.path);
        }
        return CloudInstallationIntent(
          binding: CloudProductBinding(
            organization: organization,
            targetBinding: targetBinding,
            product: product,
            instance: value['instance'],
            subscription: value['subscription'],
          ),
          key: value['key'],
        );
      }
      // A surviving temporary record means prior durability is uncertain; do not
      // silently create a second installation/idempotency key.
      if (rotateFrom != null) {
        throw StateError('Existing installation intent required');
      }
      const uuid = Uuid();
      final intent = CloudInstallationIntent(
        binding: CloudProductBinding(
          organization: organization,
          targetBinding: targetBinding,
          product: product,
          instance: uuid.v4(),
          subscription: uuid.v4(),
        ),
        key: uuid.v4(),
      );
      await temporary.writeAsString(
        jsonEncode({
          'schema': targetBinding == null ? 1 : 2,
          if (targetBinding != null) 'targetBinding': targetBinding!,
          ...intent.binding.toQuery(),
          'key': intent.key,
        }),
        flush: true,
      );
      await temporary.rename(file.path);
      return intent;
    } finally {
      if (locked) await lock.unlock();
      await lock.close();
    }
  }

  static bool _id(Object? v) =>
      v is String &&
      RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(v) &&
      !{
        '__proto__',
        'prototype',
        'constructor',
        'toString',
        'valueOf',
        'hasOwnProperty',
      }.contains(v);
}

class CloudOrganizationIntent {
  const CloudOrganizationIntent({
    required this.organization,
    required this.name,
    required this.key,
  });
  final String organization, name, key;
}

/// Use a separate product-specific file from the installation binding intent.
/// The exact normalized name hash binds retries without storing session tokens.
class FileCloudOrganizationIntentStore {
  FileCloudOrganizationIntentStore(
    File file, {
    required String product,
    String? targetBinding,
  }) : _store = FileCloudInstallationIntentStore(
         file,
         product: product,
         targetBinding: targetBinding,
       );
  final FileCloudInstallationIntentStore _store;
  Future<CloudOrganizationIntent> prepare(String name) async {
    if (name != name.trim() ||
        name.isEmpty ||
        name.length > 160 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) {
      throw StateError('Invalid organization name');
    }
    final intent = await _store.prepare(
      sha256.convert(utf8.encode(name)).toString(),
    );
    return CloudOrganizationIntent(
      organization: intent.binding.instance,
      name: name,
      key: intent.key,
    );
  }
}
