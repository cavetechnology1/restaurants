import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/support_contact.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// "Need help paying?" under the subscription payment methods: WhatsApp
/// (shop, plan and amount already written), call, or email Cave. Same card
/// as the web and mobile apps; the contact is the one admins set online.
class PaymentHelpCard extends ConsumerWidget {
  const PaymentHelpCard({
    super.key,
    required this.shopName,
    required this.planName,
    required this.amount,
    this.discountCode,
  });

  final String shopName;
  final String planName;
  final String amount;
  final String? discountCode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final contact =
        ref.watch(supportContactProvider).valueOrNull ??
        SupportContact.defaults;
    final message = [
      t
          .tr('supportPayHelpMessage')
          .replaceAll('{shop}', shopName)
          .replaceAll('{plan}', planName)
          .replaceAll('{amount}', amount),
      if (discountCode?.isNotEmpty == true)
        t.tr('supportPayHelpCode').replaceAll('{code}', discountCode!),
    ].join('\n');
    final wa = contact.whatsappUri(message);

    Future<void> open(Uri uri) async {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && context.mounted) {
        CaveToast.show(context, t.tr('supportOpenFailed'));
      }
    }

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.support_agent, color: cs.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t.tr('supportPayHelpTitle'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  t.tr('supportPayHelpBody'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (wa != null)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF25D366),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => open(wa),
                        icon: const Icon(Icons.chat, size: 16),
                        label: Text(t.tr('supportWhatsappUs')),
                      ),
                    if (contact.phone.isNotEmpty)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed:
                            () => open(
                              Uri(
                                scheme: 'tel',
                                path: contact.phone.replaceAll(' ', ''),
                              ),
                            ),
                        icon: const Icon(Icons.call, size: 16),
                        label: Text(
                          contact.phone,
                          textDirection: TextDirection.ltr,
                        ),
                      ),
                    if (contact.email.isNotEmpty)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed:
                            () => open(
                              contact.mailtoUri(
                                subject: t
                                    .tr('supportPayHelpSubject')
                                    .replaceAll('{shop}', shopName),
                                body: message,
                              ),
                            ),
                        icon: const Icon(Icons.email_outlined, size: 16),
                        label: Text(t.tr('supportEmailUs')),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
