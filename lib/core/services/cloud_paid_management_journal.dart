import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'cloud_commercial_models.dart';
import 'cloud_paid_lease_v3.dart';
import 'cloud_paid_management_models.dart';

/// Non-authority navigation/recovery only. Never contains a key, bearer, signed
/// license or clock anchor. Same-isolate serialization + file lock/flush/rename;
/// no directory-fsync, power-cut or privileged rollback guarantee is claimed.
class CloudPaidManagementRecord {
  const CloudPaidManagementRecord({
    required this.revision,
    this.selection,
    this.pending,
    this.receipt,
  });
  final int revision;
  final Map<String, Object?>? selection, pending, receipt;
}

abstract interface class CloudPaidManagementJournal {
  Future<CloudPaidManagementRecord> read(CloudCommercialScope scope);
  Future<bool> select(CloudCommercialScope scope, int expectedRevision);
  Future<CloudPaidManagementRecord> prepare(
    CloudCommercialScope scope,
    Map<String, Object?> intent,
  );
  Future<bool> finish(
    CloudCommercialScope scope,
    int expectedRevision,
    Map<String, Object?> intent,
    Map<String, Object?> response, {
    Map<String, Object?>? resolution,
  });
}

class FileCloudPaidManagementJournal implements CloudPaidManagementJournal {
  FileCloudPaidManagementJournal(
    this.file, {
    required this.targetBinding,
    required this.actor,
    required this.product,
  }) {
    paidDigest(targetBinding);
    paidId(actor, actor: true);
    if (!{'pos', 'restaurants'}.contains(product)) paidContractError();
  }
  final File file;
  final String targetBinding, actor, product;
  static final _tails = <String, Future<void>>{};
  void _scope(CloudCommercialScope scope) {
    if (scope.targetBinding != targetBinding ||
        scope.actor != actor ||
        scope.product != product) {
      paidContractError();
    }
  }

