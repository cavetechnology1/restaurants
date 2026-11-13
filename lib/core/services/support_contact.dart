import 'dart:convert';

import 'package:cave_restaurants/core/services/preferences_service.dart';

/// Cave's own support contact (WhatsApp, phone, email): the web's
/// `appConfig/public` document, edited by super admins on the web or
/// mobile. The last one fetched is kept on this computer so the "Need help
/// paying?" card still works offline.
class SupportContact {
  const SupportContact({this.whatsapp = '', this.phone = '', this.email = ''});

  static const defaults = SupportContact(email: 'info@cave.technology');
  static const _key = 'support_contact';

  final String whatsapp;
  final String phone;
  final String email;

  factory SupportContact.fromMap(Map<String, dynamic>? data) {
    String s(String key) => (data?[key] as String? ?? '').trim();
    final whatsapp = s('whatsapp');
    final phone = s('phone');
    final email = s('email');
    return SupportContact(
      whatsapp: whatsapp,
      phone: phone.isNotEmpty ? phone : whatsapp,
      email: email.isNotEmpty ? email : defaults.email,
    );
  }

  Map<String, dynamic> toMap() => {
    'whatsapp': whatsapp,
    'phone': phone,
    'email': email,
  };

  /// Digits with the country code, as wa.me wants; empty if unusable.
  static String whatsappDigits(String raw) {
    var digits = raw.replaceAll(RegExp(r'[^\d+]'), '');
    if (digits.startsWith('+')) {
      digits = digits.substring(1);
    } else if (digits.startsWith('00')) {
      digits = digits.substring(2);
    }
    return RegExp(r'^\d{8,15}$').hasMatch(digits) ? digits : '';
  }

  /// A wa.me link with [text] typed in, or null without a usable number.
  Uri? whatsappUri([String text = '']) {
    final digits = whatsappDigits(whatsapp);
    if (digits.isEmpty) return null;
    return Uri.https('wa.me', '/$digits', {if (text.isNotEmpty) 'text': text});
  }

  /// A mailto: link (spaces as %20 - mail apps don't all read `+`).
  Uri mailtoUri({String subject = '', String body = ''}) => Uri.parse(
    'mailto:$email?subject=${Uri.encodeComponent(subject)}'
    '&body=${Uri.encodeComponent(body)}',
  );

  static Future<SupportContact> load(PreferencesService prefs) async {
    final raw = await prefs.getString(_key);
    if (raw == null || raw.isEmpty) return defaults;
    try {
      return SupportContact.fromMap(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return defaults;
    }
  }

  Future<void> save(PreferencesService prefs) =>
      prefs.setString(_key, jsonEncode(toMap()));
}
