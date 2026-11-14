// ──────────────────────────────────────────────
//  Domain entities — plain Dart, zero dependencies
// ──────────────────────────────────────────────

import 'dart:convert';
import 'package:cave_restaurants/core/services/scale_barcode_parser.dart';

/// Parses a `shop_profile.scale_barcode_config` JSON column value into a
/// typed [ScaleBarcodeConfig], or null if absent/malformed.
ScaleBarcodeConfig? _parseScaleBarcodeConfig(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    return ScaleBarcodeConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  } catch (_) {
    return null;
  }
}

// ── Auth / Users ────────────────────────────

class UserEntity {
  const UserEntity({
    required this.id,
    required this.username,
    required this.displayName,
    required this.role,
    required this.passwordHash,
    required this.isActive,
    required this.createdAt,
    this.hasPin = false,
  });

  final int id;
  final String username;
  final String displayName;
  final String role; // owner | manager | cashier | waiter | kitchen
  final String passwordHash;
  final bool isActive;
  final String createdAt;

  /// Set up for quick switching with a PIN.
  final bool hasPin;

  factory UserEntity.fromMap(Map<String, Object?> map) => UserEntity(
    id: map['id'] as int,
    username: map['username'] as String,
    displayName: map['display_name'] as String,
    role: map['role'] as String,
    passwordHash: map['password_hash'] as String,
    isActive: (map['is_active'] as int) == 1,
    createdAt: map['created_at'] as String,
    hasPin: map['pin_hash'] != null,
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'username': username,
    'display_name': displayName,
    'role': role,
    'password_hash': passwordHash,
    'is_active': isActive ? 1 : 0,
    'created_at': createdAt,
  };
}

class UserSession {
  const UserSession({
    required this.id,
    required this.username,
    required this.displayName,
    required this.role,
  });

  final int id;
  final String username;
  final String displayName;
  final String role;
}

// ── Shop / Branding ─────────────────────────

class ShopProfile {
  const ShopProfile({
    this.id = 1,
    required this.name,
    this.nameAr,
    this.address,
    this.phone,
    this.taxId,
    this.logoPath,
    this.receiptFooter,
    required this.baseCurrency,
    this.cloudLogoUrl,
    this.trackStock = false,
    this.scaleBarcodeConfig,
  });

  final int id;
  final String name;

  /// The shop's Arabic name, when it has one.
  final String? nameAr;
  final String? address;
  final String? phone;
  final String? taxId;
  final String? logoPath;
  final String? receiptFooter;
  final String baseCurrency;

  /// Remote URL from the linked cloud shop (e.g. Firebase Storage URL).
  final String? cloudLogoUrl;

  /// Synced down from the linked shop's stockTrackingEnabled (Firestore) -
  /// not editable locally, only via web/mobile Shop Settings.
  final bool trackStock;

  /// Synced down from the linked shop's scaleBarcodeConfig (Firestore) -
  /// not editable locally, only via web/mobile Shop Settings. Same
  /// pull-only pattern as [trackStock]. Null until a linked shop has ever
  /// synced its shop profile.
  final ScaleBarcodeConfig? scaleBarcodeConfig;

  /// The name to show in [arabic] or not: the Arabic name in Arabic when
  /// there is one, otherwise the main name.
  String localizedName({required bool arabic}) =>
      arabic && (nameAr?.trim().isNotEmpty ?? false) ? nameAr!.trim() : name;

