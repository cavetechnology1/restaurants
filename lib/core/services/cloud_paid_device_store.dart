import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'cloud_paid_lease_v3.dart';
import 'cloud_paid_management_models.dart';

class CloudPaidClockSample {
  CloudPaidClockSample({required this.boot, required this.continuousMs}) {
    if (!RegExp(r'^[A-Fa-f0-9-]{36}$').hasMatch(boot)) paidContractError();
    paidInt(continuousMs);
  }
  final String boot;
  final int continuousMs;
  factory CloudPaidClockSample.parse(Object? value) {
    final p = paidMap(value, 'boot,continuousMs');
    return CloudPaidClockSample(
      boot: p['boot'] as String,
      continuousMs: paidInt(p['continuousMs']),
    );
  }
}

class CloudPaidDeviceRecord {
  CloudPaidDeviceRecord({
    required this.scope,
    required this.version,
    this.epoch = 0,
    required this.publicKey,
    required this.state,
    this.attempt,
    this.receipt,
  });
  final CloudPaidScope scope;
  final int version, epoch;
  final CloudPaidDevicePublicKey publicKey;
  final Map<String, Object?>? state, attempt, receipt;
  String get device => publicKey.device;
  factory CloudPaidDeviceRecord.parse(Object? value) {
    final p = paidMap(
      value,
      'attempt,device,epoch,publicKey,receipt,scope,state,version',
    );
    final key = CloudPaidDevicePublicKey(p['publicKey']);
    if (p['device'] != key.device ||
        (p['state'] != null && p['state'] is! Map)) {
      paidContractError();
    }
    return CloudPaidDeviceRecord(
      scope: CloudPaidScope.parse(p['scope']),
      version: paidInt(p['version']),
      epoch: paidInt(p['epoch']),
      publicKey: key,
      attempt:
          p['attempt'] == null
              ? null
              : Map.unmodifiable(
                Map<String, Object?>.from(p['attempt'] as Map),
              ),
      receipt:
          p['receipt'] == null
              ? null
              : Map.unmodifiable(
                Map<String, Object?>.from(p['receipt'] as Map),
              ),
      state:
          p['state'] == null
              ? null
              : Map.unmodifiable(Map<String, Object?>.from(p['state'] as Map)),
    );
  }
}

/// Native custody only. prepare is an explicit enrollment operation; read and
/// readActive never create keys/state. A used key without state is unrecoverable
/// through this API. Product SQLite/ZIP never supplies or restores these records.
abstract interface class CloudPaidDeviceStore {
  Future<CloudPaidDeviceRecord> prepare(CloudPaidScope scope);
  Future<CloudPaidDeviceRecord?> read(CloudPaidScope scope);
  Future<CloudPaidDeviceRecord?> readActive(
    String targetBinding,
    String product,
  );
  Future<CloudPaidClockSample> clock();
  Future<String> sign(CloudPaidScope scope, List<int> message);
  Future<bool> compareAndSwap(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> next, {
    required bool select,
  });
  Future<CloudPaidDeviceRecord> prepareOperation(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> intent,
  );
  Future<bool> finishOperation(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> intent,
    Map<String, Object?> response,
  );
  Future<void> pause(String targetBinding, String product);
}

abstract interface class CloudPaidResolvableDeviceStore {
  Future<bool> finishResolution(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> intent,
    Map<String, Object?> resolution,
  );
}

