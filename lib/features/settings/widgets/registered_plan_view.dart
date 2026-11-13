import 'package:flutter/material.dart';

import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/constants/feature_catalog.dart' as catalog;
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/addon.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Plans and add-ons are chosen, paid and renewed on the web (where the Cave
/// account lives); this app shows what is registered and refreshes it. Set to
/// false to bring the in-app plan dialog and add-on shop back.
bool planRegistrationOnWeb = true;

String _fill(String text, Map<String, Object?> params) {
  params.forEach((k, v) => text = text.replaceAll('{$k}', '${v ?? ''}'));
  return text;
}

String _ymd(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// How long ago, in words ("2 minutes ago").
String _ago(AppLocalizations t, DateTime when) {
  final diff = DateTime.now().difference(when);
  if (diff.inMinutes < 1) return t.tr('syncAgoJustNow');
  if (diff.inMinutes < 60) {
    return t.tr('syncAgoMinutes').replaceAll('{n}', '${diff.inMinutes}');
  }
  if (diff.inHours < 24) {
    return t.tr('syncAgoHours').replaceAll('{n}', '${diff.inHours}');
  }
  return t.tr('syncAgoDays').replaceAll('{n}', '${diff.inDays}');
}

/// The shop's registered plan: what it is, how long it lasts, everything it
/// includes (with pictures), the add-ons added on top, and its limits. The
/// Refresh button asks the cloud again for the plan and the add-ons.
class RegisteredPlanView extends StatelessWidget {
  const RegisteredPlanView({
    super.key,
    required this.sub,
    required this.plan,
    required this.catalogById,
    required this.refreshing,
    required this.lastChecked,
    required this.onRefresh,
    this.onManage,
    this.licenseUntil,
  });

  final ShopSubscription sub;

  /// The plan as the cloud lists it (null when it is not listed any more).
  final ShopPlanOption? plan;
  final Map<String, AddonOption> catalogById;
  final bool refreshing;
  final DateTime? lastChecked;
  final VoidCallback onRefresh;

  /// Opens the web page to change the plan or the add-ons.
  final VoidCallback? onManage;

  /// Until when the licence saved on this computer is valid.
  final DateTime? licenseUntil;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final lang = t.locale.languageCode;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final p = plan;
    final planName =
        p == null
            ? sub.planName
            : (lang == 'ar' && (p.nameAr ?? '').isNotEmpty
                ? p.nameAr!
                : p.name);
    final end = sub.endDate;
    final daysLeft =
        end == null
            ? null
            : DateTime(end.year, end.month, end.day)
                .difference(
                  DateTime.now().copyWith(
                    hour: 0,
                    minute: 0,
                    second: 0,
                    millisecond: 0,
                    microsecond: 0,
                  ),
                )
                .inDays;
    final soon = sub.isActive && daysLeft != null && daysLeft <= 7;
    final validity =
        end == null
            ? null
            : !sub.isActive
            ? _fill(t.tr('planEndedOn'), {'date': _ymd(end)})
            : daysLeft != null && daysLeft <= 0
            ? _fill(t.tr('planValidToday'), {'date': _ymd(end)})
            : _fill(t.tr('planValidDays'), {
              'date': _ymd(end),
              'days': daysLeft,
            });

    final cycle = p?.billingCycle == 'yearly' ? 'yearly' : 'monthly';
    final price =
        p == null || p.isFree
            ? null
            : _fill(t.tr('planPrice'), {
              'price': formatMoney(p.price, null, code: p.currency),
              'cycle': t.tr(
                cycle == 'yearly' ? 'planCycleYearly' : 'planCycleMonthly',
              ),
            });

    // What the plan includes, from the add-ons it is made of.
    final included =
        p == null
            ? const <IncludedLine>[]
            : includedLines(p.includedAddons, catalogById);
    final groups = groupIncluded(included);
    final labels = catalog.planAllowanceLabels(
      p == null || p.allowancePlan.isEmpty
          ? {
            'price': p?.price ?? 0,
            'isTrial': p?.isTrial ?? false,
            'features': sub.features,
          }
          : p.allowancePlan,
      lang,
    );
    final rows = limitRowsOf(
      labels,
      storageBytes:
          ((p?.allowancePlan['cloudLimits'] as Map?)?['storageBytes']) as num?,
    );
    final extras = sub.addons;

    Widget heading(String text, {String? sub}) => Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (sub != null) Text(sub, style: theme.textTheme.bodySmall),
        ],
      ),
    );

    return Column(
      key: const Key('registered-plan'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── The plan ──
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if ((p?.imageUrl ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 16),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.network(
                    p!.imageUrl!,
                    width: 128,
                    height: 86,
                    fit: BoxFit.cover,
                    excludeFromSemantics: true,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        planName,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      CaveBadge(
                        t.tr(sub.isActive ? 'subActive' : 'subInactive'),
                        kind:
                            sub.isActive
                                ? CaveToneKind.success
                                : CaveToneKind.error,
                      ),
                    ],
                  ),
                  if (validity != null) ...[
                    const SizedBox(height: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          soon
                              ? Icons.schedule
                              : Icons.event_available_outlined,
                          size: 16,
                          color:
                              soon
                                  ? CaveTone.warning(theme.brightness).fg
                                  : cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            validity,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color:
                                  soon
                                      ? CaveTone.warning(theme.brightness).fg
                                      : null,
                              fontWeight: soon ? FontWeight.w600 : null,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (price != null)
                    Text(
                      price,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  if (licenseUntil != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        _fill(t.tr('planLicenseUntil'), {
                          'date': _ymd(licenseUntil!),
                        }),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        // ── Refresh ──
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonalIcon(
              key: const Key('refresh-plan'),
              onPressed: refreshing ? null : onRefresh,
              icon:
                  refreshing
                      ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                      : const Icon(Icons.refresh),
              label: Text(t.tr(refreshing ? 'planRefreshing' : 'planRefresh')),
            ),
            Text(
              lastChecked == null
                  ? t.tr('planNeverChecked')
                  : _fill(t.tr('planLastChecked'), {
                    'time': _ago(t, lastChecked!),
                  }),
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ),

        // ── What the plan includes ──
        if (groups.isNotEmpty) ...[
          heading(
            t.tr('planIncludedHere'),
            sub: _fill(t.tr('planIncludedCount'), {'count': included.length}),
          ),
          for (final group in groups) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 6),
              child: Text(
                t
                    .tr(
                      'addonsCat${group.category[0].toUpperCase()}${group.category.substring(1)}',
                    )
                    .toUpperCase(),
                style: theme.textTheme.labelSmall,
              ),
            ),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final line in group.lines)
                  _AddonCard(
                    key: Key('included-${line.addon.id}'),
                    addon: line.addon,
                    lang: lang,
                    footer:
                        !line.addon.isFeature && line.addon.allowanceKey != null
                            ? _fill(t.tr('planDetailsGives'), {
                              'count': allowanceShown(
                                line.addon.allowanceKey!,
                                line.addon.allowanceAmount * line.units,
                              ),
                              'what': line.addon.unit(
                                lang,
                                allowanceName(line.addon.allowanceKey!, lang),
                              ),
                            })
                            : null,
                  ),
              ],
            ),
          ],
        ] else if (sub.features.isNotEmpty) ...[
          // A plan that is not listed any more: what its features are.
          heading(t.tr('planIncludedHere')),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final f in sub.features)
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(catalog.featureLabel(f, lang)),
                ),
            ],
          ),
        ],

        // ── Add-ons added on top ──
        heading(t.tr('planExtraAddons')),
        if (extras.isEmpty)
          Text(t.tr('planExtraNone'), style: theme.textTheme.bodySmall)
        else
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final r in extras)
                _ExtraAddonCard(
                  key: Key('running-${r.addonId}'),
                  running: r,
                  addon: catalogById[r.addonId],
                  lang: lang,
                  t: t,
                ),
            ],
          ),

        // ── Limits ──
        if (rows.isNotEmpty) ...[
          heading(t.tr('planRoomHere')),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(child: Text(r.label)),
                  Text(
                    r.value,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
        ],

        // ── Manage on the web ──
        if (onManage != null) ...[
          const SizedBox(height: 20),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              key: const Key('manage-plan-web'),
              onPressed: onManage,
              icon: const Icon(Icons.open_in_browser),
              label: Text(t.tr('planManageWeb')),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            t.tr('planWebOnlyNote'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// An add-on with its picture and name (and what it gives).
class _AddonCard extends StatelessWidget {
  const _AddonCard({
    super.key,
    required this.addon,
    required this.lang,
    this.footer,
  });
  final AddonOption addon;
  final String lang;
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: 176,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if ((addon.imageUrl ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.network(
                  addon.imageUrl!,
                  height: 72,
                  width: double.infinity,
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Icon(
                Icons.extension_outlined,
                color: theme.colorScheme.primary,
              ),
            ),
          Text(
            addon.title(lang),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          if (footer != null)
            Text(
              footer!,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
        ],
      ),
    );
  }
}

/// An add-on bought on top of the plan: how many and until when.
class _ExtraAddonCard extends StatelessWidget {
  const _ExtraAddonCard({
    super.key,
    required this.running,
    required this.addon,
    required this.lang,
    required this.t,
  });

  final RunningAddon running;
  final AddonOption? addon;
  final String lang;
  final AppLocalizations t;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ends = running.endDate;
    final ending =
        ends != null &&
        ends.isBefore(DateTime.now().add(const Duration(days: 7)));
    final a = addon;
    return Container(
      width: 220,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (a != null && (a.imageUrl ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.network(
                  a.imageUrl!,
                  width: 48,
                  height: 48,
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  a == null ? running.addonId : a.title(lang),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (a != null && !a.isFeature)
                  Text(
                    _fill(t.tr('addonsUnits'), {
                      'count': running.units,
                      'unit': a.unit(lang, t.tr('addonsUnitDefault')),
                    }),
                    style: theme.textTheme.bodySmall,
                  ),
                if (ends != null) ...[
                  const SizedBox(height: 6),
                  CaveBadge(
                    _fill(
                      t.tr(ending ? 'addonsExpiresSoon' : 'addonsExpires'),
                      {'date': _ymd(ends)},
                    ),
                    kind: ending ? CaveToneKind.warning : CaveToneKind.neutral,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