  factory ShopProfile.fromMap(Map<String, Object?> map) => ShopProfile(
    id: map['id'] as int,
    name: map['name'] as String,
    nameAr: map['name_ar'] as String?,
    address: map['address'] as String?,
    phone: map['phone'] as String?,
    taxId: map['tax_id'] as String?,
    logoPath: map['logo_path'] as String?,
    receiptFooter: map['receipt_footer'] as String?,
    baseCurrency: map['base_currency'] as String,
    cloudLogoUrl: map['cloud_logo_url'] as String?,
    trackStock: (map['track_stock'] as int?) == 1,
    scaleBarcodeConfig: _parseScaleBarcodeConfig(
      map['scale_barcode_config'] as String?,
    ),
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'name_ar': nameAr,
    'address': address,
    'phone': phone,
    'tax_id': taxId,
    'logo_path': logoPath,
    'receipt_footer': receiptFooter,
    'base_currency': baseCurrency,
    'cloud_logo_url': cloudLogoUrl,
    'track_stock': trackStock ? 1 : 0,
    'scale_barcode_config':
        scaleBarcodeConfig == null
            ? null
            : jsonEncode(scaleBarcodeConfig!.toJson()),
  };

  ShopProfile copyWith({
    String? name,
    String? nameAr,
    String? address,
    String? phone,
    String? taxId,
    String? logoPath,
    String? receiptFooter,
    String? baseCurrency,
    String? cloudLogoUrl,
    bool? trackStock,
    ScaleBarcodeConfig? scaleBarcodeConfig,
  }) => ShopProfile(
    id: id,
    name: name ?? this.name,
    nameAr: nameAr ?? this.nameAr,
    address: address ?? this.address,
    phone: phone ?? this.phone,
    taxId: taxId ?? this.taxId,
    logoPath: logoPath ?? this.logoPath,
    receiptFooter: receiptFooter ?? this.receiptFooter,
    baseCurrency: baseCurrency ?? this.baseCurrency,
    cloudLogoUrl: cloudLogoUrl ?? this.cloudLogoUrl,
    trackStock: trackStock ?? this.trackStock,
    scaleBarcodeConfig: scaleBarcodeConfig ?? this.scaleBarcodeConfig,
  );
}

// ── Currency ────────────────────────────────

class CurrencyEntity {
  const CurrencyEntity({
    required this.code,
    required this.name,
    required this.symbol,
    required this.rateToBase,
    this.isBase = false,
    this.decimalPlaces = 2,
    this.symbolPosition = 'before',
    this.nameAr,
    this.syncStatus = 'synced',
  });

  final String code;
  final String name;
  final String symbol;
  final double rateToBase; // 1 base = rateToBase of this currency
  final bool isBase;
  final int decimalPlaces;
  final String symbolPosition; // 'before' | 'after'
  final String? nameAr;
  final String syncStatus; // 'synced' | 'pending'

  factory CurrencyEntity.fromMap(Map<String, Object?> map) => CurrencyEntity(
    code: map['code'] as String,
    name: map['name'] as String,
    symbol: map['symbol'] as String,
    rateToBase: (map['rate_to_base'] as num).toDouble(),
    isBase: (map['is_base'] as int? ?? 0) == 1,
    decimalPlaces: map['decimal_places'] as int? ?? 2,
    symbolPosition: map['symbol_position'] as String? ?? 'before',
    nameAr: map['name_ar'] as String?,
    syncStatus: map['sync_status'] as String? ?? 'synced',
  );

  Map<String, Object?> toMap() => {
    'code': code,
    'name': name,
    'symbol': symbol,
    'rate_to_base': rateToBase,
    'is_base': isBase ? 1 : 0,
    'decimal_places': decimalPlaces,
    'symbol_position': symbolPosition,
    'name_ar': nameAr,
    'sync_status': syncStatus,
  };
}

// ── Category ────────────────────────────────

class CategoryEntity {
  const CategoryEntity({
    required this.id,
    required this.name,
    this.cloudId,
    this.imageUrl,
    this.displayOrder = 0,
    this.isActive = true,
    this.parentId,
    this.createdAt,
    this.updatedAt,
    this.syncStatus = 'synced',
  });

  final int id;
  final String name;
  final String? cloudId;
  final String? imageUrl;
  final int displayOrder;
  final bool isActive;
  final int? parentId;
  final String? createdAt;
  final String? updatedAt;
  final String syncStatus; // 'synced' | 'pending'

