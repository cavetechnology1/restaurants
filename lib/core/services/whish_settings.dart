import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/core/services/preferences_service.dart';

/// How customers can pay this shop with Whish, kept on this computer so
/// the till offers "Whish" (the shop's QR and number on screen) offline.
/// For a shop connected to Cave it comes from the Cave shop
/// (paymentSettings.whish) on every shop sync, with the QR image
/// downloaded once; for a local-only shop it's edited on the Shop page.
class WhishSettings {
  const WhishSettings({
    this.enabled = false,
    this.phone = '',
    this.qrImageUrl = '',
    this.paymentLink = '',
    this.qrLocalPath,
  });

  final bool enabled;
  final String phone;
  final String qrImageUrl;
  final String paymentLink;

  /// The QR image on this computer (shown at the till, offline).
  final String? qrLocalPath;

  bool get hasQrFile =>
      qrLocalPath != null &&
      qrLocalPath!.isNotEmpty &&
      File(qrLocalPath!).existsSync();

  /// The till offers Whish only when there's something to show the customer.
  bool get usableAtTill => enabled && (phone.trim().isNotEmpty || hasQrFile);

  WhishSettings copyWith({
    bool? enabled,
    String? phone,
    String? qrImageUrl,
    String? paymentLink,
    String? qrLocalPath,
  }) => WhishSettings(
    enabled: enabled ?? this.enabled,
    phone: phone ?? this.phone,
    qrImageUrl: qrImageUrl ?? this.qrImageUrl,
    paymentLink: paymentLink ?? this.paymentLink,
    qrLocalPath: qrLocalPath ?? this.qrLocalPath,
  );

  /// The Cave shop's `paymentSettings.whish` (no local path).
  Map<String, dynamic> toCloud() => {
    'enabled': enabled,
    'phone': phone,
    'qrImageUrl': qrImageUrl,
    'paymentLink': paymentLink,
  };

  factory WhishSettings.fromCloud(
    Map<String, dynamic>? map, {
    String? qrLocalPath,
  }) => WhishSettings(
    enabled: map?['enabled'] == true,
    phone: '${map?['phone'] ?? ''}',
    qrImageUrl: '${map?['qrImageUrl'] ?? ''}',
    paymentLink: '${map?['paymentLink'] ?? ''}',
    qrLocalPath: qrLocalPath,
  );

  static const _key = 'shop_whish_settings';

  static Future<WhishSettings> load(PreferencesService prefs) async {
    final raw = await prefs.getString(_key);
    if (raw == null || raw.isEmpty) return const WhishSettings();
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return WhishSettings.fromCloud(
        map,
        qrLocalPath: map['qrLocalPath'] as String?,
      );
    } catch (_) {
      return const WhishSettings();
    }
  }

  Future<void> save(PreferencesService prefs) => prefs.setString(
    _key,
    jsonEncode({...toCloud(), 'qrLocalPath': qrLocalPath}),
  );
}