  Map<String, Object?> _binding(CloudCommercialScope scope) => {
    'actor': scope.actor,
    'targetBinding': targetBinding,
    'organization': scope.organization,
    'product': product,
    'instance': scope.instance,
  };
  Future<T> _locked<T>(Future<T> Function() work) async {
    await file.parent.create(recursive: true);
    final name = path.join(
      await file.parent.resolveSymbolicLinks(),
      path.basename(file.path),
    );
    final task = (_tails[name] ?? Future<void>.value()).then((_) async {
      final lockFile = File('${file.path}.lock');
      final kind = await FileSystemEntity.type(
        lockFile.path,
        followLinks: false,
      );
      if (kind != FileSystemEntityType.file &&
          kind != FileSystemEntityType.notFound) {
        paidContractError();
      }
      final lock = await lockFile.open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.exclusive);
        return await work();
      } finally {
        await lock.unlock();
        await lock.close();
      }
    });
    final tail = task.then<void>((_) {}, onError: (_) {});
    _tails[name] = tail;
    tail.then((_) {
      if (identical(_tails[name], tail)) _tails.remove(name);
    });
    return task;
  }

  Map<String, Object?> _entry(Object? value, {required bool receipt}) {
    final p = paidMap(
      value,
      receipt ? 'intent,resolution,response,scope' : 'intent,scope',
    );
    final s = paidMap(
      p['scope'],
      'actor,instance,organization,product,targetBinding',
    );
    if (s['actor'] != actor ||
        s['targetBinding'] != targetBinding ||
        s['product'] != product) {
      paidContractError();
    }
    paidId(s['organization']);
    paidId(s['instance']);
    final intent = normalizePaidManagementIntent(p['intent']);
    if (intent['operation'] != 'license.revoke') paidContractError();
    if (receipt) {
      final scope = CloudPaidScope.parse({...s}..remove('actor'));
      if (p['resolution'] != null) {
        final resolution = CloudPaidResolution.parse(
          p['resolution'],
          scope: scope,
          actor: actor,
          intent: intent,
        );
        if (paidCanonicalJson(resolution.response) !=
            paidCanonicalJson(p['response'])) {
          paidContractError();
        }
      } else if (p['response'] == null) {
        paidContractError();
      }
      if (p['response'] != null) {
        final r = paidMap(
          p['response'],
          'device,deviceRevision,registration,replayed,revision,schema,targetBinding',
        );
        if (r['schema'] is! int ||
            r['schema'] != 1 ||
            r['targetBinding'] != targetBinding ||
            r['device'] != intent['device'] ||
            r['registration'] != 'revoked' ||
            r['replayed'] is! bool ||
            paidInt(r['deviceRevision'], 1) !=
                (intent['expectedRevision'] as int) + 1) {
          paidContractError();
        }
        paidInt(r['revision'], 1);
      }
    }
    return commercialCopy(p);
  }

  Future<Map<String, Object?>> _load() async {
    final kind = await FileSystemEntity.type(file.path, followLinks: false);
    if (kind != FileSystemEntityType.file &&
            kind != FileSystemEntityType.notFound ||
        await FileSystemEntity.type(
              '${file.path}.pending',
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound) {
      paidContractError();
    }
    if (kind == FileSystemEntityType.notFound) {
      return {
        'schema': 1,
        'targetBinding': targetBinding,
        'actor': actor,
        'product': product,
        'revision': 0,
        'selection': null,
        'pending': null,
        'receipt': null,
      };
    }
    if (await file.length() > 65536) paidContractError();
    final p = paidMap(
      jsonDecode(await file.readAsString()),
      'actor,pending,product,receipt,revision,schema,selection,targetBinding',
    );
    if (p['schema'] is! int ||
        p['schema'] != 1 ||
        p['targetBinding'] != targetBinding ||
        p['actor'] != actor ||
        p['product'] != product) {
      paidContractError();
    }
    paidInt(p['revision']);
    if (p['selection'] != null) {
      final s = paidMap(p['selection'], 'instance,organization');
      paidId(s['instance']);
      paidId(s['organization']);
    }
    if (p['pending'] != null) _entry(p['pending'], receipt: false);
    if (p['receipt'] != null) _entry(p['receipt'], receipt: true);
    return p;
  }

  CloudPaidManagementRecord _record(
    Map<String, Object?> p,
  ) => CloudPaidManagementRecord(
    revision: p['revision'] as int,
    selection:
        p['selection'] == null
            ? null
            : commercialCopy(Map<String, Object?>.from(p['selection'] as Map)),
    pending: p['pending'] == null ? null : _entry(p['pending'], receipt: false),
    receipt: p['receipt'] == null ? null : _entry(p['receipt'], receipt: true),
  );
  Future<void> _save(Map<String, Object?> p) async {
    final revision = paidInt(p['revision']);
    if (revision >= 9007199254740991) paidContractError();
    p['revision'] = revision + 1;
    final bytes = jsonEncode(p);
    if (utf8.encode(bytes).length > 65536) paidContractError();
    final pending = File('${file.path}.pending');
    await pending.writeAsString(bytes, flush: true);
    await pending.rename(file.path);
  }

  @override
  Future<CloudPaidManagementRecord> read(CloudCommercialScope scope) async {
    _scope(scope);
    return _locked(() async => _record(await _load()));
  }

  @override
  Future<bool> select(CloudCommercialScope scope, int expectedRevision) async {
    _scope(scope);
    paidInt(expectedRevision);
    return _locked(() async {
      final p = await _load();
      if (p['revision'] != expectedRevision) return false;
      p['selection'] = {
        'organization': scope.organization,
        'instance': scope.instance,
      };
      await _save(p);
      return true;
    });
  }

  @override
  Future<CloudPaidManagementRecord> prepare(
    CloudCommercialScope scope,
    Map<String, Object?> intent,
  ) async {
    _scope(scope);
    final frozen = normalizePaidManagementIntent(intent);
    if (frozen['operation'] != 'license.revoke') paidContractError();
    final entry = {'scope': _binding(scope), 'intent': frozen};
    return _locked(() async {
      final p = await _load();
      if (p['pending'] != null) {
        if (paidCanonicalJson(p['pending']) != paidCanonicalJson(entry)) {
          throw StateError('An exact management request is unresolved');
        }
        return _record(p);
      }
      final receipt = p['receipt'];
      if (receipt is Map &&
          (receipt['intent'] as Map)['request'] == frozen['request']) {
        if (paidCanonicalJson(receipt['scope']) !=
                paidCanonicalJson(entry['scope']) ||
            paidCanonicalJson(receipt['intent']) != paidCanonicalJson(frozen)) {
          paidContractError();
        }
        return _record(p);
      }
      p['pending'] = entry;
      await _save(p);
      return _record(p);
    });
  }

  @override
  Future<bool> finish(
    CloudCommercialScope scope,
    int expectedRevision,
    Map<String, Object?> intent,
    Map<String, Object?> response, {
    Map<String, Object?>? resolution,
  }) async {
    _scope(scope);
    final frozen = normalizePaidManagementIntent(intent);
    final entry = {'scope': _binding(scope), 'intent': frozen};
    return _locked(() async {
      final p = await _load();
      if (p['revision'] != expectedRevision ||
          paidCanonicalJson(p['pending']) != paidCanonicalJson(entry)) {
        return false;
      }
      p['receipt'] = _entry({
        ...entry,
        'response': response.isEmpty ? null : commercialCopy(response),
        'resolution': resolution == null ? null : commercialCopy(resolution),
      }, receipt: true);
      p['pending'] = null;
      await _save(p);
      return true;
    });
  }
}
