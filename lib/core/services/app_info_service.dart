import 'package:package_info_plus/package_info_plus.dart';

class AppInfoService {
  AppInfoService._();
  static Map<String, String> _backupIdentity = const {
    'appName': 'Cave Restaurants',
    'appVersion': 'unknown',
    'appBuild': 'unknown',
  };
  static Map<String, String> get backupIdentity =>
      Map.unmodifiable(_backupIdentity);
  static Future<void> initialize() async {
    try {
      await versionLabel().timeout(const Duration(seconds: 2));
    } catch (_) {
      /* Version can be unknown on unsupported/test platforms. */
    }
  }

  static Future<String> versionLabel() async {
    final info = await PackageInfo.fromPlatform();
    final version = info.version.trim();
    _backupIdentity = {
      'appName': info.appName,
      'appId': info.packageName,
      'appVersion': version,
      'appBuild': info.buildNumber.trim(),
    };
    final build = info.buildNumber.trim();
    if (build.isEmpty) return 'v$version';
    return 'v$version+$build';
  }
}
