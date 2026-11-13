/// A sale as a WhatsApp message - the same text as the web and mobile apps
/// (web: src/features/orders/domain/receiptText.js).
library;

class ReceiptTextLine {
  const ReceiptTextLine({
    required this.qty,
    required this.name,
    required this.total,
  });
  final double qty;
  final String name;
  final double total;
}

class ReceiptLoyalty {
  const ReceiptLoyalty({
    required this.stamps,
    required this.required,
    this.reward = '',
    this.link,
  });
  final int stamps;
  final int required;
  final String reward;
  final String? link;
}

String _qty(double q) =>
    q == q.roundToDouble()
        ? q.toInt().toString()
        : q.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');

String receiptText({
  required bool arabic,
  required String shopName,
  String branchName = '',
  String number = '',
  String date = '',
  required List<ReceiptTextLine> items,
  double discount = 0,
  double serviceCharge = 0,
  double serviceChargePercent = 0,
  double deliveryFee = 0,
  String deliveryArea = '',
  required double total,
  double? paid,
  double change = 0,
  double due = 0,
  required String Function(double) money,
  ReceiptLoyalty? loyalty,
  String? reviewLink,
  String? trackLink,
}) {
  final l = arabic ? _ar : _en;
  final lines = <String>[
    '*$shopName*${branchName.isNotEmpty ? ' - $branchName' : ''}',
    [
      if (number.isNotEmpty) '${l['receipt']} $number',
      if (date.isNotEmpty) date,
    ].join(' · '),
    '',
    for (final it in items) '${_qty(it.qty)} × ${it.name}  ${money(it.total)}',
    '',
    if (discount > 0) '${l['discount']}: -${money(discount)}',
    if (serviceCharge > 0)
      '${l['serviceCharge']}${serviceChargePercent > 0 ? ' (${_qty(serviceChargePercent)}%)' : ''}: ${money(serviceCharge)}',
    if (deliveryFee > 0)
      '${l['delivery']}${deliveryArea.isNotEmpty ? ' ($deliveryArea)' : ''}: ${money(deliveryFee)}',
    '*${l['total']}: ${money(total)}*',
    if (paid != null)
      '${l['paid']}: ${money(paid)}${change > 0 ? ' · ${l['change']}: ${money(change)}' : ''}',
    if (due > 0) '${l['due']}: ${money(due)}',
  ];
  if (loyalty != null && loyalty.required > 0) {
    final reward = loyalty.reward.trim();
    final inCard = loyalty.stamps % loyalty.required;
    final left = loyalty.required - inCard;
    lines.add('');
    if (loyalty.stamps >= loyalty.required) {
      lines.add(
        arabic
            ? '⭐ ${reward.isNotEmpty ? 'مكافأتك جاهزة: $reward!' : 'مكافأتك جاهزة!'}'
            : '⭐ ${reward.isNotEmpty ? 'Your reward is ready: $reward!' : 'Your reward is ready!'}',
      );
    } else {
      final leftText =
          arabic
              ? (reward.isNotEmpty
                  ? 'باقي $left للحصول على $reward'
                  : 'باقي $left للحصول على مكافأتك')
              : (reward.isNotEmpty
                  ? '$left more for $reward'
                  : '$left more for your reward');
      lines.add('⭐ ${l['stamps']}: $inCard/${loyalty.required} - $leftText');
    }
    if (loyalty.link != null) lines.add('${l['card']}: ${loyalty.link}');
  }
  if (trackLink != null) {
    lines
      ..add('')
      ..add('${l['track']}: $trackLink');
  }
  if (reviewLink != null) {
    lines
      ..add('')
      ..add('${l['rate']}: $reviewLink');
  }
  lines
    ..add('')
    ..add(l['thanks']!);
  return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n');
}

const _en = {
  'receipt': 'Receipt',
  'discount': 'Discount',
  'serviceCharge': 'Service charge',
  'delivery': 'Delivery',
  'total': 'Total',
  'paid': 'Paid',
  'change': 'Change',
  'due': 'Still to pay',
  'stamps': 'Stamps',
  'card': 'Your card',
  'track': 'Track your order',
  'rate': 'How was it? Rate us',
  'thanks': 'Thank you!',
};

const _ar = {
  'receipt': 'إيصال',
  'discount': 'خصم',
  'serviceCharge': 'رسوم الخدمة',
  'delivery': 'التوصيل',
  'total': 'المجموع',
  'paid': 'المدفوع',
  'change': 'الباقي',
  'due': 'المتبقي للدفع',
  'stamps': 'الأختام',
  'card': 'بطاقتك',
  'track': 'تتبّع طلبك',
  'rate': 'كيف كانت تجربتك؟ قيّمنا',
  'thanks': 'شكراً لك!',
};

