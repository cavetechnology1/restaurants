import 'package:flutter/material.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'settings_shared.dart';
import '../../restaurant/restaurant_service_map.dart';

/// Honest availability page; no dead login or purchase buttons. The legacy
/// Shops account/subscription screens must not be used for independent POS.
class PosServicesPage extends StatelessWidget {
  const PosServicesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const RestaurantServiceMap(),
          const SizedBox(height: 16),
          _section(
            context,
            Icons.computer_outlined,
            t.tr('posOfflineTitle'),
            t.tr('posOfflineBody'),
          ),
          const SizedBox(height: 16),
          _section(
            context,
            Icons.account_circle_outlined,
            t.tr('caveAccount'),
            t.tr('posAccountsPending'),
          ),
          const SizedBox(height: 16),
          _section(
            context,
            Icons.workspace_premium_outlined,
            t.tr('posPlansTitle'),
            t.tr('posPlansPending'),
          ),
        ],
      ),
    );
  }

  Widget _section(
    BuildContext context,
    IconData icon,
    String title,
    String body,
  ) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(body),
          ],
        ),
      ),
    );
  }
}