  factory CategoryEntity.fromMap(Map<String, Object?> map) => CategoryEntity(
    id: map['id'] as int,
    name: map['name'] as String,
    cloudId: map['cloud_id'] as String?,
    imageUrl: map['image_url'] as String?,
    displayOrder: map['display_order'] as int? ?? 0,
    isActive: (map['is_active'] as int? ?? 1) == 1,
    parentId: map['parent_id'] as int?,
    createdAt: map['created_at'] as String?,
    updatedAt: map['updated_at'] as String?,
    syncStatus: map['sync_status'] as String? ?? 'synced',
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'cloud_id': cloudId,
    'image_url': imageUrl,
    'display_order': displayOrder,
    'is_active': isActive ? 1 : 0,
    'parent_id': parentId,
    'created_at': createdAt,
    'updated_at': updatedAt,
    'sync_status': syncStatus,
  };
}

// ── Brand ──────────────────────────────────

class BrandEntity {
  const BrandEntity({
    required this.id,
    required this.name,
    this.cloudId,
    this.imageUrl,
    this.isActive = true,
    this.displayOrder = 0,
    this.createdAt,
    this.updatedAt,
    this.syncStatus = 'synced',
  });

  final int id;
  final String name;
  final String? cloudId;
  final String? imageUrl;
  final bool isActive;
  final int displayOrder;
  final String? createdAt;
  final String? updatedAt;
  final String syncStatus; // 'synced' | 'pending'

  factory BrandEntity.fromMap(Map<String, Object?> map) => BrandEntity(
    id: map['id'] as int,
    name: map['name'] as String,
    cloudId: map['cloud_id'] as String?,
    imageUrl: map['image_url'] as String?,
    isActive: (map['is_active'] as int? ?? 1) == 1,
    displayOrder: map['display_order'] as int? ?? 0,
    createdAt: map['created_at'] as String?,
    updatedAt: map['updated_at'] as String?,
    syncStatus: map['sync_status'] as String? ?? 'synced',
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'cloud_id': cloudId,
    'image_url': imageUrl,
    'is_active': isActive ? 1 : 0,
    'display_order': displayOrder,
    'created_at': createdAt,
    'updated_at': updatedAt,
    'sync_status': syncStatus,
  };
}

// ── Product ─────────────────────────────────

class ProductEntity {
  const ProductEntity({
    required this.id,
    required this.name,
    required this.sku,
    required this.barcode,
    required this.costPrice,
    required this.sellPrice,
    this.discountPrice,
    required this.stockQty,
    required this.lowStockThreshold,
    required this.currencyCode,
    this.categoryId,
    this.brandId,
    this.imagePath,
    this.description,
    this.isActive = true,
    this.cloudId,
    this.syncStatus = 'synced',
    this.updatedAt,
    this.pricingMethod = 'fixed',
    this.unit,
  });

  final int id;
  final String name;
  final String sku;
  final String barcode;
  final double costPrice;
  final double sellPrice;
  final double? discountPrice;
  final double stockQty;
  final double lowStockThreshold;
  final String currencyCode;
  final int? categoryId;
  final int? brandId;
  final String? imagePath;
  final String? description;
  final bool isActive;
  final String? cloudId;
  final String syncStatus; // 'synced' | 'pending'
  final String? updatedAt;

  /// 'fixed' (default) | 'weight'. When 'weight', [sellPrice] is reused as
  /// "price per unit" (see [unit]), and [barcode]/[sku] holds the short
  /// PLU/item lookup code the shop's scale is configured with - not the
  /// full scale-printed barcode, which is generated fresh every time the
  /// item is weighed (see ScaleBarcodeParser).
  final String pricingMethod;

  /// 'kg' | 'g' | 'lb' - present only when [pricingMethod] is 'weight'.
  final String? unit;

  bool get isWeightBased => pricingMethod == 'weight';
  bool get isLowStock => stockQty <= lowStockThreshold;