/// Digits only, Arabic digits converted.
String _digits(String s) => s
    .replaceAllMapped(RegExp('[٠-٩]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0660}')
    .replaceAllMapped(RegExp('[۰-۹]'), (m) => '${m[0]!.codeUnitAt(0) - 0x06F0}')
    .replaceAll(RegExp(r'\D'), '');

/// Same key as the server: digits only, no country code (961) or leading 0.
/// Null when it's too short to be a phone number.
String? phoneKey(String? phone) {
  var d = _digits(phone ?? '');
  if (d.startsWith('00')) d = d.substring(2);
  if (d.startsWith('961') && d.length > 9) d = d.substring(3);
  d = d.replaceFirst(RegExp(r'^0+'), '');
  return d.length >= 6 ? d : null;
}

/// A number for wa.me: Lebanese numbers without a country code get 961.
String whatsappNumber(String? phone) {
  final raw = (phone ?? '').trim();
  final d = _digits(raw);
  if (d.isEmpty) return '';
  if (d.startsWith('00')) return d.substring(2);
  if (raw.startsWith('+') || d.startsWith('961')) return d;
  return '961${d.replaceFirst(RegExp(r'^0+'), '')}';
}

const loyaltyCardBaseUrl = 'https://disabled.invalid';

const _update = {
  'en': {
    'confirmed': '{shop} confirmed your order {n}.',
    'preparing': 'your order {n} from {shop} is being prepared.',
    'readyDelivery':
        'your order {n} from {shop} is ready and will be on its way soon.',
    'onTheWay': 'your order {n} from {shop} is on its way.',
    'readyPickup': 'your order {n} from {shop} is ready for pickup.',
    'ready': 'your order {n} from {shop} is ready.',
    'delivered': 'thank you for your order {n} from {shop}!',
    'cancelled':
        'your order {n} from {shop} was cancelled. Reply here if you have a question.',
    'follow': 'Follow it here',
    'rate': 'How was it? Rate us',
  },
  'ar': {
    'confirmed': 'أكّد {shop} طلبك {n}.',
    'preparing': 'طلبك {n} من {shop} قيد التحضير.',
    'readyDelivery': 'طلبك {n} من {shop} جاهز وسيكون في الطريق إليك قريباً.',
    'onTheWay': 'طلبك {n} من {shop} في الطريق إليك.',
    'readyPickup': 'طلبك {n} من {shop} جاهز للاستلام.',
    'ready': 'طلبك {n} من {shop} جاهز.',
    'delivered': 'شكراً لطلبك {n} من {shop}!',
    'cancelled': 'تم إلغاء طلبك {n} من {shop}. أجبنا هنا إن كان لديك سؤال.',
    'follow': 'تابعه من هنا',
    'rate': 'كيف كانت تجربتك؟ قيّمنا',
  },
};

/// The message to a customer when their online order moves along (or is
/// cancelled) - the same as the web's orderUpdateText. Empty for a status
/// with nothing to tell.
String orderUpdateText({
  required bool arabic,
  String name = '',
  String number = '',
  String shopName = '',
  required String status,
  String? orderType,
  String? trackLink,
  String? reviewLink,
}) {
  final l = _update[arabic ? 'ar' : 'en']!;
  final key =
      status == 'on_the_way'
          ? 'onTheWay'
          : status == 'ready'
          ? (orderType == 'delivery'
              ? 'readyDelivery'
              : orderType == 'takeaway'
              ? 'readyPickup'
              : 'ready')
          : status;
  final say = l[key];
  if (say == null || key == 'follow' || key == 'rate') return '';
  var first = name.trim().split(RegExp(r'\s+')).first;
  if (RegExp(r'^walk-?in', caseSensitive: false).hasMatch(first)) first = '';
  final hi =
      arabic
          ? (first.isEmpty ? 'مرحباً،' : 'مرحباً $first،')
          : (first.isEmpty ? 'Hello,' : 'Hi $first,');
  final lines = [
    '$hi ${say.replaceAll('{n}', number).replaceAll('{shop}', shopName)}'
        .replaceAll(RegExp(' +'), ' ')
        .trim(),
  ];
  if (status == 'delivered' && reviewLink != null) {
    lines.add('${l['rate']}: $reviewLink');
  } else if (status != 'cancelled' &&
      status != 'delivered' &&
      trackLink != null) {
    lines.add('${l['follow']}: $trackLink');
  }
  return lines.join('\n');
}
