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
  final t = AppLocalizations.of(context);
  final arabic = t.locale.languageCode == 'ar';
  final phoneCtrl = TextEditingController(text: phone ?? '');
  final number = await showDialog<String>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          title: Text(t.tr('waReceiptTitle')),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.tr('waReceiptBody')),
                const SizedBox(height: 12),
                TextField(
                  controller: phoneCtrl,
                  autofocus: true,
                  keyboardType: TextInputType.phone,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    labelText: t.tr('waReceiptPhone'),
                    hintText: '03 123 456',
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (v) => Navigator.pop(ctx, v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t.tr('cancel')),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, phoneCtrl.text),
              icon: const Icon(Icons.send, size: 18),
              label: Text(t.tr('waReceiptSend')),
            ),
          ],
        ),
  );
  if (number == null) return;

  final shop = await ref.read(shopServiceProvider).getProfile();
  final branch = await ThisBranch.load();
  final settings = await LoyaltySettings.load();
  final money = ref.read(moneyFormatterProvider);
  final change = tenders
      .where((r) => r.kind == 'change')
      .fold<double>(0, (a, r) => a + r.amountInBase);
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
      for (final i in items)
        ReceiptTextLine(qty: i.qty, name: i.productName, total: i.lineTotal),
    ],
    discount: sale.discountAmount,
    serviceCharge: sale.serviceCharge,
    serviceChargePercent: sale.serviceChargePercent,
    total: sale.totalAmount,
    paid: sale.paidAmount + change,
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
  final uri = Uri.https('wa.me', '/${whatsappNumber(number)}', {'text': text});
  final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) {
    CaveToast.show(context, t.tr('waReceiptFailed'));
  }
}
