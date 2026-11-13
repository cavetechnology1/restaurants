import 'package:cave_restaurants/core/services/cloud_sync_service.dart';

/// A shop's invite link and results (getReferralInfo function).
class ReferralInfo {
  ReferralInfo.fromMap(Map<String, dynamic> m)
    : code = m['code'] as String? ?? '',
      link = m['link'] as String? ?? '',
      invited = (m['invited'] as num?)?.toInt() ?? 0,
      rewarded = (m['rewarded'] as num?)?.toInt() ?? 0;
  final String code;
  final String link;
  final int invited;
  final int rewarded;
}

/// A personal code made for this shop: a win-back offer, or the free
/// month earned by inviting another shop.
class PersonalOffer {
  const PersonalOffer({
    required this.code,
    required this.percent,
    required this.endDate,
    required this.isReferral,
    this.maxDiscountAmount,
  });
  final String code;
  final num percent;
  final DateTime endDate;
  final bool isReferral;
  final num? maxDiscountAmount;
}

/// What a yearly plan saves over paying monthly for the same plan (same
/// name and currency) - the same rule as the web and mobile apps.
class YearlySavings {
  const YearlySavings(this.percent, this.perMonth);
  final int percent;
  final double perMonth;

  static YearlySavings? of(ShopPlanOption yearly, List<ShopPlanOption> plans) {
    if (yearly.billingCycle != 'yearly' || yearly.price <= 0) return null;
    String norm(String s) => s.trim().toLowerCase();
    ShopPlanOption? twin;
    for (final p in plans) {
      if (p.id != yearly.id &&
          p.billingCycle != 'yearly' &&
          p.price > 0 &&
          norm(p.currency) == norm(yearly.currency) &&
          norm(p.name).isNotEmpty &&
          norm(p.name) == norm(yearly.name)) {
        twin = p;
        break;
      }
    }
    if (twin == null) return null;
    final fullYear = twin.price * 12;
    final saved = fullYear - yearly.price;
    if (saved <= 0) return null;
    return YearlySavings(
      (saved / fullYear * 100).round(),
      (yearly.price / 12 * 100).round() / 100,
    );
  }
}
