import 'dart:convert';
import 'package:cryptography/cryptography.dart';

Never _invalidUpdate() =>
    throw const FormatException('Invalid or untrusted update release');

/// Desktop releases compare SemVer precedence, then the numeric Flutter build.
/// Metadata other than a single numeric build is deliberately unsupported.
class DesktopReleaseVersion implements Comparable<DesktopReleaseVersion> {
  DesktopReleaseVersion._(
    this.major,
    this.minor,
    this.patch,
    this.pre,
    this.build,
  );
  final int major, minor, patch, build;
  final List<String> pre;

  factory DesktopReleaseVersion.parse(String value, {int? build}) {
    final match = RegExp(
      r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+(0|[1-9][0-9]*))?$',
    ).firstMatch(value);
    if (match == null || match.end != value.length) _invalidUpdate();
    int number(String raw) {
      final n = int.tryParse(raw);
      if (n == null || n > 2147483647) _invalidUpdate();
      return n;
    }

    final parts = match[4]?.split('.') ?? <String>[];
    for (final part in parts) {
      if (RegExp(r'^[0-9]+$').hasMatch(part) &&
          (part.length > 1 && part.startsWith('0'))) {
        _invalidUpdate();
      }
      if (RegExp(r'^[0-9]+$').hasMatch(part)) number(part);
    }
    final encodedBuild = match[5] == null ? null : number(match[5]!);
    if (build != null &&
        (build < 0 ||
            build > 2147483647 ||
            (encodedBuild != null && encodedBuild != build))) {
      _invalidUpdate();
    }
    return DesktopReleaseVersion._(
      number(match[1]!),
      number(match[2]!),
      number(match[3]!),
      List.unmodifiable(parts),
      build ?? encodedBuild ?? 0,
    );
  }

  @override
  int compareTo(DesktopReleaseVersion other) {
    for (final pair in [
      [major, other.major],
      [minor, other.minor],
      [patch, other.patch],
    ]) {
      if (pair[0] != pair[1]) return pair[0].compareTo(pair[1]);
    }
    if (pre.isEmpty != other.pre.isEmpty) return pre.isEmpty ? 1 : -1;
    for (var i = 0; i < pre.length && i < other.pre.length; i++) {
      final a = pre[i], b = other.pre[i];
      if (a == b) continue;
      final an = int.tryParse(a), bn = int.tryParse(b);
      if (an != null && bn != null) return an.compareTo(bn);
      if (an != null || bn != null) return an != null ? -1 : 1;
      return a.compareTo(b);
    }
    if (pre.length != other.pre.length) {
      return pre.length.compareTo(other.pre.length);
    }
    return build.compareTo(other.build);
  }

  @override
  String toString() =>
      '$major.$minor.$patch${pre.isEmpty ? '' : '-${pre.join('.')}'}+$build';
}

Map<String, dynamic> _shape(Object? value, String keys) {
  if (value is! Map<String, dynamic> ||
      (value.keys.toList()..sort()).join(',') != keys) {
    _invalidUpdate();
  }
  return value;
}

String _text(Object? value, int max) {
  if (value is! String ||
      value.isEmpty ||
      value.trim() != value ||
      value.length > max ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
    _invalidUpdate();
  }
  return value;
}

int _integer(Object? value, int max) {
  if (value is! int || value < 0 || value > max) _invalidUpdate();
  return value;
}

List<int> _decode(Object? value, int max, {int? length}) {
  if (value is! String ||
      value.length > max ||
      !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value)) {
    _invalidUpdate();
  }
  try {
    final bytes = base64Url.decode(base64Url.normalize(value));
    if (base64Url.encode(bytes).replaceAll('=', '') != value ||
        (length != null && bytes.length != length)) {
      _invalidUpdate();
    }
    return bytes;
  } on FormatException {
    _invalidUpdate();
  }
}

Uri desktopUpdateHttpsUri(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.host == 'disabled.invalid' ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.port != 443 ||
      uri.toString() != value) {
    _invalidUpdate();
  }
  return uri;
}

class DesktopUpdateArtifact {
  const DesktopUpdateArtifact(this.url, this.sha256, this.size);
  final Uri url;
  final String sha256;
  final int size;
}

class DesktopUpdateRelease {
  const DesktopUpdateRelease(
    this.version,
    this.minimum,
    this.notes,
    this.artifact,
  );
  final DesktopReleaseVersion version, minimum;
  final String notes;
  final DesktopUpdateArtifact? artifact;
}

