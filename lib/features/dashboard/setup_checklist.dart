import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/starter_templates.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/app/theme.dart';

/// Whether each desktop setup step is done - pure, for tests.
class DesktopSetupStep {
  const DesktopSetupStep(this.id, this.done);
  final String id;
  final bool done;

  static const targetProducts = 5;

  static List<DesktopSetupStep> of({
    required bool hasBusinessType,
    required int categories,
    required bool hasShopDetails,
    required int products,
    required bool hasPrinter,
    required int sales,
    required bool online,
  }) => [
    DesktopSetupStep('type', hasBusinessType || categories > 0),
    DesktopSetupStep('shop', hasShopDetails),
    DesktopSetupStep('products', products >= targetProducts),
    DesktopSetupStep('printer', hasPrinter),
    DesktopSetupStep('sale', sales > 0),
    if (PosProductBoundary.legacyShopsEnabled)
      DesktopSetupStep('online', online),
  ];
}

/// "Get your shop ready" on the dashboard. Standalone setup checks only local
/// essentials. The legacy online-shop step exists only when that integration is
/// explicitly available; optional Cloud services never block offline readiness.
class SetupChecklist extends ConsumerStatefulWidget {
  const SetupChecklist({super.key});

  @override
  ConsumerState<SetupChecklist> createState() => _SetupChecklistState();
}

class _SetupChecklistState extends ConsumerState<SetupChecklist> {
  static const _kDismissed = 'setup_checklist_dismissed';
  static const _kType = 'business_type';
  bool? _dismissed;
  String? _type;
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(preferencesServiceProvider);
    Future.wait([prefs.getString(_kDismissed), prefs.getString(_kType)]).then((
      v,
    ) {
      if (mounted) {
        setState(() {
          _dismissed = v[0] == 'true';
          _type = v[1];
        });
      }
    });
  }

  Future<void> _pickType(String type, AppLocalizations t) async {
    setState(() => _applying = true);
    final products = ref.read(productServiceProvider);
    final existing = await ref.read(categoryListProvider.future);
    // Only on an empty shop - never mixes with the owner's own categories.
    if (existing.isEmpty) {
      final ar = t.locale.languageCode == 'ar';
      var order = 0;
      for (final (en, arName)
          in starterTemplates[type] ?? const <(String, String)>[]) {
        await products.createCategory(ar ? arName : en, displayOrder: order++);
      }
      ref.invalidate(categoryListProvider);
    }
    await ref.read(preferencesServiceProvider).setString(_kType, type);
    if (mounted) {
      setState(() {
        _type = type;
        _applying = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_dismissed != false) return const SizedBox.shrink();
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final categories = ref.watch(categoryListProvider).valueOrNull;
    final products = ref.watch(productListProvider).valueOrNull;
    final hasOrders = ref.watch(setupHasOrdersProvider).valueOrNull;
    final profile = ref.watch(shopProfileProvider).valueOrNull;
    final printer = ref.watch(preferredPrinterNameProvider).valueOrNull;
    final linked =
        PosProductBoundary.legacyShopsEnabled
            ? ref.watch(cloudSyncLinkedShopIdProvider).valueOrNull
            : null;
    if (categories == null || products == null || hasOrders == null) {
      return const SizedBox.shrink();
    }
    final steps = DesktopSetupStep.of(
      hasBusinessType: (_type ?? '').isNotEmpty,
      categories: categories.length,
      // First-run setup requires a name; receipt contact details stay optional.
      // Use the same saved-name rule before and after a fresh provider/DB read.
      hasShopDetails: (profile?.name ?? '').trim().isNotEmpty,
      products: products.length,
      hasPrinter: (printer ?? '').isNotEmpty,
      sales: hasOrders ? 1 : 0,
      online: (linked ?? '').isNotEmpty,
    );
    final done = steps.where((s) => s.done).length;
    if (done == steps.length) return const SizedBox.shrink();

    void open(String route, [Object? args]) =>
        Navigator.of(context).pushNamed(route, arguments: args);
    final actions = <String, VoidCallback>{
      'shop': () => open(Routes.settings, 'shop'),
      'products': () => open(Routes.products),
      'printer': () => open(Routes.settings, 'hardware'),
      'sale': () => open(Routes.pos),
      if (PosProductBoundary.legacyShopsEnabled)
        'online': () => open(Routes.settings, 'account'),
    };

    return Card(
      margin: const EdgeInsets.only(bottom: 24),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.rocket_launch, color: cs.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    t.tr('setupTitle'),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Text(
                  t
                      .tr('setupProgress')
                      .replaceAll('{done}', '$done')
                      .replaceAll('{total}', '${steps.length}'),
                ),
                IconButton(
                  tooltip: t.tr('setupHide'),
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () async {
                    await ref
                        .read(preferencesServiceProvider)
                        .setString(_kDismissed, 'true');
                    if (mounted) setState(() => _dismissed = true);
                  },
                ),
              ],
            ),
            LinearProgressIndicator(
              value: done / steps.length,
              minHeight: 6,
              borderRadius: BorderRadius.circular(3),
            ),
            const SizedBox(height: 8),
            for (final step in steps) ...[
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  step.done ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: step.done ? CaveStatus.success : cs.outline,
                ),
                title: Text(
                  t
                      .tr('setupStep_${step.id}')
                      .replaceAll(
                        '{count}',
                        '${DesktopSetupStep.targetProducts}',
                      ),
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    decoration: step.done ? TextDecoration.lineThrough : null,
                  ),
                ),
                subtitle:
                    step.done
                        ? null
                        : Text(
                          t
                              .tr('setupStep_${step.id}Body')
                              .replaceAll(
                                '{count}',
                                '${DesktopSetupStep.targetProducts}',
                              ),
                        ),
                trailing:
                    !step.done && actions[step.id] != null
                        ? OutlinedButton(
                          onPressed: actions[step.id],
                          child: Text(t.tr('setupStep_${step.id}Action')),
                        )
                        : null,
              ),
              if (step.id == 'type' && !step.done)
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: 40,
                    bottom: 8,
                  ),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final type in const [
                        'restaurant',
                        'cafe',
                        'bakery',
                        'other',
                      ])
                        ActionChip(
                          label: Text(t.tr('businessType_$type')),
                          onPressed:
                              _applying ? null : () => _pickType(type, t),
                        ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
