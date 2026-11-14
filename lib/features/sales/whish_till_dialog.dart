import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';

/// Taking a Whish payment at the till: the shop's QR (large, for the
/// customer to scan) and Whish number with the amount to send. The cashier
/// completes the sale once the money shows in the shop's Whish app.
/// Returns true when the cashier confirms it was received.
Future<bool> showWhishTillDialog({
  required BuildContext context,
  required WhishSettings settings,
  required String amountText,
  Uint8List? frozenQrBytes,
  bool frozenRecipient = false,
}) async {
  final t = AppLocalizations.of(context);
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      return AlertDialog(
        title: Row(
          children: [
            Image.asset('assets/images/whishpay.png', height: 22),
            const SizedBox(width: 10),
            Expanded(child: Text(t.tr('whishTillTitle'))),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                t.tr('whishTillAmount'),
                style: Theme.of(ctx).textTheme.bodyMedium,
              ),
              const SizedBox(height: 4),
              LtrText(
                amountText,
                style: Theme.of(ctx).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 16),
              if (frozenQrBytes != null ||
                  (!frozenRecipient && settings.hasQrFile))
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: cs.outlineVariant),
                  ),
                  child:
                      frozenQrBytes != null
                          ? Image.memory(
                            frozenQrBytes,
                            width: 260,
                            height: 260,
                            fit: BoxFit.contain,
                          )
                          : Image.file(
                            File(settings.qrLocalPath!),
                            width: 260,
                            height: 260,
                            fit: BoxFit.contain,
                          ),
                ),
              if (settings.phone.trim().isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  t.tr('whishTillOrSend'),
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                LtrText(
                  settings.phone,
                  style: Theme.of(
                    ctx,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
              ],
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(t.tr('whishTillCheck'))),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t.tr('cancel')),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.check),
            label: Text(t.tr('whishTillReceived')),
          ),
        ],
      );
    },
  );
  return result == true;
}