/// Public release keys are independent of Accounts, payments and paid leases.
/// An empty key set is an unavailable update authority, never "up to date".
class DesktopUpdateTrust {
  DesktopUpdateTrust({
    required this.product,
    required this.channel,
    Map<String, List<int>> keys = const {},
  }) : keys = Map.unmodifiable(
         keys.map((k, v) => MapEntry(k, List<int>.unmodifiable(v))),
       ) {
    if (!RegExp(r'^cave-(pos|restaurants)$').hasMatch(product) ||
        !{'stable', 'beta'}.contains(channel) ||
        this.keys.entries.any(
          (e) =>
              !RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(e.key) ||
              e.value.length != 32 ||
              e.value.any((b) => b < 0 || b > 255),
        )) {
      _invalidUpdate();
    }
  }
  final String product, channel;
  final Map<String, List<int>> keys;

  static DesktopUpdateTrust configured({
    required String product,
    required String channel,
    required String keyId,
    required String publicKey,
  }) {
    try {
      return DesktopUpdateTrust(
        product: product,
        channel: channel,
        keys:
            keyId.isEmpty && publicKey.isEmpty
                ? const {}
                : {keyId: _decode(publicKey, 43, length: 32)},
      );
    } on FormatException {
      return DesktopUpdateTrust(product: product, channel: 'beta');
    }
  }

  Future<DesktopUpdateRelease> verify(
    Object? envelope, {
    required Uri manifestUri,
    required String platform,
    required DateTime now,
  }) async {
    final e = _shape(envelope, 'algorithm,keyId,payload,signature');
    final keyId = _text(e['keyId'], 80), public = keys[keyId];
    if (e['algorithm'] != 'Ed25519' || public == null) _invalidUpdate();
    final payload = e['payload'];
    final bytes = _decode(payload, 175000);
    final signature = _decode(e['signature'], 86, length: 64);
    if (!await Ed25519().verify(
      utf8.encode('CaveDesktopUpdate/v1\u0000$keyId\u0000$payload'),
      signature: Signature(
        signature,
        publicKey: SimplePublicKey(public, type: KeyPairType.ed25519),
      ),
    )) {
      _invalidUpdate();
    }
    final decoded = utf8.decode(bytes, allowMalformed: false);
    final p = _shape(
      jsonDecode(decoded),
      'artifacts,build,channel,expiresAt,minBuild,minVersion,notes,product,publishedAt,schema,version',
    );
    if (jsonEncode(p) != decoded ||
        p['schema'] is! int ||
        p['schema'] != 1 ||
        p['product'] != product ||
        p['channel'] != channel) {
      _invalidUpdate();
    }
    final version = DesktopReleaseVersion.parse(
      _text(p['version'], 120),
      build: _integer(p['build'], 2147483647),
    );
    final minimum = DesktopReleaseVersion.parse(
      _text(p['minVersion'], 120),
      build: _integer(p['minBuild'], 2147483647),
    );
    if (minimum.compareTo(version) > 0 ||
        (channel == 'stable' && version.pre.isNotEmpty)) {
      _invalidUpdate();
    }
    final published = _integer(p['publishedAt'], 8640000000000000);
    final expires = _integer(p['expiresAt'], 8640000000000000);
    if (!now.isUtc ||
        published > now.millisecondsSinceEpoch + 300000 ||
        expires <= now.millisecondsSinceEpoch ||
        expires <= published ||
        expires - published > const Duration(days: 30).inMilliseconds) {
      _invalidUpdate();
    }
    final notes = p['notes'];
    if (notes is! String || notes.length > 4000 || notes.contains('\u0000')) {
      _invalidUpdate();
    }
    final artifacts = p['artifacts'];
    if (artifacts is! Map<String, dynamic> ||
        artifacts.isEmpty ||
        artifacts.keys.any((k) => !{'macos', 'windows', 'linux'}.contains(k))) {
      _invalidUpdate();
    }
    DesktopUpdateArtifact? selected;
    for (final entry in artifacts.entries) {
      final a = _shape(entry.value, 'sha256,size,url');
      final url = desktopUpdateHttpsUri(_text(a['url'], 2048));
      if (url.origin != manifestUri.origin || url.hasQuery) _invalidUpdate();
      final hash = _text(a['sha256'], 64),
          size = _integer(a['size'], 2147483647);
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) || size == 0) {
        _invalidUpdate();
      }
      if (entry.key == platform) {
        selected = DesktopUpdateArtifact(url, hash, size);
      }
    }
    return DesktopUpdateRelease(version, minimum, notes, selected);
  }
}
