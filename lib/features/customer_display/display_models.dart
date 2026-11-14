import 'dart:typed_data';
import 'dart:convert';

/// What the customer-facing screen is showing.
enum DisplayStage { idle, selling, paying, thanks }

DisplayStage _stageOf(Object? v) => DisplayStage.values.firstWhere(
  (s) => s.name == v,
  orElse: () => DisplayStage.idle,
);

/// One line of the bill, already formatted for the customer.
///
/// The display only ever receives these strings: no cost price, stock,
/// SKU, profit or staff detail is part of the model, so none can leak.
class DisplayLine {
  const DisplayLine({
    required this.name,
    required this.qtyText,
    required this.unitText,
    required this.totalText,
    this.imagePath,
    this.discountText,
    this.note,
  });

  final String name;
  final String qtyText;
  final String unitText;
  final String totalText;
  final String? imagePath;

  /// "-1.00" when the line has its own discount.
  final String? discountText;

  /// A note the customer asked for ("no onions"). Never an internal note.
  final String? note;

  Map<String, Object?> toJson() => {
    'name': name,
    'qty': qtyText,
    'unit': unitText,
    'total': totalText,
    if (imagePath != null) 'image': imagePath,
    if (discountText != null) 'discount': discountText,
    if (note != null) 'note': note,
  };

  factory DisplayLine.fromJson(Map<String, dynamic> j) => DisplayLine(
    name: '${j['name'] ?? ''}',
    qtyText: '${j['qty'] ?? ''}',
    unitText: '${j['unit'] ?? ''}',
    totalText: '${j['total'] ?? ''}',
    imagePath: j['image'] as String?,
    discountText: j['discount'] as String?,
    note: j['note'] as String?,
  );

  @override
  bool operator ==(Object other) =>
      other is DisplayLine &&
      other.name == name &&
      other.qtyText == qtyText &&
      other.unitText == unitText &&
      other.totalText == totalText &&
      other.imagePath == imagePath &&
      other.discountText == discountText &&
      other.note == note;

  @override
  int get hashCode => Object.hash(
    name,
    qtyText,
    unitText,
    totalText,
    imagePath,
    discountText,
    note,
  );
}

/// How the customer is paying, and what they see for it.
enum DisplayPayment { cash, card, whish, due, mixed }

DisplayPayment _paymentOf(Object? v) => DisplayPayment.values.firstWhere(
  (s) => s.name == v,
  orElse: () => DisplayPayment.cash,
);

/// Everything the customer screen draws, as one message. Pure data, so it
/// can go to a second window or to a tablet over the network unchanged.
class DisplaySnapshot {
  const DisplaySnapshot({
    this.stage = DisplayStage.idle,
    this.lines = const [],
    this.changedIndex,
    this.itemCount = 0,
    this.subtotalText,
    this.discountText,
    this.taxText,
    this.serviceText,
    this.totalText,
    this.payment,
    this.tenderedText,
    this.changeText,
    this.whishQrPath,
    this.whishQrBase64,
    this.whishPhone,
    this.customerName,
    this.receiptNumber,
    this.pointsText,
    this.reviewUrl,
  });

  final DisplayStage stage;
  final List<DisplayLine> lines;

  /// The line that just changed (highlighted, scrolled into view).
  final int? changedIndex;
  final int itemCount;
  final String? subtotalText;
  final String? discountText;
  final String? taxText;
  final String? serviceText;
  final String? totalText;

  // Paying
  final DisplayPayment? payment;
  final String? tenderedText;
  final String? changeText;
  final String? whishQrPath;

  /// Frozen original recipient image, not a mutable file on another window.
  final String? whishQrBase64;
  Uint8List? get whishQrBytes {
    final value = whishQrBase64;
    if (value == null || value.isEmpty || value.length > 2800000) return null;
    try {
      final bytes = base64Decode(value);
      return bytes.length <= 2 * 1024 * 1024 ? bytes : null;
    } on FormatException {
      return null;
    }
  }

  final String? whishPhone;

  /// Only when the shop turned "show the customer's name" on.
  final String? customerName;

  // Thank you
  final String? receiptNumber;
  final String? pointsText;
  final String? reviewUrl;

  static const idle = DisplaySnapshot();

