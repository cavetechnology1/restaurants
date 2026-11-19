import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'cloud_commercial_models.dart';
import 'cloud_status_http_transport.dart';
import 'cloud_native_profile.dart';
import 'cloud_paid_lease_v3.dart';
import 'cloud_paid_management_models.dart';

abstract interface class CloudPaidGateway {
  String? get sessionGeneration;
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  });
}

/// Organization-only authenticated discovery before selecting a logical instance.
abstract interface class CloudPaidDirectoryGateway implements CloudPaidGateway {
  Future<Map<String, Object?>> directoryCommand(
    String product,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  });
}

void validatePaidIntent(Object? value) {
  if (value is! Map) paidContractError();
  final operation = value['operation'];
  final shapes = {
    'license.enroll': 'device,expectedRevision,operation,publicKey,request',
    'license.issue': 'device,expectedRevision,operation,order,request',
    'license.refresh': 'device,expectedRevision,operation,order,request',
    'license.deliver': 'device,issuance,operation',
  };
  final shape = shapes[operation];
  if (shape == null) paidContractError();
  final p = paidMap(value, shape);
  paidDecode(p['device'], maximum: 43, length: 32);
  if (p.containsKey('request')) paidId(p['request']);
  if (p.containsKey('expectedRevision')) paidInt(p['expectedRevision']);
  if (p.containsKey('order')) paidId(p['order']);
  if (p.containsKey('issuance')) paidId(p['issuance']);
  if (operation == 'license.enroll' &&
      (p['expectedRevision'] != 0 ||
          CloudPaidDevicePublicKey(p['publicKey']).device != p['device'])) {
    paidContractError();
  }
}

void validatePaidCommand(Map<String, Object?> value) {
  final operation = value['action'];
  if (operation == 'license.challenge') {
    paidMap(value, 'action,intent,nonce');
    paidDecode(value['nonce'], maximum: 43, length: 32);
    validatePaidIntent(value['intent']);
    return;
  }
  if (operation == 'license.eligibility') {
    paidMap(value, 'action,device,order');
    paidDecode(value['device'], maximum: 43, length: 32);
    paidId(value['order']);
    return;
  }
  if (operation == 'license.devices') {
    paidMap(value, 'action');
    return;
  }
  if (operation == 'license.resolve') {
    paidMap(value, 'acknowledged,action,intent');
    normalizePaidManagementIntent(value['intent']);
    if (value['acknowledged'] != true) paidContractError();
    return;
  }
  if (operation == 'license.status') {
    paidMap(value, 'action,device');
    paidDecode(value['device'], maximum: 43, length: 32);
    return;
  }
  if (operation == 'license.revoke') {
    paidMap(value, 'acknowledged,action,device,expectedRevision,request');
    paidId(value['request']);
    paidDecode(value['device'], maximum: 43, length: 32);
    paidInt(value['expectedRevision']);
    if (value['acknowledged'] != true) paidContractError();
    return;
  }
  final intent =
      {...value}
        ..remove('action')
        ..remove('proof');
  intent['operation'] = operation;
  validatePaidIntent(intent);
  final expected = {...intent}..remove('operation');
  expected.addAll({'action': operation, 'proof': value['proof']});
  if (paidCanonicalJson(expected) != paidCanonicalJson(value)) {
    paidContractError();
  }
  final proof = paidMap(value['proof'], 'challenge,signature');
  paidDecode(proof['challenge'], maximum: 43, length: 32);
  final der = paidDecode(proof['signature'], maximum: 96);
  if (der.length < 8 || der.length > 72 || der.first != 0x30) {
    paidContractError();
  }
}

