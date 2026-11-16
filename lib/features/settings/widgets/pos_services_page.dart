import 'package:flutter/material.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'settings_shared.dart';
import 'restaurants_plan_status_card.dart';
import 'cloud_commercial_status_card.dart';
import 'cloud_plan_journey_card.dart';
import 'cloud_accounts_connection_card.dart';
import 'cloud_workspace_card.dart';
import '../../../core/services/cloud_workspace_access.dart';
import '../../../core/services/cloud_product_access.dart';
import '../../../core/services/cloud_plan_journey.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/auth/permissions.dart';
import '../../../core/providers/providers.dart';
import '../../restaurant/ingredient_inventory_screen.dart' show ingredientText;
import '../../restaurant/restaurant_service_map.dart';

/// Honest availability page; no dead login or purchase buttons. The legacy
/// Shops account/subscription screens must not be used for independent POS.
class PosServicesPage extends ConsumerWidget {
  const PosServicesPage({
    super.key,
    this.cloudAccess,
    this.cloudWorkspace,
    this.cloudJourney,
    this.cloudSessionGeneration,
  });
  final CloudProductAccess? cloudAccess;
  final CloudWorkspaceAccess? cloudWorkspace;
  final CloudPlanJourney? cloudJourney;
  final Object? cloudSessionGeneration;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actor = ref.watch(currentUserProvider);
    if (actor == null ||
        !roleCan(actor.role, Permission.manageAccountAndCloud)) {
      return Text(
        ingredientText(context, 'Owner access required', 'يلزم حساب المالك'),
      );
    }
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
          const RestaurantsPlanStatusCard(),
          const SizedBox(height: 16),
          const CloudCommercialStatusCard(),
          const SizedBox(height: 16),
          if (cloudJourney == null)
            cloudWorkspace != null
                ? CloudWorkspaceCard(access: cloudWorkspace!)
                : CloudAccountsConnectionCard(access: cloudAccess)
          else
            CloudPlanJourneyCard(
              journey: cloudJourney,
              sessionGeneration: cloudSessionGeneration,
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
