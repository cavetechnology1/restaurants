// POS native consumer of the separately approved product-self-profile-v1 purpose.
// No owner tokens, legacy profile fallback, credential writes or persistent cache.
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'cave_accounts_client.dart';

const _maxResponse = 131072;
const _maxSafeInteger = 9007199254740991;
final _unsafeText = RegExp(r'[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]');
bool _safeText(Object? v, int max) =>
    v is String && v.length <= max && !_unsafeText.hasMatch(v);
bool _epoch(Object? v) => v is int && v >= 0 && v <= _maxSafeInteger;
bool _exact(Object? v, List<String> keys) =>
    v is Map && v.length == keys.length && keys.every(v.containsKey);
Never _unavailable() => throw const FormatException('profile_unavailable');

/// Ephemeral display projection. It is not identity/session authority.
class CanonicalAccountProfile {
  CanonicalAccountProfile._({
    required this.displayName,
    required this.displayNameAr,
    required this.avatarBytes,
    required this.profileVersion,
    required this.observedAt,
    required this.validUntil,
    required DateTime Function() now,
  }) : _now = now,
       _age = Stopwatch()..start();

  final String displayName;
  final String? displayNameAr;
  final Uint8List? avatarBytes;
  final int profileVersion;
  final DateTime observedAt, validUntil;
  final DateTime Function() _now;
  final Stopwatch _age;
  bool _expired = false;

  Duration get remainingLifetime {
    final now = _now();
    if (_expired || now.isBefore(observedAt)) {
      _expired = true;
      return Duration.zero;
    }
    final remaining = min(
      validUntil.difference(now).inMicroseconds,
      validUntil.difference(observedAt).inMicroseconds -
          _age.elapsedMicroseconds,
    );
    if (remaining <= 0) {
      _expired = true;
      return Duration.zero;
    }
    return Duration(microseconds: remaining);
  }

  bool get isFresh => remainingLifetime > Duration.zero;
}

class CanonicalAccountProfileClient {
  CanonicalAccountProfileClient({
    http.Client Function()? clientFactory,
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 10),
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _now = now ?? DateTime.now;

  final http.Client Function() _clientFactory;
  final DateTime Function() _now;
  final Duration timeout;

  /// Uses only fixed first-party source routes and the current product session.
  /// The caller must preserve its local account/shop binding, not restore an
  /// arbitrary vault session. Every failure yields unavailable, with no details.
  Future<CanonicalAccountProfile?> read({
    required Future<CloudSession?> Function() currentSession,
  }) async {
    http.Client? client;
    var active = true;
    Future<Object?> post(String path, String token) async {
      if (!active) _unavailable();
      final request =
          http.Request('POST', Uri.https('disabled.invalid', path))
            ..followRedirects = false
            ..maxRedirects = 0
            ..headers.addAll({
              'Content-Type': 'application/json',
              'X-Cave-Request': '1',
              'Authorization': 'Bearer $token',
              'Cache-Control': 'no-store',
              'Accept-Encoding': 'identity',
            })
            ..body = '{}';
      // In particular, never send or spoof a web Origin.
      final response = await client!.send(request);
      if (!active ||
          response.statusCode != 200 ||
          !RegExp(
            r'^application/json(?:\s*;|$)',
            caseSensitive: false,
          ).hasMatch(response.headers['content-type'] ?? '') ||
          ![
            null,
            '',
            'identity',
          ].contains(response.headers['content-encoding']) ||
          (response.contentLength != null &&
              (response.contentLength! < 0 ||
                  response.contentLength! > _maxResponse))) {
        _unavailable();
      }
      final bytes = BytesBuilder(copy: false);
      await for (final part in response.stream) {
        if (!active || bytes.length + part.length > _maxResponse) {
          _unavailable();
        }
        bytes.add(part);
      }
      if (!active) _unavailable();
      return jsonDecode(utf8.decode(bytes.takeBytes()));
    }

    Future<CanonicalAccountProfile?> perform() async {
      final first = await currentSession();
      if (!active || first == null) _unavailable();
      final started = _now();
      final readElapsed = Stopwatch()..start();
      final tokenExpiry = _tokenExpiry(first, started);
      client = _clientFactory();
      final value = await post(
        '/api/auth/cave/profile-self-native-v1',
        first.idToken,
      );
      final profile = _parseProfile(value);
      final afterProfile = await currentSession();
      if (!active ||
          afterProfile == null ||
          !_sameSession(first, afterProfile)) {
        _unavailable();
      }
      _tokenExpiry(afterProfile, _now());
      // The profile response gives no cache lease. Recheck the existing own
      // source session receipt; token refresh cannot extend its original lease.
      final receiptStarted = _now();
      final receiptElapsed = Stopwatch()..start();
      final receipt = await post(
        '/api/auth/cave/session-status',
        first.idToken,
      );
      final observed = _now();
      if (!_exact(receipt, ['uid', 'checkedAt', 'state', 'expiresAt']) ||
          receipt is! Map ||
          receipt['uid'] != first.productUid ||
          receipt['state'] != 'central-session' ||
          !_epoch(receipt['checkedAt']) ||
          !_epoch(receipt['expiresAt']) ||
          observed.isBefore(started) ||
          observed.isBefore(receiptStarted)) {
        _unavailable();
      }
      final lifetime =
          (receipt['expiresAt'] as int) - (receipt['checkedAt'] as int);
      final elapsed = max(
        receiptElapsed.elapsedMilliseconds,
        observed.difference(receiptStarted).inMilliseconds,
      );
      if (lifetime <= elapsed || lifetime > 3600000) _unavailable();
      final last = await currentSession();
      final publishAt = _now();
      if (!active ||
          last == null ||
          !_sameSession(first, last) ||
          publishAt.isBefore(observed)) {
        _unavailable();
      }
      _tokenExpiry(last, publishAt);
      // Include time spent awaiting the last local binding check even if the
      // wall clock freezes or is corrected while that check is pending.
      final totalElapsed = max(
        readElapsed.elapsedMilliseconds,
        publishAt.difference(started).inMilliseconds,
      );
      final receiptAge = max(
        receiptElapsed.elapsedMilliseconds,
        publishAt.difference(receiptStarted).inMilliseconds,
      );
      final remaining = [
        tokenExpiry.difference(started).inMilliseconds - totalElapsed,
        first.expiresAt.difference(started).inMilliseconds - totalElapsed,
        lifetime - receiptAge,
        60000,
      ].reduce(min);
      if (remaining <= 0) _unavailable();
      final deadline = publishAt.add(Duration(milliseconds: remaining));
      return CanonicalAccountProfile._(
        displayName: profile.name,
        displayNameAr: profile.nameAr,
        avatarBytes: profile.avatar,
        profileVersion: profile.version,
        observedAt: publishAt,
        validUntil: deadline,
        now: _now,
      );
    }

    try {
      return await perform().timeout(timeout);
    } catch (_) {
      return null;
    } finally {
      active = false;
      client?.close();
    }
  }
}

bool _sameSession(CloudSession a, CloudSession b) =>
    a.productUid == b.productUid &&
    a.projectId == b.projectId &&
    a.idToken == b.idToken &&
    a.refreshToken == b.refreshToken &&
    a.expiresAt == b.expiresAt;

DateTime _tokenExpiry(CloudSession session, DateTime now) {
  final token = session.idToken;
  if (session.projectId != 'restaurants-unconfigured' ||
      !RegExp(r'^[A-Za-z0-9:_-]{1,128}$').hasMatch(session.productUid) ||
      !session.expiresAt.isAfter(now) ||
      token.isEmpty ||
      token.length > 16384 ||
      !RegExp(
        r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$',
      ).hasMatch(token)) {
    _unavailable();
  }
  final claims = jsonDecode(
    utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))),
  );
  if (claims is! Map ||
      claims['aud'] != 'restaurants-unconfigured' ||
      claims['iss'] != 'https://disabled.invalid' ||
      claims['sub'] != session.productUid ||
      (claims.containsKey('user_id') &&
          claims['user_id'] != session.productUid) ||
      claims['firebase'] is! Map ||
      claims['firebase']['sign_in_provider'] != 'custom' ||
      claims['firebase']['tenant'] != null ||
      claims['cave_sid'] is! String ||
      !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(claims['cave_sid']) ||
      !_epoch(claims['cave_epoch']) ||
      !_epoch(claims['exp']) ||
      !_epoch(claims['iat']) ||
      !_epoch(claims['auth_time']) ||
      claims['exp'] > _maxSafeInteger ~/ 1000 ||
      claims['iat'] > now.millisecondsSinceEpoch ~/ 1000 + 60 ||
      claims['auth_time'] > now.millisecondsSinceEpoch ~/ 1000 + 60) {
    _unavailable();
  }
  final expires = DateTime.fromMillisecondsSinceEpoch(
    claims['exp'] * 1000,
    isUtc: true,
  );
  if (!expires.isAfter(now)) _unavailable();
  return expires;
}

