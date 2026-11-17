import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/loyalty_cache.dart';
import 'package:cave_restaurants/core/services/review_link.dart';
import 'package:cave_restaurants/core/utils/receipt_text.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

const shopsWebUrl = 'https://disabled.invalid';

// Only accept binary representation noise, never a real recorded fraction
// which the snapshot would erase. Large ambiguous values use the raw fallback.
bool _fitsReceiptPrecision(double value, int places) {
  final factor = [1, 10, 100, 1000, 10000][places];
  if (value.abs() * factor > 9007199254740991) return false;
  final rounded = double.parse(value.toStringAsFixed(places));
  final magnitude = value.abs() > rounded.abs() ? value.abs() : rounded.abs();
  final tolerance = 8 * 2.220446049250313e-16 * magnitude;
  if (tolerance >= 0.01 / factor) return false;
  if (value == rounded) return true;
  if (value != 0 && rounded == 0) return false;
  return (value - rounded).abs() <= tolerance;
}

/// Sends a sale's receipt on WhatsApp: asks for the number (the customer's,
/// when the sale has one), then opens WhatsApp (app or web) with the
/// receipt typed in - the cashier just presses send. Includes the
/// customer's loyalty stamps and card link when the shop has loyalty on.
/// Needs WhatsApp on this computer or the internet for WhatsApp Web; the
/// sale itself is already saved either way.
Future<void> sendReceiptOnWhatsApp(
  BuildContext context,
  WidgetRef ref, {
  required OrderEntity sale,
  required List<OrderItemEntity> items,
  List<OrderTenderEntity> tenders = const [],
  String? phone,
  LoyaltyCardInfo? card,
}) async {
  if (!context.mounted) return;
  // Keep the saved sale's lines and change even if a caller reuses its lists
  // while the number dialog is open. Never read the current cart here.
  final receiptItems = List<OrderItemEntity>.unmodifiable(items);
  final receiptTenders = List<OrderTenderEntity>.unmodifiable(tenders);
  final t = AppLocalizations.of(context);
  final arabic = t.locale.languageCode == 'ar';
  final phoneForm = GlobalKey<FormState>();
  var enteredNumber = phone ?? '';
  final number = await showDialog<String>(
    context: context,
    builder: (ctx) {
      void submit() {
        if (phoneForm.currentState?.validate() != true) return;
        phoneForm.currentState!.save();
        Navigator.pop(ctx, enteredNumber);
      }

      return AlertDialog(
        title: Text(t.tr('waReceiptTitle')),
        content: Form(
          key: phoneForm,
          child: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.tr('waReceiptBody')),
                const SizedBox(height: 12),
                // With initialValue and no external controller, the field
                // owns its controller until the dialog actually unmounts.
                TextFormField(
                  initialValue: phone ?? '',
                  autofocus: true,
                  keyboardType: TextInputType.phone,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    labelText: t.tr('waReceiptPhone'),
                    hintText: '03 123 456',
                    border: const OutlineInputBorder(),
                  ),
                  validator:
                      (value) =>
                          whatsappNumber(value).isEmpty
                              ? t.tr('requiredField')
                              : null,
                  onSaved: (value) => enteredNumber = value ?? '',
                  onFieldSubmitted: (_) => submit(),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t.tr('cancel')),
          ),
          FilledButton.icon(
            onPressed: submit,
            icon: const Icon(Icons.send, size: 18),
            label: Text(t.tr('waReceiptSend')),
          ),
        ],
      );
    },
  );
  if (number == null || !context.mounted) return;

  final shop = await ref.read(shopServiceProvider).getProfile();
  if (!context.mounted) return;
  final branch = await ThisBranch.load();
  if (!context.mounted) return;
  final settings = await LoyaltySettings.load();
  if (!context.mounted) return;
  final change = receiptTenders
      .where((r) => r.kind == 'change')
      .fold<double>(0, (a, r) => a + r.amountInBase);
  final grossPaid = sale.paidAmount + change;
  final recordedAmounts = [
    sale.discountAmount,
    sale.serviceCharge,
    sale.totalAmount,
    sale.paidAmount,
    sale.dueAmount,
    for (final item in receiptItems) item.lineTotal,
    for (final tender in receiptTenders)
      if (tender.kind == 'change') tender.amountInBase,
  ];
  if (!recordedAmounts.every((value) => value.isFinite) ||
      !sale.serviceChargePercent.isFinite ||
      !change.isFinite ||
      !grossPaid.isFinite ||
      receiptItems.any((item) => !item.qty.isFinite)) {
    CaveToast.show(
      context,
      arabic
          ? 'يحتوي هذا الإيصال على مبالغ مسجّلة غير صالحة ولا يمكن مشاركته. راجع البيع المحفوظ.'
          : 'This receipt has invalid recorded amounts and cannot be shared. Review the saved sale.',
    );
    return;
  }
  // Currency identity and precision belong to the saved sale, not today's
  // base currency, symbols, exchange rates or editable currency rows.
  final code = sale.currencyCode.trim();
  final currencyLabel =
      code.isNotEmpty
          ? code
          : arabic
          ? 'العملة غير مسجّلة'
          : 'Currency not recorded';
  final places = sale.currencyDecimalPlaces;
  final hasPrecision = places != null && places >= 0 && places <= 4;
  final unsafePrecision =
      hasPrecision &&
      recordedAmounts.any((value) => !_fitsReceiptPrecision(value, places));
  String money(double value) =>
      '$currencyLabel ${hasPrecision && !unsafePrecision ? value.toStringAsFixed(places) : value.toString()}';
  final created = DateTime.tryParse(sale.createdAt)?.toLocal();
  final text = receiptText(
    arabic: arabic,
    shopName: shop.localizedName(arabic: arabic),
    branchName: branch?.localizedName(arabic: arabic) ?? '',
    number: sale.receiptNumber,
    date:
        created == null
            ? ''
            : '${created.day.toString().padLeft(2, '0')}/${created.month.toString().padLeft(2, '0')}/${created.year} '
                '${created.hour.toString().padLeft(2, '0')}:${created.minute.toString().padLeft(2, '0')}',
    items: [
      for (final i in receiptItems)
        ReceiptTextLine(qty: i.qty, name: i.productName, total: i.lineTotal),
    ],
    discount: sale.discountAmount,
    serviceCharge: sale.serviceCharge,
    serviceChargePercent: sale.serviceChargePercent,
    total: sale.totalAmount,
    paid: grossPaid,
    change: change,
    due: sale.dueAmount,
    money: (v) => money(v),
    // An order from the shop page has its own code; this computer's sales
    // get theirs from the sale.
    reviewLink:
        !PosProductBoundary.legacyShopsEnabled
            ? null
            : sale.reviewToken != null
            ? '$shopsWebUrl/review/${sale.reviewToken}'
            : await ReviewLink.linkForSale(
              sale.id,
              sale.createdAt,
              savedId: sale.cloudId,
            ),
    // An online order still on its way: where to follow it (plans with
    // order tracking).
    trackLink:
        PosProductBoundary.legacyShopsEnabled &&
                sale.isOnline &&
                sale.reviewToken != null &&
                !const [
                  'delivered',
                  'cancelled',
                ].contains(sale.fulfillmentStatus) &&
                (ref
                        .read(licenseStatusProvider)
                        .valueOrNull
                        ?.license
                        ?.hasFeature('ORDER_TRACKING') ??
                    false)
            ? '$shopsWebUrl/track/${sale.reviewToken}'
            : null,
    loyalty:
        PosProductBoundary.legacyShopsEnabled &&
                settings.enabled &&
                card != null
            ? ReceiptLoyalty(
              stamps: card.stamps,
              required: settings.stampsRequired,
              reward: settings.reward(arabic: arabic),
              link: card.link,
            )
            : null,
  );
  if (!context.mounted) return;
  final precisionNotice =
      !hasPrecision
          ? (arabic
              ? 'دقّة الإيصال الأصلية غير متاحة. تُعرض المبالغ دون تقريب حسب العملة أو تحويلها.'
              : 'Original receipt precision is unavailable. Amounts are shown without currency rounding or conversion.')
          : unsafePrecision
          ? (arabic
              ? 'لا يمكن تطبيق دقّة الإيصال المحفوظة بأمان على هذه المبالغ. تُعرض المبالغ دون تقريب حسب العملة أو تحويلها.'
              : 'The saved receipt precision cannot be safely applied to these amounts. Amounts are shown without currency rounding or conversion.')
          : null;
  final message = precisionNotice == null ? text : '$text\n\n$precisionNotice';
  final uri = Uri.https('wa.me', '/${whatsappNumber(number)}', {
    'text': message,
  });
  var ok = false;
  try {
    ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    // A missing/unavailable platform handler can throw instead of returning
    // false. The sale is already saved; report the same failure, without retry.
  }
  if (!ok && context.mounted) {
    CaveToast.show(context, t.tr('waReceiptFailed'));
  }
}
