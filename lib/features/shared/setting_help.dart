import 'package:flutter/material.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';

class SettingHelpButton extends StatelessWidget {
  const SettingHelpButton({super.key, required this.topic});
  final String topic;
  static String? topicForTitle(BuildContext context, String? title) {
    final t = AppLocalizations.of(context);
    const labels = {
      'productSettings': 'sku',
      'barcodeGenerator': 'barcode',
      'posBehavior': 'shifts',
      'baseCurrency': 'currency',
      'autoBackupEnabled': 'backup',
      'availableBackups': 'backup',
      'archiveTitle': 'archive',
      'optimizeDatabase': 'optimize',
      'localSecurityTitle': 'security',
      'cloudSync': 'sync',
    };
    for (final entry in labels.entries) {
      if (title == t.tr(entry.key)) return entry.value;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return IconButton(
      tooltip: t.tr('settingHelp_${topic}_title'),
      icon: const Icon(Icons.info_outline, size: 20),
      onPressed:
          () => showDialog<void>(
            context: context,
            builder:
                (ctx) => AlertDialog(
                  title: Text(t.tr('settingHelp_${topic}_title')),
                  content: Text(t.tr('settingHelp_${topic}_body')),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(t.tr('close')),
                    ),
                  ],
                ),
          ),
    );
  }
}
