import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class RegistrationCard extends ConsumerWidget {
  const RegistrationCard({
    super.key,
    this.signedIn = false,
    this.activating = false,
    this.onRetry,
  });
  final bool signedIn;
  final bool activating;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!PosProductBoundary.legacyShopsEnabled) return const SizedBox.shrink();
    final capacity = ref.watch(localCapacityProvider).valueOrNull;
    if (ref.watch(currentUserProvider)?.role != 'owner' ||
        capacity == null ||
        capacity['products'] == 0) {
      return const SizedBox.shrink();
    }
    final t = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t.tr(
                  signedIn
                      ? 'caveActivationPendingTitle'
                      : 'registerUnlimitedTitle',
                ),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                t.tr(
                  signedIn
                      ? (activating
                          ? 'caveActivationProgress'
                          : 'caveActivationPendingBody')
                      : 'registerUnlimitedBody',
                ),
              ),
              const SizedBox(height: 12),
              if (signedIn)
                OutlinedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: Text(t.tr('refresh')),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      icon: const Icon(Icons.person_add_alt),
                      label: Text(t.tr('registerWithCave')),
                      onPressed: () async {
                        var opened = false;
                        try {
                          opened = await launchUrl(
                            Uri.parse('https://disabled.invalid'),
                            mode: LaunchMode.externalApplication,
                          );
                        } catch (_) {}
                        if (!opened && context.mounted) {
                          CaveToast.show(
                            context,
                            t.tr('registerBrowserFailed'),
                          );
                        }
                      },
                    ),
                    OutlinedButton(
                      onPressed:
                          () => Navigator.of(
                            context,
                          ).pushNamed(Routes.settings, arguments: 'account'),
                      child: Text(t.tr('signInCaveOnce')),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
