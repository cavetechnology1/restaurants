import 'package:cave_restaurants/core/services/preferences_service.dart';

/// The platform's default dark theme: which dark theme people get when they
/// follow their device (System) and the device is dark. Dark (navy) unless an
/// administrator chose Black in Platform settings (edited on the web or
/// mobile; stored in `appConfig/public` as `defaultDarkTheme`). Anyone who
/// picks Light, Dark or Black themselves keeps that choice. The last value
/// fetched is kept on this computer so the theme is right offline.
class PlatformTheme {
  PlatformTheme._();

  static const dark = 'dark';
  static const black = 'black';
  static const _key = 'platform_default_dark';

  /// Black only when the value is exactly 'black'.
  static String normalize(Object? value) => value == black ? black : dark;

  static Future<String> load(PreferencesService prefs) async {
    try {
      return normalize(await prefs.getString(_key));
    } catch (_) {
      return dark;
    }
  }

  static Future<void> save(PreferencesService prefs, String value) =>
      prefs.setString(_key, normalize(value));
}