  DisplaySnapshot copyWith({
    DisplayStage? stage,
    String? tenderedText,
    String? changeText,
  }) => DisplaySnapshot(
    stage: stage ?? this.stage,
    lines: lines,
    changedIndex: changedIndex,
    itemCount: itemCount,
    subtotalText: subtotalText,
    discountText: discountText,
    taxText: taxText,
    serviceText: serviceText,
    totalText: totalText,
    payment: payment,
    tenderedText: tenderedText ?? this.tenderedText,
    changeText: changeText ?? this.changeText,
    whishQrPath: whishQrPath,
    whishQrBase64: whishQrBase64,
    whishPhone: whishPhone,
    customerName: customerName,
    receiptNumber: receiptNumber,
    pointsText: pointsText,
    reviewUrl: reviewUrl,
  );

  /// Every key a message can carry. A test checks `toJson` against this list,
  /// so a field with private information cannot be added by accident.
  static const allowedKeys = <String>{
    'stage',
    'lines',
    'changed',
    'items',
    'subtotal',
    'discount',
    'tax',
    'service',
    'total',
    'payment',
    'tendered',
    'change',
    'whishQr',
    'whishQrBase64',
    'whishPhone',
    'customer',
    'receipt',
    'points',
    'review',
  };

  Map<String, Object?> toJson() => {
    'stage': stage.name,
    'lines': [for (final l in lines) l.toJson()],
    if (changedIndex != null) 'changed': changedIndex,
    'items': itemCount,
    if (subtotalText != null) 'subtotal': subtotalText,
    if (discountText != null) 'discount': discountText,
    if (taxText != null) 'tax': taxText,
    if (serviceText != null) 'service': serviceText,
    if (totalText != null) 'total': totalText,
    if (payment != null) 'payment': payment!.name,
    if (tenderedText != null) 'tendered': tenderedText,
    if (changeText != null) 'change': changeText,
    if (whishQrBase64 == null && whishQrPath != null) 'whishQr': whishQrPath,
    if (whishQrBytes != null) 'whishQrBase64': base64Encode(whishQrBytes!),
    if (whishPhone != null) 'whishPhone': whishPhone,
    if (customerName != null) 'customer': customerName,
    if (receiptNumber != null) 'receipt': receiptNumber,
    if (pointsText != null) 'points': pointsText,
    if (reviewUrl != null) 'review': reviewUrl,
  };

  factory DisplaySnapshot.fromJson(Map<String, dynamic> j) => DisplaySnapshot(
    stage: _stageOf(j['stage']),
    lines: [
      for (final l in (j['lines'] as List? ?? const []))
        DisplayLine.fromJson(Map<String, dynamic>.from(l as Map)),
    ],
    changedIndex: j['changed'] as int?,
    itemCount: (j['items'] as num?)?.toInt() ?? 0,
    subtotalText: j['subtotal'] as String?,
    discountText: j['discount'] as String?,
    taxText: j['tax'] as String?,
    serviceText: j['service'] as String?,
    totalText: j['total'] as String?,
    payment: j['payment'] == null ? null : _paymentOf(j['payment']),
    tenderedText: j['tendered'] as String?,
    changeText: j['change'] as String?,
    whishQrPath: j['whishQr'] as String?,
    whishQrBase64: j['whishQrBase64'] as String?,
    whishPhone: j['whishPhone'] as String?,
    customerName: j['customer'] as String?,
    receiptNumber: j['receipt'] as String?,
    pointsText: j['points'] as String?,
    reviewUrl: j['review'] as String?,
  );

  String encode() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      other is DisplaySnapshot && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}

/// How the customer screen looks and what it says when nothing is being
/// sold. Sent when the window opens and whenever the settings change.
class DisplayConfig {
  const DisplayConfig({
    this.language = 'en',
    this.theme = 'light',
    this.showPictures = true,
    this.shopName = '',
    this.shopNameAr = '',
    this.logoPath,
    this.welcomeEn = '',
    this.welcomeAr = '',
    this.promoImages = const [],
    this.promoSeconds = 8,
    this.thanksSeconds = 8,
    this.shopUrl,
  });

  /// 'en' or 'ar'.
  final String language;

  /// 'light', 'dark' or 'black'.
  final String theme;
  final bool showPictures;
  final String shopName;
  final String shopNameAr;
  final String? logoPath;
  final String welcomeEn;
  final String welcomeAr;

