import 'dart:io' show Platform;
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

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
  });

  final UpdateCheckStatus status;
  final String currentVersion;
  final String? latestVersion;
  final String? downloadUrl;
  final String? releaseNotes;
  final String? errorMessage;

  bool get hasUpdate =>
      status == UpdateCheckStatus.updateAvailable ||
      status == UpdateCheckStatus.updateRequired;
}

class UpdateService {
  /// The manifest may carry `download_url_windows`, `download_url_macos` and
  /// `download_url_linux`; `download_url` is the fallback for any platform.
  static String downloadUrlFor(Map<String, dynamic> payload, String os) {
    final specific = (payload['download_url_$os'] ?? '').toString().trim();
    if (specific.isNotEmpty) return specific;
    return (payload['download_url'] ?? '').toString().trim();
  }

  static const String defaultManifestUrl = 'https://disabled.invalid';

  /// Whether this build has a configured default update feed. Explicit URLs
  /// passed to [checkForUpdates] still use the existing manifest checker.
  bool get isConfigured => !_isUnconfiguredManifest(defaultManifestUrl);

  static bool _isUnconfiguredManifest(String manifestUrl) {
    final value = manifestUrl.trim();
    return value.isEmpty || Uri.tryParse(value)?.host == 'disabled.invalid';
  }

  Future<UpdateCheckResult> checkForUpdates({
    String manifestUrl = defaultManifestUrl,
  }) async {
    final packageInfo = await PackageInfo.fromPlatform();
    final currentVersion = packageInfo.version.trim();

    // The placeholder is not an update authority. Do not contact it or claim
    // the installed version is current when no feed has been configured.
    if (_isUnconfiguredManifest(manifestUrl)) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.unavailable,
        currentVersion: currentVersion,
      );
    }

    try {
      final uri = Uri.parse(manifestUrl);
      final response = await http.get(uri).timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.error,
          currentVersion: currentVersion,
          errorMessage: 'HTTP ${response.statusCode}',
        );
      }

      final payload = jsonDecode(response.body);
      if (payload is! Map<String, dynamic>) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.error,
          currentVersion: currentVersion,
          errorMessage: 'Invalid manifest payload.',
        );
      }

      final latestVersion = (payload['version'] ?? '').toString().trim();
      if (latestVersion.isEmpty) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.error,
          currentVersion: currentVersion,
          errorMessage: 'Manifest is missing version.',
        );
      }

      final downloadUrl = downloadUrlFor(payload, Platform.operatingSystem);
      final releaseNotes = (payload['notes'] ?? '').toString().trim();
      final minSupportedVersion =
          (payload['min_supported_version'] ?? '').toString().trim();

      final requiresUpdate =
          minSupportedVersion.isNotEmpty &&
          _compareVersions(currentVersion, minSupportedVersion) < 0;
      final hasUpdate = _compareVersions(currentVersion, latestVersion) < 0;

      if (requiresUpdate) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.updateRequired,
          currentVersion: currentVersion,
          latestVersion: latestVersion,
          downloadUrl: downloadUrl.isEmpty ? null : downloadUrl,
          releaseNotes: releaseNotes.isEmpty ? null : releaseNotes,
        );
      }

      if (hasUpdate) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.updateAvailable,
          currentVersion: currentVersion,
          latestVersion: latestVersion,
          downloadUrl: downloadUrl.isEmpty ? null : downloadUrl,
          releaseNotes: releaseNotes.isEmpty ? null : releaseNotes,
        );
      }

      return UpdateCheckResult(
        status: UpdateCheckStatus.upToDate,
        currentVersion: currentVersion,
        latestVersion: latestVersion,
      );
    } catch (e) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        errorMessage: e.toString(),
      );
    }
  }

  int _compareVersions(String current, String next) {
    final a = _toNumericParts(current);
    final b = _toNumericParts(next);
    final maxLen = a.length > b.length ? a.length : b.length;

    for (var i = 0; i < maxLen; i++) {
      final left = i < a.length ? a[i] : 0;
      final right = i < b.length ? b[i] : 0;
      if (left != right) {
        return left.compareTo(right);
      }
    }
    return 0;
  }

  List<int> _toNumericParts(String version) {
    final normalized = version
        .trim()
        .split('+')
        .first
        .split('-')
        .first
        .split('.');
    return normalized.map(_parseVersionPart).toList();
  }

  int _parseVersionPart(String raw) {
    final buffer = StringBuffer();
    for (final unit in raw.codeUnits) {
      if (unit >= 48 && unit <= 57) {
        buffer.writeCharCode(unit);
      }
    }
    final clean = buffer.toString();
    if (clean.isEmpty) return 0;
    return int.tryParse(clean) ?? 0;
  }
}