  factory ProductEntity.fromMap(Map<String, Object?> map) => ProductEntity(
    id: map['id'] as int,
    name: map['name'] as String,
    sku: map['sku'] as String,
    barcode: map['barcode'] as String,
    costPrice: (map['cost_price'] as num).toDouble(),
    sellPrice: (map['sell_price'] as num).toDouble(),
    discountPrice: (map['discount_price'] as num?)?.toDouble(),
    stockQty: (map['stock_qty'] as num).toDouble(),
    lowStockThreshold: (map['low_stock_threshold'] as num).toDouble(),
    currencyCode: map['currency_code'] as String,
    categoryId: map['category_id'] as int?,
    brandId: map['brand_id'] as int?,
    imagePath: map['image_path'] as String?,
    description: map['description'] as String?,
    isActive: (map['is_active'] as int) == 1,
    cloudId: map['cloud_id'] as String?,
    syncStatus: map['sync_status'] as String? ?? 'synced',
    updatedAt: map['updated_at'] as String?,
    pricingMethod: map['pricing_method'] as String? ?? 'fixed',
    unit: map['unit'] as String?,
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'sku': sku,
    'barcode': barcode,
    'cost_price': costPrice,
    'sell_price': sellPrice,
    'discount_price': discountPrice,
    'stock_qty': stockQty,
    'low_stock_threshold': lowStockThreshold,
    'currency_code': currencyCode,
    'category_id': categoryId,
    'brand_id': brandId,
    'image_path': imagePath,
    'description': description,
    'is_active': isActive ? 1 : 0,
    'cloud_id': cloudId,
    'sync_status': syncStatus,
    'updated_at': updatedAt,
    'pricing_method': pricingMethod,
    'unit': unit,
  };

  ProductEntity copyWith({
    String? name,
    String? sku,
    String? barcode,
    double? costPrice,
    double? sellPrice,
    double? discountPrice,
    double? stockQty,
    double? lowStockThreshold,
    String? currencyCode,
    int? categoryId,
    int? brandId,
    String? imagePath,
    String? description,
    bool? isActive,
    String? cloudId,
    String? syncStatus,
    String? updatedAt,
    String? pricingMethod,
    String? unit,
  }) => ProductEntity(
    id: id,
    name: name ?? this.name,
    sku: sku ?? this.sku,
    barcode: barcode ?? this.barcode,
    costPrice: costPrice ?? this.costPrice,
    sellPrice: sellPrice ?? this.sellPrice,
    discountPrice: discountPrice ?? this.discountPrice,
    stockQty: stockQty ?? this.stockQty,
    lowStockThreshold: lowStockThreshold ?? this.lowStockThreshold,
    currencyCode: currencyCode ?? this.currencyCode,
    categoryId: categoryId ?? this.categoryId,
    brandId: brandId ?? this.brandId,
    imagePath: imagePath ?? this.imagePath,
    description: description ?? this.description,
    isActive: isActive ?? this.isActive,
    cloudId: cloudId ?? this.cloudId,
    syncStatus: syncStatus ?? this.syncStatus,
    updatedAt: updatedAt ?? this.updatedAt,
    pricingMethod: pricingMethod ?? this.pricingMethod,
    unit: unit ?? this.unit,
  );
}

// ── Customer ────────────────────────────────

class CustomerEntity {
  const CustomerEntity({
    required this.id,
    required this.name,
    this.phone,
    this.email,
    this.address,
    this.city,
    this.imageUrl,
    this.creditLimit,
    this.totalSpent = 0,
    this.totalOrders = 0,
    this.notes,
    this.cloudId,
    this.syncStatus = 'synced',
    this.updatedAt,
  });

  final int id;
  final String name;
  final String? phone;
  final String? email;
  final String? address;
  final String? city;
  final String? imageUrl;
  final double? creditLimit;
  final double totalSpent;
  final int totalOrders;
  final String? notes;
  final String? cloudId;
  final String syncStatus; // 'synced' | 'pending'
  final String? updatedAt;

