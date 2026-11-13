import 'dart:convert';

import 'package:cave_restaurants/core/services/preferences_service.dart';

/// A branch (location) of the linked shop, from the cloud `branches`
/// collection. Plans with BRANCHES let a shop have several.
class ShopBranch {
  const ShopBranch({
    required this.id,
    required this.nameEn,
    this.nameAr = '',
    this.address = '',
    this.phone = '',
    this.isActive = true,
  });

  final String id;
  final String nameEn;
  final String nameAr;
  final String address;
  final String phone;
  final bool isActive;

  /// The Arabic name in Arabic when there is one, otherwise the English one.
  String localizedName({required bool arabic}) =>
      arabic && nameAr.trim().isNotEmpty
          ? nameAr.trim()
          : (nameEn.trim().isNotEmpty ? nameEn.trim() : nameAr.trim());

  Map<String, Object?> toJson() => {
    'id': id,
    'nameEn': nameEn,
    'nameAr': nameAr,
    'address': address,
    'phone': phone,
    'isActive': isActive,
  };

  factory ShopBranch.fromJson(Map<String, dynamic> j) => ShopBranch(
    id: j['id'] as String,
    nameEn: j['nameEn'] as String? ?? '',
    nameAr: j['nameAr'] as String? ?? '',
    address: j['address'] as String? ?? '',
    phone: j['phone'] as String? ?? '',
    isActive: j['isActive'] as bool? ?? true,
  );
}

/// Which branch this computer belongs to. Chosen once in Settings > Shop
/// (needs internet to list the branches), then kept locally so sales are
/// tagged and receipts printed with it while offline too.
class ThisBranch {
  static const _key = 'this_branch';

  static Future<ShopBranch?> load() async {
    try {
      final raw = await PreferencesService().getString(_key);
      if (raw == null || raw.isEmpty) return null;
      return ShopBranch.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  /// Saves [branch], or clears the choice when null.
  static Future<void> save(ShopBranch? branch) => PreferencesService()
      .setString(_key, branch == null ? '' : jsonEncode(branch.toJson()));
}

/// Whether the linked shop counts stock per branch (shop.stockPerBranch,
/// synced down). When it does and this computer has a branch, the till
/// shows and sells that branch's stock.
class StockPerBranch {
  static const _key = 'stock_per_branch';

  static Future<void> save(bool enabled) =>
      PreferencesService().setString(_key, enabled ? '1' : '0');

  static Future<bool> enabled() async =>
      (await PreferencesService().getString(_key)) == '1';

  /// This computer's branch id when stock is per branch, else null.
  static Future<String?> activeBranchId() async {
    if (!await enabled()) return null;
    return (await ThisBranch.load())?.id;
  }
}
