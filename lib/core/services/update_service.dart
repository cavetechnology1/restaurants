import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, FileSystemEntity, FileSystemEntityType, Platform;
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'desktop_update_contract.dart';
export 'desktop_update_contract.dart';

enum UpdateCheckStatus {
  upToDate,
  updateAvailable,
  updateRequired,
  error,
  unavailable,
}

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.status,
    required this.currentVersion,
    this.latestVersion,
    this.downloadUrl,
    this.releaseNotes,
    this.errorMessage,
    this.artifactSha256,
    this.artifactSize,
    this.channel,
  });
  final UpdateCheckStatus status;
  final String currentVersion;
  final String? latestVersion, downloadUrl, releaseNotes, errorMessage;
  final String? artifactSha256, channel;
  final int? artifactSize;
  bool get hasUpdate =>
      status == UpdateCheckStatus.updateAvailable ||
      status == UpdateCheckStatus.updateRequired;
}

class UpdateService {
  UpdateService({
    DesktopUpdateTrust? trust,
    DateTime Function()? now,
    http.Client? client,
  }) : trust =
           trust ??
           DesktopUpdateTrust.configured(
             product: 'cave-restaurants',
             channel: const String.fromEnvironment(
               'CAVE_RESTAURANTS_UPDATE_CHANNEL',
               defaultValue: 'beta',
             ),
             keyId: const String.fromEnvironment(
               'CAVE_RESTAURANTS_UPDATE_KEY_ID',
             ),
             publicKey: const String.fromEnvironment(
               'CAVE_RESTAURANTS_UPDATE_PUBLIC_KEY',
             ),
           ),
       _now = now ?? DateTime.now,
       _client = client;
  final DesktopUpdateTrust trust;
  final DateTime Function() _now;
  final http.Client? _client;
  static const defaultManifestUrl = String.fromEnvironment(
    'CAVE_RESTAURANTS_UPDATE_MANIFEST_URL',
    defaultValue: 'https://disabled.invalid',
  );
  static String? get downloadsPage => null;

  bool get isConfigured {
    if (trust.keys.isEmpty) return false;
    try {
      desktopUpdateHttpsUri(defaultManifestUrl);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// Historical helper retained for callers; unsigned manifests are not consumed.
  static String downloadUrlFor(Map<String, dynamic> payload, String os) {
    final specific = (payload['download_url_$os'] ?? '').toString().trim();
    return specific.isNotEmpty
        ? specific
        : (payload['download_url'] ?? '').toString().trim();
  }

  Future<UpdateCheckResult> checkForUpdates({
    String manifestUrl = defaultManifestUrl,
  }) async {
    final info = await PackageInfo.fromPlatform();
    final currentText = '${info.version.trim()}+${info.buildNumber.trim()}';
    if (trust.keys.isEmpty ||
        manifestUrl.trim().isEmpty ||
        Uri.tryParse(manifestUrl)?.host == 'disabled.invalid') {
      return UpdateCheckResult(
        status: UpdateCheckStatus.unavailable,
        currentVersion: currentText,
      );
    }
    http.Client? client;
    try {
      final current = DesktopReleaseVersion.parse(currentText);
      final uri = desktopUpdateHttpsUri(manifestUrl);
      client = _client ?? http.Client();
      final response = await client
          .send(
            http.Request('GET', uri)
              ..followRedirects = false
              ..headers['Accept'] = 'application/json',
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) {
        throw FormatException('HTTP ${response.statusCode}');
      }
      final bytes = <int>[];
      await (() async {
        await for (final chunk in response.stream) {
          if (bytes.length + chunk.length > 200000) {
            throw const FormatException('Update manifest is too large');
          }
          bytes.addAll(chunk);
        }
      })().timeout(const Duration(seconds: 10));
      final release = await trust.verify(
        jsonDecode(utf8.decode(bytes, allowMalformed: false)),
        manifestUri: uri,
        platform: Platform.operatingSystem,
        now: _now().toUtc(),
      );
      final artifact = release.artifact;
      if (artifact == null) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.unavailable,
          currentVersion: current.toString(),
          channel: trust.channel,
        );
      }
      final hasUpdate = current.compareTo(release.version) < 0;
      return UpdateCheckResult(
        status:
            !hasUpdate
                ? UpdateCheckStatus.upToDate
                : current.compareTo(release.minimum) < 0
                ? UpdateCheckStatus.updateRequired
                : UpdateCheckStatus.updateAvailable,
        currentVersion: current.toString(),
        latestVersion: release.version.toString(),
        downloadUrl: hasUpdate ? artifact.url.toString() : null,
        artifactSha256: hasUpdate ? artifact.sha256 : null,
        artifactSize: hasUpdate ? artifact.size : null,
        releaseNotes: release.notes,
        channel: trust.channel,
      );
    } catch (_) {
      // Keep provider/network details out of user messages. An error never
      // grants update authority or blocks the offline operational workspace.
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentText,
      );
    } finally {
      if (_client == null) client?.close();
    }
  }

  /// Verifies user-selected bytes only; never opens, executes or installs them.
  Future<bool> verifyInstallerFile(
    String path,
    UpdateCheckResult release,
  ) async {
    final expectedSize = release.artifactSize,
        expectedHash = release.artifactSha256;
    if (!release.hasUpdate || expectedSize == null || expectedHash == null) {
      return false;
    }
    try {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      final file = File(path);
      if (await file.length() != expectedSize) return false;
      var size = 0;
      final stream = file.openRead().transform(
        StreamTransformer<List<int>, List<int>>.fromHandlers(
          handleData: (chunk, sink) {
            size += chunk.length;
            if (size > expectedSize) {
              sink.addError(const FormatException('Installer size changed'));
            } else {
              sink.add(chunk);
            }
          },
        ),
      );
      final hash = await sha256.bind(stream).first;
      return size == expectedSize && hash.toString() == expectedHash;
    } catch (_) {
      return false;
    }
  }
}