({String name, String? nameAr, Uint8List? avatar, int version}) _parseProfile(
  Object? value,
) {
  if (!_exact(value, ['version', 'profile']) ||
      value is! Map ||
      value['version'] != 1) {
    _unavailable();
  }
  final p = value['profile'];
  if (p is! Map ||
      p.keys.any(
        (k) =>
            ![
              'displayName',
              'displayNameAr',
              'names',
              'profileVersion',
              'avatar',
            ].contains(k),
      ) ||
      !_safeText(p['displayName'], 100) ||
      (p['displayName'] as String).trim().isEmpty ||
      (p.containsKey('displayNameAr') && !_safeText(p['displayNameAr'], 100)) ||
      !_epoch(p['profileVersion'])) {
    _unavailable();
  }
  if (p.containsKey('names')) {
    final names = p['names'];
    if (names is! Map || names.keys.any((k) => !['en', 'ar'].contains(k))) {
      _unavailable();
    }
    for (final parts in names.values) {
      if (parts is! Map ||
          parts.keys.any((k) => !['first', 'father', 'last'].contains(k)) ||
          parts.values.any((v) => !_safeText(v, 80))) {
        _unavailable();
      }
    }
  }
  final avatar = p['avatar'];
  Uint8List? bytes;
  if (!_exact(avatar, ['status']) || avatar['status'] != 'unavailable') {
    if (!_exact(avatar, ['status', 'mimeType', 'base64']) ||
        avatar['status'] != 'available' ||
        avatar['mimeType'] != 'image/webp' ||
        avatar['base64'] is! String ||
        (avatar['base64'] as String).length > 87384 ||
        !RegExp(
          r'^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$',
        ).hasMatch(avatar['base64'])) {
      _unavailable();
    }
    bytes = base64Decode(avatar['base64']);
    if (bytes.length < 12 ||
        bytes.length > 65536 ||
        base64Encode(bytes) != avatar['base64'] ||
        ascii.decode(bytes.sublist(0, 4), allowInvalid: true) != 'RIFF' ||
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) != 'WEBP' ||
        ByteData.sublistView(bytes).getUint32(4, Endian.little) + 8 !=
            bytes.length) {
      _unavailable();
    }
  }
  return (
    name: p['displayName'],
    nameAr: p['displayNameAr'],
    avatar: bytes,
    version: p['profileVersion'],
  );
}
