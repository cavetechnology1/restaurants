import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'package:cave_restaurants/core/services/preferences_service.dart';

/// Customer reviews: each sale's review link (/review/{code}). The code is
/// derived from the sale's cloud id and a secret kept on this computer, so
/// the WhatsApp receipt can carry the link even offline and the sale sends
/// the same code when it syncs - and nobody can guess another sale's code.
class ReviewLink {
  static const _kSecret = 'review_link_secret';
  static const base = 'https://disabled.invalid';

  /// The sale's id in the cloud (same as when it's pushed).
  static String cloudOrderId(int orderId, String createdAt, {String? savedId}) {
    if (savedId != null && savedId.isNotEmpty) return savedId;
    final digits =
        createdAt.codeUnits
            .where((c) => c >= 48 && c <= 57)
            .map(String.fromCharCode)
            .join();
    return 'pos_${orderId}_$digits';
  }

  static Future<String> _secret() async {
    final prefs = PreferencesService();
    final existing = await prefs.getString(_kSecret);
    if (existing != null && existing.isNotEmpty) return existing;
    final rnd = Random.secure();
    final secret = base64UrlEncode(
      List<int>.generate(32, (_) => rnd.nextInt(256)),
    );
    await prefs.setString(_kSecret, secret);
    return secret;
  }

  /// The review code for a cloud order id. Pure given [secret].
  static String tokenFor(String cloudOrderId, String secret) => base64UrlEncode(
    Hmac(sha256, utf8.encode(secret)).convert(utf8.encode(cloudOrderId)).bytes,
  ).replaceAll('=', '').substring(0, 24);

  static Future<String> token(String cloudOrderId) async =>
      tokenFor(cloudOrderId, await _secret());

  static Future<String> linkForSale(
    int orderId,
    String createdAt, {
    String? savedId,
  }) async =>
      '$base${await token(cloudOrderId(orderId, createdAt, savedId: savedId))}';
}