  /// Pictures shown one after the other while idle (file paths).
  final List<String> promoImages;
  final int promoSeconds;
  final int thanksSeconds;

  /// The shop's page, shown as a QR while idle when set.
  final String? shopUrl;

  bool get isArabic => language == 'ar';

  String get name =>
      isArabic && shopNameAr.trim().isNotEmpty ? shopNameAr : shopName;

  String get welcome {
    final text = isArabic ? welcomeAr : welcomeEn;
    return text.trim();
  }

  Map<String, Object?> toJson() => {
    'language': language,
    'theme': theme,
    'pictures': showPictures,
    'name': shopName,
    'nameAr': shopNameAr,
    if (logoPath != null) 'logo': logoPath,
    'welcomeEn': welcomeEn,
    'welcomeAr': welcomeAr,
    'promos': promoImages,
    'promoSeconds': promoSeconds,
    'thanksSeconds': thanksSeconds,
    if (shopUrl != null) 'shopUrl': shopUrl,
  };

  factory DisplayConfig.fromJson(Map<String, dynamic> j) => DisplayConfig(
    language: j['language'] == 'ar' ? 'ar' : 'en',
    theme:
        const {'light', 'dark', 'black'}.contains(j['theme'])
            ? j['theme'] as String
            : 'light',
    showPictures: j['pictures'] != false,
    shopName: '${j['name'] ?? ''}',
    shopNameAr: '${j['nameAr'] ?? ''}',
    logoPath: j['logo'] as String?,
    welcomeEn: '${j['welcomeEn'] ?? ''}',
    welcomeAr: '${j['welcomeAr'] ?? ''}',
    promoImages: [for (final p in (j['promos'] as List? ?? const [])) '$p'],
    promoSeconds: ((j['promoSeconds'] as num?)?.toInt() ?? 8).clamp(3, 60),
    thanksSeconds: ((j['thanksSeconds'] as num?)?.toInt() ?? 8).clamp(3, 60),
    shopUrl: j['shopUrl'] as String?,
  );

  String encode() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      other is DisplayConfig && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}

/// Static words on the customer screen, in both languages.
class DisplayStrings {
  const DisplayStrings(this.ar);
  final bool ar;

  String get items => ar ? 'المشتريات' : 'Your items';
  String get subtotal => ar ? 'المجموع الفرعي' : 'Subtotal';
  String get discount => ar ? 'الخصم' : 'Discount';
  String get tax => ar ? 'الضريبة' : 'Tax';
  String get service => ar ? 'رسوم الخدمة' : 'Service charge';
  String get total => ar ? 'الإجمالي' : 'Total';
  String get amountDue => ar ? 'المبلغ المطلوب' : 'Amount due';
  String get tendered => ar ? 'المبلغ المدفوع' : 'Received';
  String get change => ar ? 'الباقي' : 'Change';
  String get cash => ar ? 'الدفع نقداً' : 'Paying cash';
  String get card => ar ? 'الدفع بالبطاقة' : 'Paying by card';
  String get whish => ar ? 'الدفع عبر ويش' : 'Pay with Whish';
  String get whishHint =>
      ar ? 'امسح الرمز أو أرسل المبلغ إلى الرقم' : 'Scan the code or send to';
  String get due => ar ? 'على الحساب' : 'On account';
  String get mixed =>
      ar ? 'الدفع بعملات متعددة' : 'Paying in several currencies';
  String get thanks => ar ? 'شكراً لزيارتكم' : 'Thank you';
  String get thanksSub => ar ? 'نراكم قريباً' : 'See you soon';
  String get receipt => ar ? 'رقم الإيصال' : 'Receipt';
  String get points => ar ? 'نقاط الولاء' : 'Loyalty points';
  String get review => ar ? 'قيّم زيارتك' : 'Rate your visit';
  String get shopQr => ar ? 'اطلب عبر الإنترنت' : 'Order online';
  String get welcomeDefault => ar ? 'أهلاً وسهلاً' : 'Welcome';
  String get yourName => ar ? 'أهلاً' : 'Hello';

  String paying(DisplayPayment p) => switch (p) {
    DisplayPayment.cash => cash,
    DisplayPayment.card => card,
    DisplayPayment.whish => whish,
    DisplayPayment.due => due,
    DisplayPayment.mixed => mixed,
  };
}