/// Construction is inert. Unsupported platforms fail before a channel call.
/// No private key API/export, deletion, missing-state reset or implicit enroll.
class MethodChannelCloudPaidDeviceStore
    implements CloudPaidDeviceStore, CloudPaidResolvableDeviceStore {
  MethodChannelCloudPaidDeviceStore({
    required this.product,
    MethodChannel? channel,
    bool? supported,
  }) : _channel =
           channel ??
           MethodChannel('technology.cave.$product/cloud_paid_device'),
       _supported = supported ?? (!kIsWeb && Platform.isMacOS) {
    if (!{'pos', 'restaurants'}.contains(product)) paidContractError();
  }
  final String product;
  final MethodChannel _channel;
  final bool _supported;
  int _outstanding = 0;
  Future<Object?> _call(String action, [Map<String, Object?>? args]) async {
    if (!_supported) {
      throw UnsupportedError('Paid device custody requires macOS');
    }
    if (_outstanding >= 4) throw StateError('Paid custody is busy');
    _outstanding++;
    final operation = _channel
        .invokeMethod<Object?>(action, args)
        .whenComplete(() => _outstanding--);
    return operation.timeout(const Duration(seconds: 3));
  }

  void _scope(CloudPaidScope scope) {
    if (scope.product != product) paidContractError();
  }

  @override
  Future<CloudPaidDeviceRecord> prepare(CloudPaidScope scope) async {
    _scope(scope);
    return CloudPaidDeviceRecord.parse(await _call('prepare', scope.toJson()));
  }

  @override
  Future<CloudPaidDeviceRecord?> read(CloudPaidScope scope) async {
    _scope(scope);
    final p = await _call('read', scope.toJson());
    return p == null ? null : CloudPaidDeviceRecord.parse(p);
  }

  @override
  Future<CloudPaidDeviceRecord?> readActive(
    String targetBinding,
    String product,
  ) async {
    if (product != this.product) paidContractError();
    paidDigest(targetBinding);
    final p = await _call('readActive', {
      'targetBinding': targetBinding,
      'product': product,
    });
    return p == null ? null : CloudPaidDeviceRecord.parse(p);
  }

  @override
  Future<CloudPaidClockSample> clock() async =>
      CloudPaidClockSample.parse(await _call('clock'));
  @override
  Future<String> sign(CloudPaidScope scope, List<int> message) async {
    _scope(scope);
    if (message.length > 4096 ||
        !String.fromCharCodes(
          message.take(24),
        ).startsWith('CaveCloudDeviceProof/v1\u0000')) {
      paidContractError();
    }
    final p = await _call('sign', {
      'scope': scope.toJson(),
      'message': paidEncode(message),
    });
    final bytes = paidDecode(p, maximum: 96);
    if (bytes.length < 8 || bytes.length > 72 || bytes.first != 0x30) {
      paidContractError();
    }
    return p as String;
  }

  @override
  Future<bool> compareAndSwap(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> next, {
    required bool select,
  }) async {
    _scope(expected.scope);
    return await _call('compareAndSwap', {
          'scope': expected.scope.toJson(),
          'expectedVersion': expected.version,
          'expectedEpoch': expected.epoch,
          'state': next,
          'select': select,
        }) ==
        true;
  }

  @override
  Future<CloudPaidDeviceRecord> prepareOperation(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> intent,
  ) async {
    _scope(expected.scope);
    return CloudPaidDeviceRecord.parse(
      await _call('prepareOperation', {
        'scope': expected.scope.toJson(),
        'expectedVersion': expected.version,
        'expectedEpoch': expected.epoch,
        'intent': intent,
      }),
    );
  }

  @override
  Future<bool> finishOperation(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> intent,
    Map<String, Object?> response,
  ) async {
    _scope(expected.scope);
    return await _call('finishOperation', {
          'scope': expected.scope.toJson(),
          'expectedVersion': expected.version,
          'expectedEpoch': expected.epoch,
          'intent': intent,
          'response': response,
        }) ==
        true;
  }

  @override
  Future<bool> finishResolution(
    CloudPaidDeviceRecord expected,
    Map<String, Object?> intent,
    Map<String, Object?> resolution,
  ) async {
    _scope(expected.scope);
    if (paidCanonicalJson(expected.attempt) != paidCanonicalJson(intent)) {
      paidContractError();
    }
    final wire = {...intent}..remove('actor');
    final checked = CloudPaidResolution.parse(
      resolution,
      scope: expected.scope,
      actor: paidId(intent['actor'], actor: true),
      intent: wire,
    );
    return await _call('finishResolution', {
          'scope': expected.scope.toJson(),
          'expectedVersion': expected.version,
          'expectedEpoch': expected.epoch,
          'intent': intent,
          'resolution': checked.toJson(),
        }) ==
        true;
  }

  @override
  Future<void> pause(String targetBinding, String product) async {
    if (product != this.product) paidContractError();
    paidDigest(targetBinding);
    await _call('pause', {'targetBinding': targetBinding, 'product': product});
  }
}
