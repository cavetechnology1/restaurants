import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'cloud_commercial_models.dart';
import 'cloud_commercial_gateway.dart';

class CloudCommercialIntent {
  CloudCommercialIntent._(
    this.id,
    this.scope,
    this.command,
    Map<String, String> target,
    this.createdAt,
  ) : target = Map.unmodifiable(target);
  final String id;
  final CloudCommercialScope scope;
  final Map<String, Object?> command;
  final Map<String, String> target;
  final DateTime createdAt;
  Map<String, Object?> toStorage() => {
    'id': id,
    'scope': scope.toStorage(),
    'command': command,
    'target': target,
    'createdAt': createdAt.millisecondsSinceEpoch,
  };
}

abstract interface class CloudCommercialIntentStore {
  Future<List<CloudCommercialIntent>> list(CloudCommercialScope scope);
  Future<CloudCommercialIntent> prepare(
    CloudCommercialScope scope,
    Map<String, Object?> command,
    Map<String, String> target, {
    bool requireNew = true,
  });
  Future<void> resolve(
    CloudCommercialScope scope,
    CloudCommercialIntent intent,
  );
}

String commercialIntentId(
  CloudCommercialScope scope,
  Map<String, Object?> command,
  Map<String, String> target,
) {
  validateCommercialCommand(scope, command, enforceRole: false);
  if (!commercialWriteActions.contains(command['action'])) commercialBad();
  final control = command['action'] == 'subscription.mutate';
  commercialMap(
    target,
    control
        ? 'instance,organization,product,subscription'
        : 'instance,order,organization,product,subscription',
  );
  for (final value in target.values) {
    commercialId(value);
  }
  scope.check(target);
  for (final key in ['subscription', 'order']) {
    if (command.containsKey(key) && command[key] != target[key]) {
      commercialBad();
    }
  }
  final resource =
      control
          ? [
            'subscription-control',
            scope.organization,
            scope.product,
            target['subscription'],
          ]
          : command['action'] == 'payment.checkout'
          ? ['payment-checkout', target['order']]
          : [
            'payment-prepare',
            scope.organization,
            scope.product,
            target['subscription'],
          ];
  return sha256
      .convert(
        utf8.encode(
          jsonEncode(
            scope.targetBinding == null
                ? resource
                : [scope.targetBinding, ...resource],
          ),
        ),
      )
      .toString();
}

/// App-private, non-secret exact commands only. Atomic rename + flush and a
/// retained lock inode provide same-isolate serialized recovery. No power-cut,
/// directory-fsync or multi-isolate durability guarantee is asserted. Surviving
/// temporary/corrupt records fail closed; never clear them to start replacements.
class FileCloudCommercialIntentStore implements CloudCommercialIntentStore {
  FileCloudCommercialIntentStore(
    this.file, {
    DateTime Function()? now,
    this.targetBinding,
  }) : now = now ?? DateTime.now {
    if (targetBinding != null &&
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(targetBinding!)) {
      throw ArgumentError('Invalid target binding');
    }
  }
  final File file;
  final String? targetBinding;
  final DateTime Function() now;
  static final Map<String, Future<void>> _tails = {};
  static const maxBytes = 262144, maxEntries = 50;
  Future<T> _locked<T>(Future<T> Function() task) async {
    await file.parent.create(recursive: true);
    final canonical = path.join(
      await file.parent.resolveSymbolicLinks(),
      path.basename(file.path),
    );
    final pending = (_tails[canonical] ?? Future<void>.value()).then((_) async {
      final lockFile = File('${file.path}.lock');
      final kind = await FileSystemEntity.type(
        lockFile.path,
        followLinks: false,
      );
      if (kind != FileSystemEntityType.file &&
          kind != FileSystemEntityType.notFound) {
        throw StateError('Commercial recovery storage unavailable');
      }
      final lock = await lockFile.open(mode: FileMode.append);
      var held = false;
      try {
        await lock.lock(FileLock.exclusive);
        held = true;
        return await task();
      } finally {
        if (held) await lock.unlock();
        await lock.close();
      }
    });
    final tail = pending.then<void>((_) {}, onError: (_) {});
    _tails[canonical] = tail;
    unawaitedLocal(
      tail.then((_) {
        if (identical(_tails[canonical], tail)) _tails.remove(canonical);
      }),
    );
    return pending;
  }

