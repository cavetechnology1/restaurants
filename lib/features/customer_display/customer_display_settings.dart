import 'dart:convert';
import 'dart:math';

import 'package:cave_restaurants/core/services/preferences_service.dart';

/// The shop's choices for the customer display, kept on this computer.
class CustomerDisplaySettings {
  const CustomerDisplaySettings({
    this.enabled = false,
    this.monitorId,
    this.language = 'follow',
    this.theme = 'follow',
    this.showPictures = true,
    this.showCustomerName = false,
    this.showShopQr = false,
    this.welcomeEn = '',
    this.welcomeAr = '',
    this.promoImages = const [],
    this.promoSeconds = 8,
    this.thanksSeconds = 8,
    this.tabletEnabled = false,
    this.tabletPort = defaultTabletPort,
    this.tabletCode = '',
  });

  static const defaultTabletPort = 8765;
  static const maxPromoImages = 8;

  /// Show the display on a second monitor.
  final bool enabled;

  /// The chosen monitor's id; null means "the other monitor, automatically".
  final String? monitorId;

  /// 'follow' (the till's language), 'en' or 'ar'.
  final String language;

  /// 'follow' (the till's theme), 'light', 'dark' or 'black'.
  final String theme;
  final bool showPictures;

  /// Greets a customer the cashier picked by name. Off unless the shop wants it.
  final bool showCustomerName;

  /// Shows the shop's page as a QR code while idle.
  final bool showShopQr;
  final String welcomeEn;
  final String welcomeAr;
  final List<String> promoImages;
  final int promoSeconds;
  final int thanksSeconds;

  /// Show the display on a tablet or phone on the same Wi-Fi.
  final bool tabletEnabled;
  final int tabletPort;

  /// The code the tablet needs to connect (six digits).
  final String tabletCode;

  CustomerDisplaySettings copyWith({
    bool? enabled,
    Object? monitorId = _keep,
    String? language,
    String? theme,
    bool? showPictures,
    bool? showCustomerName,
    bool? showShopQr,
    String? welcomeEn,
    String? welcomeAr,
    List<String>? promoImages,
    int? promoSeconds,
    int? thanksSeconds,
    bool? tabletEnabled,
    int? tabletPort,
    String? tabletCode,
  }) => CustomerDisplaySettings(
    enabled: enabled ?? this.enabled,
    monitorId: identical(monitorId, _keep) ? this.monitorId : monitorId as String?,
    language: language ?? this.language,
    theme: theme ?? this.theme,
    showPictures: showPictures ?? this.showPictures,
    showCustomerName: showCustomerName ?? this.showCustomerName,
    showShopQr: showShopQr ?? this.showShopQr,
    welcomeEn: welcomeEn ?? this.welcomeEn,
    welcomeAr: welcomeAr ?? this.welcomeAr,
    promoImages: promoImages ?? this.promoImages,
    promoSeconds: promoSeconds ?? this.promoSeconds,
    thanksSeconds: thanksSeconds ?? this.thanksSeconds,
    tabletEnabled: tabletEnabled ?? this.tabletEnabled,
    tabletPort: tabletPort ?? this.tabletPort,
    tabletCode: tabletCode ?? this.tabletCode,
  );

  static const _keep = Object();

  /// A new six-digit pairing code.
  static String newCode([Random? random]) {
    final r = random ?? Random.secure();
    return (100000 + r.nextInt(900000)).toString();
  }

  @override
  bool operator ==(Object other) =>
      other is CustomerDisplaySettings &&
      jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'monitorId': monitorId,
    'language': language,
    'theme': theme,
    'showPictures': showPictures,
    'showCustomerName': showCustomerName,
    'showShopQr': showShopQr,
    'welcomeEn': welcomeEn,
    'welcomeAr': welcomeAr,
    'promoImages': promoImages,
    'promoSeconds': promoSeconds,
    'thanksSeconds': thanksSeconds,
    'tabletEnabled': tabletEnabled,
    'tabletPort': tabletPort,
    'tabletCode': tabletCode,
  };

  factory CustomerDisplaySettings.fromJson(Map<String, dynamic> j) =>
      CustomerDisplaySettings(
        enabled: j['enabled'] == true,
        monitorId: j['monitorId'] as String?,
        language: const {'follow', 'en', 'ar'}.contains(j['language'])
            ? j['language'] as String
            : 'follow',
        theme: const {'follow', 'light', 'dark', 'black'}.contains(j['theme'])
            ? j['theme'] as String
            : 'follow',
        showPictures: j['showPictures'] != false,
        showCustomerName: j['showCustomerName'] == true,
        showShopQr: j['showShopQr'] == true,
        welcomeEn: '${j['welcomeEn'] ?? ''}',
        welcomeAr: '${j['welcomeAr'] ?? ''}',
        promoImages: [
          for (final p in (j['promoImages'] as List? ?? const []))
            '$p',
        ].take(maxPromoImages).toList(),
        promoSeconds: ((j['promoSeconds'] as num?)?.toInt() ?? 8).clamp(3, 60),
        thanksSeconds: ((j['thanksSeconds'] as num?)?.toInt() ?? 8).clamp(3, 60),
        tabletEnabled: j['tabletEnabled'] == true,
        tabletPort:
            ((j['tabletPort'] as num?)?.toInt() ?? defaultTabletPort).clamp(
              1024,
              65535,
            ),
        tabletCode: '${j['tabletCode'] ?? ''}',
      );
}

/// Reads and writes [CustomerDisplaySettings] as one preference.
class CustomerDisplaySettingsStore {
  CustomerDisplaySettingsStore([PreferencesService? prefs])
    : _prefs = prefs ?? PreferencesService();

  static const key = 'customer_display_settings';
  final PreferencesService _prefs;

  Future<CustomerDisplaySettings> load() async {
    final raw = await _prefs.getString(key);
    if (raw == null || raw.isEmpty) return const CustomerDisplaySettings();
    try {
      return CustomerDisplaySettings.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return const CustomerDisplaySettings();
    }
  }

  Future<void> save(CustomerDisplaySettings settings) =>
      _prefs.setString(key, jsonEncode(settings.toJson()));
}