/// New v3 command lane. Qualified target and native Accounts audience are both
/// mandatory. No retries, redirects, response keys, background poll or defaults.
class HttpCloudPaidGateway implements CloudPaidDirectoryGateway {
  HttpCloudPaidGateway({
    required this.origin,
    required this.accountsOrigin,
    required this.clientId,
    required this.targetBinding,
    required this.sessions,
    required this.client,
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 8),
  }) : now = now ?? DateTime.now {
    if (!CloudBackendTarget.validOrigin(origin.toString()) ||
        !CloudBackendTarget.validOrigin(accountsOrigin) ||
        !{'cave-pos-native', 'cave-restaurants-native'}.contains(clientId) ||
        !CloudNativeProfile.validDigest(targetBinding) ||
        timeout <= Duration.zero ||
        timeout > const Duration(seconds: 10)) {
      paidContractError();
    }
  }
  final Uri origin;
  final String accountsOrigin, clientId, targetBinding;
  final CloudSessionProvider sessions;
  final http.Client client;
  final DateTime Function() now;
  final Duration timeout;
  int _outstanding = 0;
  @override
  String? get sessionGeneration => sessions.currentSessionKey;
  @override
  Future<Map<String, Object?>> command(
    CloudCommercialScope scope,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    validatePaidCommand(command);
    if (scope.targetBinding != targetBinding) {
      throw const CloudStatusUnavailable();
    }
    return _send(scope.product, {
      ...command,
      ...scope.toQuery(),
    }, isCurrent: isCurrent);
  }

  @override
  Future<Map<String, Object?>> directoryCommand(
    String product,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
  }) async {
    final action = command['action'];
    if (action == 'workspace.installations') {
      paidMap(command, 'action,offset,organization,revision');
      final offset = paidInt(command['offset']);
      if (offset > 100 ||
          offset % 25 != 0 ||
          (offset > 0 && command['revision'] == null)) {
        paidContractError();
      }
      if (command['revision'] != null) paidInt(command['revision'], 1);
    } else if (action == 'workspace.installations.reconcile') {
      paidMap(
        command,
        'acknowledged,action,expectedRevision,instances,organization',
      );
      final rows = command['instances'];
      if (command['acknowledged'] != true ||
          rows is! List ||
          rows.length > 100 ||
          rows.toSet().length != rows.length) {
        paidContractError();
      }
      rows.forEach(paidId);
      if (command['expectedRevision'] != null) {
        paidInt(command['expectedRevision'], 1);
      }
    } else {
      paidContractError();
    }
    paidId(command['organization']);
    return _send(
      product,
      {...command, 'product': product},
      isCurrent: isCurrent,
      maximum: 200000,
    );
  }

  Future<Map<String, Object?>> _send(
    String product,
    Map<String, Object?> command, {
    required bool Function() isCurrent,
    int maximum = 65536,
  }) async {
    if (product != (clientId == 'cave-pos-native' ? 'pos' : 'restaurants') ||
        _outstanding >= 4) {
      throw const CloudStatusUnavailable();
    }
    final frozen = commercialCopy(command),
        session = sessions.currentSessionKey,
        deadline = now().add(timeout),
        abort = Completer<void>();
    var live = true;
    bool current() =>
        live &&
        isCurrent() &&
        session != null &&
        session == sessions.currentSessionKey &&
        now().isBefore(deadline);
    Future<Map<String, Object?>> work() async {
      _outstanding++;
      try {
        if (!current()) throw const CloudStatusUnavailable();
        final lease = await sessions.lease();
        bool valid() =>
            current() &&
            lease.sessionKey == session &&
            lease.issuer == accountsOrigin &&
            lease.audience == origin.toString() &&
            lease.clientId == clientId &&
            now().isBefore(lease.expiresAt);
        if (!valid() || !RegExp(r'^[^\s]{1,8192}$').hasMatch(lease.token)) {
          throw const CloudStatusUnavailable();
        }
        final request =
            http.AbortableRequest(
                'POST',
                origin.resolve('/native/$product/v1/commands'),
                abortTrigger: abort.future,
              )
              ..followRedirects = false
              ..maxRedirects = 0
              ..headers.addAll({
                'authorization': 'Bearer ${lease.token}',
                'accept': 'application/json',
                'content-type': 'application/json',
                'x-cave-cloud-target': targetBinding,
              })
              ..body = jsonEncode(frozen);
        if (utf8.encode(request.body).length > 16384) {
          throw const CloudStatusUnavailable();
        }
        final response = await client.send(request),
            headers = <String, String>{};
        for (final e in response.headers.entries) {
          final key = e.key.toLowerCase();
          if (headers.containsKey(key)) throw const CloudStatusUnavailable();
          headers[key] = e.value;
        }
        if (!valid() ||
            response.statusCode != 200 ||
            headers['x-cave-cloud-target'] != targetBinding ||
            headers['cache-control'] != 'no-store' ||
            headers['content-type']?.split(';').first.trim().toLowerCase() !=
                'application/json' ||
            (response.contentLength ?? 0) > maximum) {
          throw const CloudStatusUnavailable();
        }
        final bytes = <int>[];
        await for (final chunk in response.stream) {
          if (!valid() || bytes.length + chunk.length > maximum) {
            throw const CloudStatusUnavailable();
          }
          bytes.addAll(chunk);
        }
        if (!valid()) throw const CloudStatusUnavailable();
        final raw = jsonDecode(utf8.decode(bytes, allowMalformed: false));
        if (raw is! Map<String, dynamic>) paidContractError();
        return commercialCopy(Map<String, Object?>.from(raw));
      } finally {
        _outstanding--;
      }
    }

    try {
      return await work().timeout(timeout);
    } catch (_) {
      throw const CloudStatusUnavailable();
    } finally {
      live = false;
      if (!abort.isCompleted) abort.complete();
    }
  }
}