  Future<Map<String, Object?>> _read() async {
    final kind = await FileSystemEntity.type(file.path, followLinks: false);
    if ((kind != FileSystemEntityType.file &&
            kind != FileSystemEntityType.notFound) ||
        await FileSystemEntity.type(
              '${file.path}.pending',
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound) {
      throw StateError('Commercial recovery requires review');
    }
    if (kind == FileSystemEntityType.notFound) {
      return {
        'schema': targetBinding == null ? 1 : 2,
        if (targetBinding != null) 'targetBinding': targetBinding!,
        'revision': 0,
        'entries': <Object?>[],
      };
    }
    if (await file.length() > maxBytes) commercialBad();
    final value = commercialMap(
      jsonDecode(await file.readAsString()),
      targetBinding == null
          ? 'entries,revision,schema'
          : 'entries,revision,schema,targetBinding',
    );
    if (value['schema'] is! int ||
        value['schema'] != (targetBinding == null ? 1 : 2) ||
        value['targetBinding'] != targetBinding ||
        value['entries'] is! List ||
        (value['entries'] as List).length > maxEntries) {
      commercialBad();
    }
    commercialInt(value['revision']);
    final seen = <String>{};
    for (final raw in value['entries'] as List) {
      final e = _parse(raw, null), key = jsonEncode([e.scope.actor, e.id]);
      if (!seen.add(key)) commercialBad();
    }
    return value;
  }

  CloudCommercialIntent _parse(Object? raw, CloudCommercialScope? current) {
    final e = commercialMap(raw, 'command,createdAt,id,scope,target'),
        s = commercialMap(
          e['scope'],
          targetBinding == null
              ? 'actor,instance,organization,product'
              : 'actor,instance,organization,product,targetBinding',
        );
    if (s['targetBinding'] != targetBinding) commercialBad();
    final stored = CloudCommercialScope(
      actor: commercialId(s['actor'], actor: true),
      role: current?.role ?? 'owner',
      targetBinding: targetBinding,
      organization: commercialId(s['organization']),
      product: commercialId(s['product']),
      instance: commercialId(s['instance']),
    );
    if (e['command'] is! Map || e['target'] is! Map) commercialBad();
    final command = Map<String, Object?>.from(e['command'] as Map),
        target = Map<String, String>.from(e['target'] as Map);
    final id = commercialIntentId(stored, command, target);
    if (e['id'] != id || utf8.encode(jsonEncode(e)).length > 8192) {
      commercialBad();
    }
    return CloudCommercialIntent._(
      id,
      stored,
      commercialCopy(command),
      target,
      commercialDate(e['createdAt']),
    );
  }

  Future<void> _write(Map<String, Object?> record) async {
    final revision = commercialInt(record['revision']);
    if (revision >= 9007199254740991) commercialBad();
    record['revision'] = revision + 1;
    final bytes = jsonEncode(commercialCanonical(record));
    if (utf8.encode(bytes).length > maxBytes) {
      throw StateError('Commercial recovery storage full');
    }
    final temp = File('${file.path}.pending');
    await temp.writeAsString(bytes, flush: true);
    await temp.rename(file.path);
  }

  @override
  Future<List<CloudCommercialIntent>> list(CloudCommercialScope scope) {
    if (scope.targetBinding != targetBinding) commercialBad();
    return _locked(() async {
      final record = await _read();
      return List.unmodifiable(
        (record['entries'] as List)
            .map((e) => _parse(e, scope))
            .where((e) => e.scope.matches(scope)),
      );
    });
  }

  @override
  Future<CloudCommercialIntent> prepare(
    CloudCommercialScope scope,
    Map<String, Object?> command,
    Map<String, String> target, {
    bool requireNew = true,
  }) async {
    if (scope.targetBinding != targetBinding) commercialBad();
    final frozen = commercialCopy(command),
        address = Map<String, String>.unmodifiable(target),
        id = commercialIntentId(scope, frozen, address);
    return _locked(() async {
      final record = await _read(), entries = record['entries'] as List;
      for (final raw in entries) {
        final old = _parse(raw, scope);
        if (old.scope.actor == scope.actor && old.id == id) {
          if (!old.scope.matches(scope) ||
              !commercialSame(old.command, frozen) ||
              !commercialSame(old.target, address) ||
              requireNew) {
            throw StateError(
              'Unresolved commercial action requires explicit recovery',
            );
          }
          return old;
        }
      }
      if (entries.length >= maxEntries) {
        throw StateError('Commercial recovery storage full');
      }
      final at = now();
      commercialDate(at.millisecondsSinceEpoch);
      final entry = CloudCommercialIntent._(
        id,
        scope,
        frozen,
        address,
        at.toUtc(),
      );
      if (utf8.encode(jsonEncode(entry.toStorage())).length > 8192) {
        commercialBad();
      }
      entries.add(entry.toStorage());
      await _write(record);
      return entry;
    });
  }

  @override
  Future<void> resolve(
    CloudCommercialScope scope,
    CloudCommercialIntent intent,
  ) => _locked(() async {
    if (scope.targetBinding != targetBinding || !scope.matches(intent.scope)) {
      commercialBad();
    }
    final record = await _read(), entries = record['entries'] as List;
    final found = entries.indexWhere((raw) {
      final e = _parse(raw, scope);
      return e.scope.actor == scope.actor && e.id == intent.id;
    });
    if (found < 0) throw StateError('Commercial recovery action not found');
    final retained = _parse(entries[found], scope);
    if (!retained.scope.matches(scope) ||
        !commercialSame(retained.toStorage(), intent.toStorage())) {
      throw StateError('Commercial recovery confirmation changed');
    }
    entries.removeAt(found);
    await _write(record);
  });
}

void unawaitedLocal(Future<void> future) {
  future.catchError((_) {});
}