  factory CustomerEntity.fromMap(Map<String, Object?> map) => CustomerEntity(
    id: map['id'] as int,
    name: map['name'] as String,
    phone: map['phone'] as String?,
    email: map['email'] as String?,
    address: map['address'] as String?,
    city: map['city'] as String?,
    imageUrl: map['image_url'] as String?,
    creditLimit: (map['credit_limit'] as num?)?.toDouble(),
    totalSpent: (map['total_spent'] as num?)?.toDouble() ?? 0,
    totalOrders: map['total_orders'] as int? ?? 0,
    notes: map['notes'] as String?,
    cloudId: map['cloud_id'] as String?,
    syncStatus: map['sync_status'] as String? ?? 'synced',
    updatedAt: map['updated_at'] as String?,
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'phone': phone,
    'email': email,
    'address': address,
    'city': city,
    'image_url': imageUrl,
    'credit_limit': creditLimit,
    'total_spent': totalSpent,
    'total_orders': totalOrders,
    'notes': notes,
    'cloud_id': cloudId,
    'sync_status': syncStatus,
    'updated_at': updatedAt,
  };

  CustomerEntity copyWith({
    String? name,
    String? phone,
    String? email,
    String? address,
    String? city,
    String? imageUrl,
    double? creditLimit,
    double? totalSpent,
    int? totalOrders,
    String? notes,
    String? cloudId,
    String? syncStatus,
    String? updatedAt,
  }) => CustomerEntity(
    id: id,
    name: name ?? this.name,
    phone: phone ?? this.phone,
    email: email ?? this.email,
    address: address ?? this.address,
    city: city ?? this.city,
    imageUrl: imageUrl ?? this.imageUrl,
    creditLimit: creditLimit ?? this.creditLimit,
    totalSpent: totalSpent ?? this.totalSpent,
    totalOrders: totalOrders ?? this.totalOrders,
    notes: notes ?? this.notes,
    cloudId: cloudId ?? this.cloudId,
    syncStatus: syncStatus ?? this.syncStatus,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

// ── Order ───────────────────────────────────

class OrderEntity {
  const OrderEntity({
    required this.id,
    required this.receiptNumber,
    this.customerId,
    this.customerName,
    required this.userId,
    required this.subtotal,
    required this.discountAmount,
    required this.taxAmount,
    required this.totalAmount,
    required this.paidAmount,
    required this.dueAmount,
    required this.currencyCode,
    required this.exchangeRate,
    this.currencyDecimalPlaces,
    required this.paymentMethod,
    required this.status,
    required this.createdAt,
    this.notes,
    this.syncStatus = 'pending',
    this.stockApplied = false,
    this.cloudId,
    this.source = 'pos',
    this.updatedAt,
    this.loyaltyRedeemed = false,
    this.tableNumber,
    this.serviceCharge = 0,
    this.deliveryFee = 0,
    this.serviceChargePercent = 0,
    this.fulfillmentStatus,
    this.orderType,
    this.origin,
    this.customerPhone,
    this.reviewToken,
    this.localReceiptKey,
    this.branchId,
    this.branchName,
    this.branchAddress,
    this.branchPhone,
  });

  final int id;
  final String receiptNumber;

  /// Internal uniqueness key for an imported invoice whose display label may
  /// also be used by another till. Existing local receipt labels never change.
  final String? localReceiptKey;
  final String? branchId, branchName, branchAddress, branchPhone;
  final int? customerId;
  final String? customerName;
  final int userId;
  final double subtotal;
  final double discountAmount;
  final double taxAmount;
  final double totalAmount;
  final double paidAmount;
  final double dueAmount;
  final String currencyCode;
  final double exchangeRate;
  final int? currencyDecimalPlaces;
  final String paymentMethod; // cash | card | mixed | due
  final String status; // completed | due | refunded
  final String createdAt;
  final String? notes;
  final bool stockApplied;
  final String syncStatus; // 'synced' | 'pending'
  final String? cloudId;
  final String source; // 'pos' | 'web'
  final String? updatedAt;

  /// A loyalty reward was used on this sale.
  final bool loyaltyRedeemed;

  /// The restaurant table this sale was for, if any.
  final String? tableNumber;

  /// Dine-in service charge (included in [totalAmount]) and its rate.
  final double serviceCharge;
  final double deliveryFee;
  final double serviceChargePercent;

  /// An online order's progress: pending, confirmed, preparing, ready,
  /// delivered or cancelled (null for till sales).
  final String? fulfillmentStatus;

  /// 'delivery' | 'takeaway' | 'dineIn' for online orders.
  final String? orderType;

  /// Where a cloud order came from: 'web-whatsapp', 'web-table',
  /// 'mobile-pos'... (null for this computer's sales).
  final String? origin;
  final String? customerPhone;

  /// The order's private code (review and tracking links).
  final String? reviewToken;

  /// Placed by a customer on the shop page (it has a progress to follow).
  bool get isOnline => origin == 'web-whatsapp' || origin == 'web-table';

  factory OrderEntity.fromMap(Map<String, Object?> map) => OrderEntity(
    id: map['id'] as int,
    receiptNumber:
        (map['remote_receipt_number'] ?? map['receipt_number']) as String,
    localReceiptKey:
        map['remote_receipt_number'] == null
            ? null
            : map['receipt_number'] as String,
    branchId: map['branch_id'] as String?,
    branchName: map['branch_name'] as String?,
    branchAddress: map['branch_address'] as String?,
    branchPhone: map['branch_phone'] as String?,
    customerId: map['customer_id'] as int?,
    customerName: map['customer_name'] as String?,
    userId: map['user_id'] as int,
    subtotal: (map['subtotal'] as num).toDouble(),
    discountAmount: (map['discount_amount'] as num).toDouble(),
    taxAmount: (map['tax_amount'] as num).toDouble(),
    totalAmount: (map['total_amount'] as num).toDouble(),
    paidAmount: (map['paid_amount'] as num).toDouble(),
    dueAmount: (map['due_amount'] as num).toDouble(),
    currencyCode: map['currency_code'] as String,
    exchangeRate: (map['exchange_rate'] as num).toDouble(),
    currencyDecimalPlaces: map['currency_decimal_places'] as int?,
    paymentMethod: map['payment_method'] as String,
    status: map['status'] as String,
    createdAt: map['created_at'] as String,
    notes: map['notes'] as String?,
    syncStatus: map['sync_status'] as String? ?? 'pending',
    stockApplied: map['stock_applied'] == 1,
    cloudId: map['cloud_id'] as String?,
    source: map['source'] as String? ?? 'pos',
    updatedAt: map['updated_at'] as String?,
    loyaltyRedeemed: (map['loyalty_redeemed'] as int?) == 1,
    tableNumber: map['table_number'] as String?,
    serviceCharge: (map['service_charge'] as num?)?.toDouble() ?? 0,
    deliveryFee: (map['delivery_fee'] as num?)?.toDouble() ?? 0,
    serviceChargePercent:
        (map['service_charge_percent'] as num?)?.toDouble() ?? 0,
    fulfillmentStatus: map['fulfillment_status'] as String?,
    orderType: map['order_type'] as String?,
    origin: map['origin'] as String?,
    customerPhone: map['customer_phone'] as String?,
    reviewToken: map['review_token'] as String?,
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'receipt_number': localReceiptKey ?? receiptNumber,
    'remote_receipt_number': localReceiptKey == null ? null : receiptNumber,
    'branch_id': branchId,
    'branch_name': branchName,
    'branch_address': branchAddress,
    'branch_phone': branchPhone,
    'customer_id': customerId,
    'customer_name': customerName,
    'user_id': userId,
    'subtotal': subtotal,
    'discount_amount': discountAmount,
    'tax_amount': taxAmount,
    'total_amount': totalAmount,
    'paid_amount': paidAmount,
    'due_amount': dueAmount,
    'currency_code': currencyCode,
    'exchange_rate': exchangeRate,
    'currency_decimal_places': currencyDecimalPlaces,
    'payment_method': paymentMethod,
    'status': status,
    'created_at': createdAt,
    'notes': notes,
    'sync_status': syncStatus,
    'stock_applied': stockApplied ? 1 : 0,
    'cloud_id': cloudId,
    'source': source,
    'updated_at': updatedAt,
    'loyalty_redeemed': loyaltyRedeemed ? 1 : 0,
    'table_number': tableNumber,
    'service_charge': serviceCharge,
    'delivery_fee': deliveryFee,
    'service_charge_percent': serviceChargePercent,
  };
}

class OrderItemEntity {
  const OrderItemEntity({
    required this.id,
    required this.orderId,
    required this.productId,
    required this.productName,
    required this.qty,
    required this.unitPrice,
    required this.discount,
    required this.lineTotal,
    this.unitCost = 0,
    this.note,
  });

  final int id;
  final int orderId;
  final int productId;
  final String productName;
  final double qty;
  final double unitPrice;
  final double discount;
  final double lineTotal;

  /// What one unit cost the shop at sale time (0 = unknown).
  final double unitCost;

  /// A note for the kitchen ("no onions").
  final String? note;

  /// Line profit, or null when the cost isn't known.
  double? get profit => unitCost > 0 ? lineTotal - unitCost * qty : null;

  factory OrderItemEntity.fromMap(Map<String, Object?> map) => OrderItemEntity(
    id: map['id'] as int,
    orderId: map['order_id'] as int,
    productId: map['product_id'] as int,
    productName: map['product_name'] as String,
    qty: (map['qty'] as num).toDouble(),
    unitPrice: (map['unit_price'] as num).toDouble(),
    discount: (map['discount'] as num).toDouble(),
    lineTotal: (map['line_total'] as num).toDouble(),
    unitCost: (map['unit_cost'] as num?)?.toDouble() ?? 0,
    note: map['note'] as String?,
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'order_id': orderId,
    'product_id': productId,
    'product_name': productName,
    'qty': qty,
    'unit_price': unitPrice,
    'discount': discount,
    'line_total': lineTotal,
    'unit_cost': unitCost,
    'note': note,
  };
}

/// One physical hand-over of money for an order, in its own currency - see
/// order_tenders' table comment in app_database.dart. `kind` is
/// 'tender' (money received) or 'change' (money given back); `amount` is
/// always positive, and `amountInBase` is a snapshot of what that was
/// worth in the shop's base currency at sale time.
class OrderTenderEntity {
  const OrderTenderEntity({
    required this.id,
    required this.orderId,
    required this.kind,
    required this.currencyCode,
    required this.amount,
    required this.amountInBase,
  });

  final int id;
  final int orderId;
  final String kind; // 'tender' | 'change'
  final String currencyCode;
  final double amount;
  final double amountInBase;

  factory OrderTenderEntity.fromMap(Map<String, Object?> map) =>
      OrderTenderEntity(
        id: map['id'] as int,
        orderId: map['order_id'] as int,
        kind: map['kind'] as String,
        currencyCode: map['currency_code'] as String,
        amount: (map['amount'] as num).toDouble(),
        amountInBase: (map['amount_in_base'] as num).toDouble(),
      );

  Map<String, Object?> toMap() => {
    'id': id,
    'order_id': orderId,
    'kind': kind,
    'currency_code': currencyCode,
    'amount': amount,
    'amount_in_base': amountInBase,
  };
}

// ── Due / Payment ───────────────────────────

class DuePaymentEntity {
  const DuePaymentEntity({
    required this.id,
    required this.orderId,
    required this.amount,
    required this.method,
    required this.paidAt,
    required this.userId,
  });

  final int id;
  final int orderId;
  final double amount;
  final String method;
  final String paidAt;
  final int userId;

  factory DuePaymentEntity.fromMap(Map<String, Object?> map) =>
      DuePaymentEntity(
        id: map['id'] as int,
        orderId: map['order_id'] as int,
        amount: (map['amount'] as num).toDouble(),
        method: map['method'] as String,
        paidAt: map['paid_at'] as String,
        userId: map['user_id'] as int,
      );

  Map<String, Object?> toMap() => {
    'id': id,
    'order_id': orderId,
    'amount': amount,
    'method': method,
    'paid_at': paidAt,
    'user_id': userId,
  };
}

// ── Shift ──────────────────────────────────

class ShiftSessionEntity {
  const ShiftSessionEntity({
    required this.id,
    required this.userId,
    required this.openingCash,
    this.expectedCash,
    this.actualCash,
    this.difference,
    this.notes,
    required this.status,
    required this.openedAt,
    this.closedAt,
  });

  final int id;
  final int userId;
  final double openingCash;
  final double? expectedCash;
  final double? actualCash;
  final double? difference;
  final String? notes;
  final String status; // open | closed
  final String openedAt;
  final String? closedAt;

  bool get isOpen => status == 'open' && closedAt == null;

  factory ShiftSessionEntity.fromMap(Map<String, Object?> map) =>
      ShiftSessionEntity(
        id: map['id'] as int,
        userId: map['user_id'] as int,
        openingCash: (map['opening_cash'] as num).toDouble(),
        expectedCash: (map['expected_cash'] as num?)?.toDouble(),
        actualCash: (map['actual_cash'] as num?)?.toDouble(),
        difference: (map['difference'] as num?)?.toDouble(),
        notes: map['notes'] as String?,
        status: map['status'] as String,
        openedAt: map['opened_at'] as String,
        closedAt: map['closed_at'] as String?,
      );

  Map<String, Object?> toMap() => {
    'id': id,
    'user_id': userId,
    'opening_cash': openingCash,
    'expected_cash': expectedCash,
    'actual_cash': actualCash,
    'difference': difference,
    'notes': notes,
    'status': status,
    'opened_at': openedAt,
    'closed_at': closedAt,
  };
}

class ShiftCloseSummary {
  const ShiftCloseSummary({
    required this.openingCash,
    required this.cashOrders,
    required this.cashDuePayments,
    required this.expectedCash,
  });

  final double openingCash;
  final double cashOrders;
  final double cashDuePayments;
  final double expectedCash;
}

// ── Cart (in-memory only) ───────────────────

class CartItem {
  const CartItem({
    required this.product,
    required this.qty,
    required this.unitPrice,
    this.discount = 0,
    this.note,
    this.kitchenLineId,
  });

  final ProductEntity product;
  final double qty;
  final double unitPrice;
  final double discount;

  /// A note for the kitchen ("no onions").
  final String? note;

  /// Stable local fulfillment identity; absent on legacy snapshots.
  final String? kitchenLineId;

  double get lineTotal => (unitPrice * qty) - discount;

  CartItem copyWith({
    ProductEntity? product,
    double? qty,
    double? unitPrice,
    double? discount,
    String? note,
    String? kitchenLineId,
  }) {
    return CartItem(
      product: product ?? this.product,
      qty: qty ?? this.qty,
      unitPrice: unitPrice ?? this.unitPrice,
      discount: discount ?? this.discount,
      note: note ?? this.note,
      kitchenLineId: kitchenLineId ?? this.kitchenLineId,
    );
  }
}

// ── Audit Log ───────────────────────────────

class AuditLogEntity {
  const AuditLogEntity({
    required this.id,
    required this.userId,
    required this.action,
    required this.detail,
    required this.createdAt,
  });

  final int id;
  final int userId;
  final String action;
  final String detail;
  final String createdAt;

  factory AuditLogEntity.fromMap(Map<String, Object?> map) => AuditLogEntity(
    id: map['id'] as int,
    userId: map['user_id'] as int,
    action: map['action'] as String,
    detail: map['detail'] as String,
    createdAt: map['created_at'] as String,
  );
}
