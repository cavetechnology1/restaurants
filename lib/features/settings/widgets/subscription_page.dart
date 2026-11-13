import 'discount_plan_notice.dart';
import 'package:cave_restaurants/core/constants/feature_catalog.dart' as catalog;
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:printing/printing.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/discount_code.dart';
import 'package:cave_restaurants/core/models/referral.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/subscription_invoice.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'addons_section.dart';
import 'registered_plan_view.dart';
import 'package:cave_restaurants/core/models/addon.dart';
import 'cloud_sync_page.dart';
import 'payment_help_card.dart';
import 'settings_shared.dart';
import 'package:cave_restaurants/features/shared/cloud_error.dart';
import 'package:cave_restaurants/features/shared/skeleton.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Settings > Subscription: the shop's one subscription. Everything paid
/// is a feature of it - this app (DESKTOP_POS), sync (DESKTOP_SYNC), the
/// online store - the same subscription and payments mobile and web show.
/// Needs the internet; offline it shows what the saved license allows.
class SubscriptionPage extends ConsumerWidget {
  const SubscriptionPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final email = ref.watch(cloudSyncLinkedEmailProvider).valueOrNull;
    final shopId = ref.watch(cloudSyncLinkedShopIdProvider).valueOrNull;
    final online = ref.watch(isOnlineProvider).valueOrNull ?? true;
    final signedIn = email != null && email.isNotEmpty;
    final linked = shopId != null && shopId.isNotEmpty;

    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _LicenseSummary(),
              const SizedBox(height: 16),
              if (!signedIn)
                const SignInFirstCard()
              else if (!linked)
                _Pointer(
                  text: t.tr('subChooseShopFirst'),
                  button: t.tr('accountOpenShop'),
                  page: 'shop',
                )
              else if (!online)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(t.tr('subNeedsInternet')),
                  ),
                )
              else ...[
                _ShopPlanSection(shopId: shopId),
                const SizedBox(height: 16),
                _PaymentHistorySection(shopId: shopId),
                const SizedBox(height: 16),
                _InviteSection(shopId: shopId),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Pointer extends StatelessWidget {
  const _Pointer({
    required this.text,
    required this.button,
    required this.page,
  });
  final String text;
  final String button;
  final String page;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text),
          const SizedBox(height: 12),
          FilledButton(
            onPressed:
                () => Navigator.of(
                  context,
                ).pushReplacementNamed(Routes.settings, arguments: page),
            child: Text(button),
          ),
        ],
      ),
    ),
  );
}

/// What this computer is allowed right now, from the saved, signed license
/// - works fully offline.
class _LicenseSummary extends ConsumerWidget {
  const _LicenseSummary();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final status = ref.watch(licenseStatusProvider).valueOrNull;
    final license =
        status != null && !status.softLocked ? status.license : null;
    final capacity = ref.watch(localCapacityProvider).valueOrNull;
    final cs = Theme.of(context).colorScheme;
    String limit(String key) {
      final v =
          (capacity ?? license?.limits ?? LicenseService.freeTierLimits)[key];
      return v == null || v == 0 || v == -1 ? t.tr('subUnlimited') : '$v';
    }

    final syncIncluded =
        license != null &&
        (license.hasFeature('DESKTOP_SYNC') ||
            (license.entitlementVersion < 2 && license.hasFeature('POS')));

    return Card(
      color: cs.primaryContainer.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              license == null
                  ? t.tr('subLocalCatalog')
                  : t
                      .tr('subLicenseLine')
                      .replaceAll('{plan}', license.planName)
                      .replaceAll('{date}', formatDate(license.expiresAt)),
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              license == null
                  ? t
                      .tr('subLocalCatalogBody')
                      .replaceAll('{employees}', limit('cashiers'))
                  : '${t.tr('products')}: ${limit('products')}   •   '
                      '${t.tr('customers')}: ${limit('customers')}   •   '
                      '${t.tr('cloudSync')}: ${t.tr(syncIncluded ? 'subIncluded' : 'subNotIncluded')}',
            ),
          ],
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.icon,
    required this.title,
    required this.child,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (trailing != null) trailing!,
              ],
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

String featureLabel(AppLocalizations t, String key) {
  return catalog.featureLabel(key, t.locale.languageCode);
}

/// Turns a failed call into words the owner can act on.
String subscriptionError(AppLocalizations t, Object e) => cloudErrorText(t, e);

void _snack(BuildContext context, String text, {bool error = false}) {
  CaveToast.show(context, text, success: !(error));
}

String _planTitle(BuildContext context, ShopPlanOption p) {
  final isAr = Localizations.localeOf(context).languageCode == 'ar';
  return isAr && (p.nameAr?.isNotEmpty ?? false) ? p.nameAr! : p.name;
}

/// The add-on catalog by id (for pictures and names); empty when it cannot be read.
final _addonCatalogProvider = FutureProvider<Map<String, AddonOption>>((
  ref,
) async {
  final list = await ref
      .read(addonsApiProvider)
      .catalog()
      .catchError((_) => <AddonOption>[]);
  return {for (final a in list) a.id: a};
});

/// Where plans and add-ons are chosen, paid and renewed.
Future<void> _openPlanOnWeb(
  BuildContext context,
  String shopId, {
  String page = 'subscription',
}) async {
  final t = AppLocalizations.of(context);
  try {
    final opened = await launchUrl(
      Uri.https('disabled.invalid', '/s/$shopId/$page'),
      mode: LaunchMode.externalApplication,
    );
    if (!opened) throw StateError('browser');
  } catch (_) {
    if (context.mounted) CaveToast.show(context, t.tr('browserOpenFailed'));
  }
}

/// The shop's plans by id, for naming payments and invoices.
final _shopPlansProvider = FutureProvider.family<List<ShopPlanOption>, String>(
  (ref, shopId) => ref.read(cloudSyncServiceProvider).fetchShopPlans(shopId),
);

/// The shop's plan: status, what it includes, a pending request (which
/// blocks paying another way until it's confirmed or cancelled), and
/// choosing, renewing or changing the plan from inside the app.
class _ShopPlanSection extends ConsumerStatefulWidget {
  const _ShopPlanSection({required this.shopId});
  final String shopId;

  @override
  ConsumerState<_ShopPlanSection> createState() => _ShopPlanSectionState();
}

class _ShopPlanSectionState extends ConsumerState<_ShopPlanSection> {
  late Future<ShopSubscription?> _future = _load();
  bool _busy = false;
  bool _refreshing = false;
  DateTime? _lastChecked;

  Future<ShopSubscription?> _load() =>
      ref.read(cloudSyncServiceProvider).fetchShopSubscription(widget.shopId);

  Future<void> _refresh() async {
    final t = AppLocalizations.of(context);
    setState(() {
      _future = _load();
      _refreshing = true;
    });
    var ok = true;
    try {
      await ref.read(cloudSyncServiceProvider).refreshShopLicense();
      await _future;
    } catch (_) {
      ok = false;
    }
    ref.invalidate(posLicenseProvider);
    ref.invalidate(licenseStatusProvider);
    ref.invalidate(cloudSyncPosSyncEnabledProvider);
    ref.invalidate(cloudSyncEnabledProvider);
    ref.invalidate(shopPaymentsProvider);
    ref.invalidate(_shopPlansProvider(widget.shopId));
    ref.invalidate(_addonCatalogProvider);
    if (!mounted) return;
    setState(() {
      _refreshing = false;
      if (ok) _lastChecked = DateTime.now();
    });
    _snack(
      context,
      t.tr(ok ? 'planRefreshed' : 'planRefreshFailed'),
      error: !ok,
    );
  }

  Future<void> _cancel(ShopPayment p) async {
    final t = AppLocalizations.of(context);
    final ok = await confirmCancelRequest(context);
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(cloudSyncServiceProvider).cancelPendingPayment(p.id);
      if (mounted) _snack(context, t.tr('subRequestCancelled'));
    } catch (e) {
      if (mounted) _snack(context, subscriptionError(t, e), error: true);
    }
    if (mounted) setState(() => _busy = false);
    ref.invalidate(shopPaymentsProvider);
  }

  Future<void> _checkWhish(ShopPayment p) async {
    final t = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final status = await ref
          .read(cloudSyncServiceProvider)
          .verifyShopPlanPayment(p.externalId!);
      if (!mounted) return;
      if (status == 'paid') {
        _snack(context, t.tr('subPaidActivated'));
        await _refresh();
      } else if (status == 'pending') {
        _snack(context, t.tr('subStillPending'));
      } else {
        _snack(context, t.tr('subPaymentFailed'), error: true);
        ref.invalidate(shopPaymentsProvider);
      }
    } catch (e) {
      if (mounted) _snack(context, subscriptionError(t, e), error: true);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final payments = ref.watch(shopPaymentsProvider).valueOrNull ?? const [];
    final pending = payments.where((p) => p.status == 'pending').toList();
    final pendingCash = pending.where((p) => p.method == 'cash').firstOrNull;
    final pendingWhish =
        pending
            .where((p) => p.method == 'whish' && p.externalId != null)
            .firstOrNull;

    return _Section(
      icon: Icons.workspace_premium_outlined,
      title: t.tr('planRegisteredTitle'),
      child: FutureBuilder<ShopSubscription?>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const SkeletonLines(lines: 3);
          }
          if (snap.hasError) {
            return _ErrorRetry(
              message: subscriptionError(t, snap.error!),
              onRetry: _refresh,
            );
          }
          final sub = snap.data;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (sub == null)
                Text(t.tr('subNoPlan'))
              else ...[
                Builder(
                  builder: (context) {
                    final plans =
                        ref
                            .watch(_shopPlansProvider(widget.shopId))
                            .valueOrNull ??
                        const <ShopPlanOption>[];
                    final plan =
                        plans.where((p) => p.id == sub.planId).firstOrNull;
                    final byId =
                        ref.watch(_addonCatalogProvider).valueOrNull ??
                        const <String, AddonOption>{};
                    final status = ref.watch(licenseStatusProvider).valueOrNull;
                    return RegisteredPlanView(
                      sub: sub,
                      plan: plan,
                      catalogById: byId,
                      refreshing: _refreshing,
                      lastChecked: _lastChecked,
                      onRefresh: _refresh,
                      licenseUntil:
                          status != null && !status.softLocked
                              ? status.license?.expiresAt
                              : null,
                      onManage:
                          planRegistrationOnWeb
                              ? () => _openPlanOnWeb(context, widget.shopId)
                              : null,
                    );
                  },
                ),
                // The in-app add-on shop, only while plans are registered here.
                if (!planRegistrationOnWeb && sub.isActive)
                  AddonsSection(
                    shopId: widget.shopId,
                    sub: sub,
                    onChanged: _refresh,
                  ),
              ],
              if (pendingCash != null) ...[
                const SizedBox(height: 12),
                _PendingBanner(
                  text: t
                      .tr('subPendingCashBody')
                      .replaceAll(
                        '{amount}',
                        formatMoney(
                          pendingCash.amount,
                          null,
                          code: pendingCash.currency,
                        ),
                      ),
                  actions: [
                    OutlinedButton(
                      onPressed: _busy ? null : () => _cancel(pendingCash),
                      child: Text(t.tr('subCancelRequest')),
                    ),
                  ],
                ),
              ] else if (pendingWhish != null) ...[
                const SizedBox(height: 12),
                _PendingBanner(
                  text: t.tr('subPendingWhishBody'),
                  actions: [
                    FilledButton.tonal(
                      onPressed: _busy ? null : () => _checkWhish(pendingWhish),
                      child: Text(t.tr('subCheckNow')),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _cancel(pendingWhish),
                      child: Text(t.tr('subCancelRequest')),
                    ),
                  ],
                ),
              ],
              _OffersList(
                shopId: widget.shopId,
                onUse:
                    planRegistrationOnWeb
                        ? (_) => _openPlanOnWeb(context, widget.shopId)
                        : pendingCash != null || _busy
                        ? null
                        : (code) async {
                          final done = await showDialog<bool>(
                            context: context,
                            builder:
                                (_) => _PlanDialog(
                                  shopId: widget.shopId,
                                  current: sub,
                                  initialCode: code,
                                ),
                          );
                          if (done == true && mounted) await _refresh();
                        },
              ),
              if (planRegistrationOnWeb && sub == null) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: const Key('manage-plan-web'),
                  icon: const Icon(Icons.open_in_browser),
                  label: Text(t.tr('planManageWeb')),
                  onPressed: () => _openPlanOnWeb(context, widget.shopId),
                ),
                const SizedBox(height: 8),
                Text(
                  t.tr('planWebOnlyNote'),
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ],
              if (!planRegistrationOnWeb) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  icon: const Icon(Icons.workspace_premium),
                  label: Text(
                    t.tr(sub == null ? 'subChoosePlan' : 'subRenewOrChange'),
                  ),
                  // A cash payment waiting for Cave blocks paying another
                  // way (same rule as the web and mobile app).
                  onPressed:
                      pendingCash != null || _busy
                          ? null
                          : () async {
                            final done = await showDialog<bool>(
                              context: context,
                              builder:
                                  (_) => _PlanDialog(
                                    shopId: widget.shopId,
                                    current: sub,
                                  ),
                            );
                            if (done == true && mounted) await _refresh();
                          },
                ),
              ],
              if (pendingCash != null && !planRegistrationOnWeb)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    t.tr('subPendingBlocks'),
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

Future<bool> confirmCancelRequest(BuildContext context) async {
  final t = AppLocalizations.of(context);
  return await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(t.tr('subCancelRequest')),
              content: Text(t.tr('subCancelRequestBody')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t.tr('subKeepRequest')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(t.tr('subCancelRequest')),
                ),
              ],
            ),
      ) ??
      false;
}

class _PendingBanner extends StatelessWidget {
  const _PendingBanner({required this.text, required this.actions});
  final String text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final color = CaveStatus.warning;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.hourglass_top, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
          const SizedBox(width: 8),
          Wrap(spacing: 8, children: actions),
        ],
      ),
    );
  }
}

class _ErrorRetry extends StatelessWidget {
  const _ErrorRetry({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Row(
      children: [
        Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
        const SizedBox(width: 8),
        Expanded(child: Text(message)),
        TextButton(onPressed: onRetry, child: Text(t.tr('retry'))),
      ],
    );
  }
}

String formatDate(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Pick a plan and how to pay: a free plan or trial is activated right
/// away; a paid plan is paid with Whish in the browser (this dialog waits
/// for the confirmation) or requested as cash for Cave to confirm. A
/// discount code applies to paid plans.
class _PlanDialog extends ConsumerStatefulWidget {
  const _PlanDialog({required this.shopId, this.current, this.initialCode});
  final String shopId;
  final ShopSubscription? current;

  /// A personal offer the owner chose to use: filled in and applied.
  final String? initialCode;

  @override
  ConsumerState<_PlanDialog> createState() => _PlanDialogState();
}

class _PlanDialogState extends ConsumerState<_PlanDialog> {
  late final Future<List<ShopPlanOption>> _plans = ref
      .read(cloudSyncServiceProvider)
      .fetchShopPlans(widget.shopId);
  final _codeCtrl = TextEditingController();
  ShopPlanOption? _selected;
  DiscountCode? _discount;
  bool _planMismatch = false;
  String? _activationRequestId;
  String? _activationKey;
  String _method = 'whish';
  bool _busy = false;
  String? _externalId;
  Map<String, AddonOption> _catalog = {};
  String? _error;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    // The add-on catalog, to list what each plan is made of (the picker works without it).
    ref
        .read(addonsApiProvider)
        .catalog()
        .then((list) {
          if (mounted) {
            setState(() => _catalog = {for (final a in list) a.id: a});
          }
        })
        .catchError((_) {});
    final code = widget.initialCode;
    if (code != null && code.isNotEmpty) {
      _codeCtrl.text = code;
      WidgetsBinding.instance.addPostFrameCallback((_) => _applyCode());
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _applyCode() async {
    final t = AppLocalizations.of(context);
    final code = _codeCtrl.text.trim();
    if (code.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await ref
          .read(cloudSyncServiceProvider)
          .fetchGlobalDiscountCode(code);
      if (!mounted) return;
      setState(() {
        final reason = r.code?.invalidReason(
          forShop: widget.shopId,
          planId: _selected?.id,
          checkPlan: true,
        );
        _planMismatch = reason == 'otherPlan';
        if (r.code != null && reason == null) {
          _discount = r.code;
        } else {
          _discount = null;
          _error =
              r.error != null
                  ? cloudErrorText(t, r.error)
                  : reason == 'otherPlan'
                  ? null
                  : t.tr(DiscountCode.reasonKey(reason));
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = subscriptionError(t, e));
    }
    if (mounted) setState(() => _busy = false);
  }

  void _selectPlan(ShopPlanOption plan) {
    final recheckOffer = _planMismatch && _codeCtrl.text.trim().isNotEmpty;
    setState(() {
      _selected = plan;
      _error = null;
      _planMismatch = false;
      if (_discount != null && !_discount!.appliesToPlan(plan.id)) {
        _discount = null;
        _planMismatch = true;
      }
    });
    if (recheckOffer) _applyCode();
  }

  BillingQuote? get _quote =>
      _selected == null
          ? null
          : BillingQuote.from(
            amount: _selected!.price,
            currency: _selected!.currency,
            discount: _discount,
            planId: _selected!.id,
          );
  double get _discountAmount => _quote?.discountAmount ?? 0;
  bool get _noPaymentRequired => _quote?.total == 0;

  Future<void> _confirm() async {
    if (_busy) return;
    final plan = _selected;
    if (plan == null) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    final service = ref.read(cloudSyncServiceProvider);
    try {
      if (plan.isFree || _noPaymentRequired) {
        final key = '${plan.id}:${_discount?.id ?? ''}';
        if (_activationKey != key) {
          _activationKey = key;
          _activationRequestId =
              'activate_${DateTime.now().microsecondsSinceEpoch}';
        }
        await service.activateFreePlan(
          shopId: widget.shopId,
          planId: plan.id,
          discountCodeId: _discountAmount > 0 ? _discount?.id : null,
          requestId: _activationRequestId,
          quote: _quote,
        );
        if (!mounted) return;
        Navigator.of(context).pop(true);
        _snack(
          context,
          t.tr(
            plan.isTrial ? 'subTrialActivated' : 'subActivatedWithoutPayment',
          ),
        );
        return;
      }
      final description = t
          .tr('subPaymentDescription')
          .replaceAll('{plan}', _planTitle(context, plan));
      if (_method == 'cash') {
        await service.requestCashPayment(
          shopId: widget.shopId,
          plan: plan,
          discount: _discountAmount > 0 ? _discount : null,
          description: description,
        );
        if (!mounted) return;
        Navigator.of(context).pop(true);
        _snack(context, t.tr('subCashRequested'));
        return;
      }
      final payment = await service.createShopPlanPayment(
        shopId: widget.shopId,
        planId: plan.id,
        description: description,
        quote: _quote,
        discountCodeId: _discountAmount > 0 ? _discount?.id : null,
      );
      if (payment.status == 'paid') {
        if (!mounted) return;
        Navigator.of(context).pop(true);
        return;
      }
      final opened = await launchUrl(
        Uri.parse(payment.collectUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!mounted) return;
      if (!opened) {
        setState(() => _error = t.tr('subBrowserFailed'));
      }
      setState(() => _externalId = payment.externalId);
      // Whish is an external browser page with no callback into this app;
      // the server activates the plan on its own. Check every 5s for up to
      // 5 minutes, and offer a manual check as well.
      var attempts = 0;
      _poll = Timer.periodic(const Duration(seconds: 5), (timer) async {
        attempts++;
        final done = await _check(silent: true);
        if (done || attempts >= 60) timer.cancel();
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          if (e.toString().contains('DISCOUNT_PLAN_MISMATCH') ||
              e.toString().contains(
                'discount code is for selected subscription plans',
              )) {
            _discount = null;
            _planMismatch = true;
            _error = null;
          } else {
            _error = subscriptionError(t, e);
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Returns true once the payment is settled (paid or failed).
  Future<bool> _check({bool silent = false}) async {
    final id = _externalId;
    if (id == null) return false;
    final t = AppLocalizations.of(context);
    try {
      final status = await ref
          .read(cloudSyncServiceProvider)
          .verifyShopPlanPayment(id);
      if (!mounted) return true;
      if (status == 'paid') {
        _poll?.cancel();
        Navigator.of(context).pop(true);
        _snack(context, t.tr('subPaidActivated'));
        return true;
      }
      if (status != 'pending') {
        setState(() => _error = t.tr('subPaymentFailed'));
        return true;
      }
      if (!silent) setState(() => _error = t.tr('subStillPending'));
    } catch (e) {
      if (!silent && mounted) setState(() => _error = subscriptionError(t, e));
    }
    return false;
  }

  String _changeNote(AppLocalizations t, ShopPlanOption plan) {
    final current = widget.current;
    if (current == null || !current.isActive) return '';
    return t.tr(current.planId == plan.id ? 'subRenewNote' : 'subSwitchNote');
  }

  Widget _planTile(
    AppLocalizations t,
    ShopPlanOption p,
    List<ShopPlanOption> plans,
  ) {
    final savings = YearlySavings.of(p, plans);
    final price =
        p.isFree
            ? t.tr(p.isTrial ? 'subFreeTrial' : 'subFree')
            : '${formatMoney(p.price, null, code: p.currency)} / '
                '${t.tr(p.billingCycle == 'yearly' ? 'subPerYear' : 'subPerMonth')}';
    final tile = RadioListTile<String>(
      value: p.id,
      contentPadding: EdgeInsets.zero,
      title: Row(
        children: [
          Flexible(child: Text(_planTitle(context, p))),
          if (widget.current?.planId == p.id) ...[
            const SizedBox(width: 8),
            SettingsStatusChip(
              label: t.tr('subCurrentPlan'),
              icon: Icons.check,
            ),
          ],
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (p.imageUrl != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                // The photos are 3:2; the till window is wide, so crop to a banner around the subject.
                child: Image.network(
                  p.imageUrl!,
                  key: Key('plan-art-${p.id}'),
                  height: 150,
                  width: double.infinity,
                  fit: BoxFit.cover,
                  alignment: const Alignment(0, -0.3),
                  excludeFromSemantics: true,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          if (p.regularPrice != null && !p.isFree)
            Text(
              formatMoney(p.regularPrice!, null, code: p.currency),
              key: const Key('plan-regular-price'),
              style: TextStyle(
                decoration: TextDecoration.lineThrough,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          Text(price, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (p.regularPrice != null && !p.isFree)
            Text(
              t
                  .tr('planDiscountPercent')
                  .replaceAll(
                    '{percent}',
                    '${(((p.regularPrice! - p.price) / p.regularPrice!) * 100).round()}',
                  ),
              style: TextStyle(
                color: CaveStatus.success,
                fontWeight: FontWeight.w600,
              ),
            ),
          if (savings != null)
            Text(
              '${t.tr('planSavePercent').replaceAll('{percent}', '${savings.percent}')}'
              ' · '
              '${t.tr('planPerMonth').replaceAll('{amount}', formatMoney(savings.perMonth, null, code: p.currency))}',
              style: TextStyle(
                color: CaveStatus.success,
                fontWeight: FontWeight.w600,
              ),
            ),
          ...(() {
            // A few lines only; everything else is behind "See everything".
            final bullets = planBulletLines(
              p.featureDescriptions,
              p.featureDescriptionsAr,
              Localizations.localeOf(context).languageCode,
              fallback: [for (final f in p.features) featureLabel(t, f)],
            );
            return [
              if (bullets.caption != null)
                Text(
                  bullets.caption!,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              for (final line in bullets.items)
                Text('• $line', style: Theme.of(context).textTheme.bodySmall),
            ];
          })(),
          const SizedBox(height: 4),
          // The shop has one plan for everything; say plainly whether this
          // one unlocks this app, so nobody pays and stays on the free tier.
          p.features.contains('DESKTOP_POS')
              ? SettingsStatusChip(
                label: t.tr('subIncludesDesktop'),
                icon: Icons.desktop_windows_outlined,
              )
              : SettingsStatusChip(
                label: t.tr('subNoDesktop'),
                icon: Icons.info_outline,
                positive: false,
              ),
        ],
      ),
    );
    // The included add-ons sit under the tile, not inside it: a radio tile cannot hold another control.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tile,
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 40),
          child: _seeEverything(t, p),
        ),
      ],
    );
  }

  String _fill(AppLocalizations t, String key, Map<String, Object?> values) {
    var text = t.tr(key);
    values.forEach((k, v) => text = text.replaceAll('{$k}', '$v'));
    return text;
  }

  /// The button that opens everything in a plan: the add-on grid and its limits.
  Widget _seeEverything(AppLocalizations t, ShopPlanOption p) {
    final name =
        Localizations.localeOf(context).languageCode == 'ar' &&
                (p.nameAr ?? '').isNotEmpty
            ? p.nameAr!
            : p.name;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton(
        key: Key('see-everything-${p.id}'),
        onPressed: () => _showDetails(t, p),
        child: Text(_fill(t, 'planSeeEverything', {'name': name})),
      ),
    );
  }

  Future<void> _showDetails(AppLocalizations t, ShopPlanOption p) async {
    final lang = t.locale.languageCode;
    final cycle = p.billingCycle == 'yearly' ? 'yearly' : 'monthly';
    final lines = includedLines(p.includedAddons, _catalog);
    final groups = groupIncluded(lines);
    final worth = includedWorth(p.includedAddons, _catalog, p.billingCycle);
    final rows = limitRowsOf(
      catalog.planAllowanceLabels(
        p.allowancePlan.isEmpty
            ? {'price': p.price, 'isTrial': p.isTrial, 'features': p.features}
            : p.allowancePlan,
        lang,
      ),
      storageBytes:
          ((p.allowancePlan['cloudLimits'] as Map?)?['storageBytes']) as num?,
    );
    final theme = Theme.of(context);
    final choose = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(
              lang == 'ar' && (p.nameAr ?? '').isNotEmpty ? p.nameAr! : p.name,
            ),
            content: SizedBox(
              width: 640,
              child: SingleChildScrollView(
                key: const Key('plan-details'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (groups.isNotEmpty) ...[
                      Text(
                        t.tr('planDetailsIncluded'),
                        style: theme.textTheme.titleMedium,
                      ),
                      Text(
                        _fill(t, 'planIncludedCount', {'count': lines.length}),
                        style: theme.textTheme.bodySmall,
                      ),
                      for (final group in groups) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 12, bottom: 6),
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
                              Container(
                                key: Key('included-${p.id}-${line.addon.id}'),
                                width: 190,
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: theme.colorScheme.outlineVariant,
                                  ),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if ((line.addon.imageUrl ?? '').isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 8,
                                        ),
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                          child: Image.network(
                                            line.addon.imageUrl!,
                                            height: 80,
                                            width: double.infinity,
                                            fit: BoxFit.contain,
                                            excludeFromSemantics: true,
                                            errorBuilder:
                                                (_, __, ___) =>
                                                    const SizedBox.shrink(),
                                          ),
                                        ),
                                      ),
                                    Text(
                                      line.addon.title(lang),
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    if (!line.addon.isFeature &&
                                        line.addon.allowanceKey != null)
                                      Text(
                                        _fill(t, 'planDetailsGives', {
                                          'count': allowanceShown(
                                            line.addon.allowanceKey!,
                                            line.addon.allowanceAmount *
                                                line.units,
                                          ),
                                          'what': line.addon.unit(
                                            lang,
                                            allowanceName(
                                              line.addon.allowanceKey!,
                                              lang,
                                            ),
                                          ),
                                        }),
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: theme.colorScheme.primary,
                                            ),
                                      ),
                                    Text(
                                      formatMoney(
                                        line.worth(cycle).toDouble(),
                                        null,
                                        code: line.addon.currency,
                                      ),
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ],
                      if (worth > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            _fill(t, 'planWorth', {
                              'amount': formatMoney(
                                worth.toDouble(),
                                null,
                                code: p.currency,
                              ),
                            }),
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                    ],
                    if (rows.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      Text(
                        t.tr('planDetailsRoom'),
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      for (final r in rows)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Expanded(child: Text(r.label)),
                              Text(
                                r.value,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    const SizedBox(height: 16),
                    Text(
                      t.tr('planDetailsNeedMore'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(t.tr('close')),
              ),
              FilledButton(
                key: const Key('details-choose'),
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(t.tr('planDetailsChoose')),
              ),
            ],
          ),
    );
    if (choose == true && mounted) _selectPlan(p);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final waiting = _externalId != null;
    final plan = _selected;
    final errorText =
        _error == null
            ? null
            : Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            );

    Widget body;
    if (waiting) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const LinearProgressIndicator(),
          const SizedBox(height: 12),
          Text(t.tr('subWaitingForPayment')),
          if (errorText != null) errorText,
        ],
      );
    } else {
      body = FutureBuilder<List<ShopPlanOption>>(
        future: _plans,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const SkeletonList(rows: 3);
          }
          if (snap.hasError) return Text(subscriptionError(t, snap.error!));
          final plans = snap.data ?? const [];
          if (plans.isEmpty) return Text(t.tr('subNoPlans'));
          final total = _quote?.total ?? 0.0;
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RadioGroup<String>(
                  groupValue: plan?.id,
                  onChanged:
                      (id) => _selectPlan(plans.firstWhere((p) => p.id == id)),
                  child: Column(
                    children: [for (final p in plans) _planTile(t, p, plans)],
                  ),
                ),
                if (plan != null && _changeNote(t, plan).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 8),
                    child: Text(
                      _changeNote(t, plan),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                if (plan != null && !plan.isFree) ...[
                  const Divider(),
                  if (!_noPaymentRequired) ...[
                    Text(
                      t.tr('subPayWith'),
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    RadioGroup<String>(
                      groupValue: _method,
                      onChanged: (v) => setState(() => _method = v ?? 'whish'),
                      child: Column(
                        children: [
                          RadioListTile<String>(
                            value: 'whish',
                            contentPadding: EdgeInsets.zero,
                            title: Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Image.asset(
                                  'assets/images/whishpay.png',
                                  height: 22,
                                ),
                                const Text('Whish Pay'),
                                Text(
                                  t.tr('supportRecommended'),
                                  style: Theme.of(
                                    context,
                                  ).textTheme.labelSmall?.copyWith(
                                    color: CaveStatus.success,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                            subtitle: Text(t.tr('subWhishHint')),
                          ),
                          RadioListTile<String>(
                            value: 'cash',
                            contentPadding: EdgeInsets.zero,
                            title: Text(t.tr('supportCashFallbackTitle')),
                            subtitle: Text(t.tr('subCashHint')),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _codeCtrl,
                          onChanged:
                              (_) => setState(() {
                                _planMismatch = false;
                                _error = null;
                              }),
                          textDirection: TextDirection.ltr,
                          decoration: InputDecoration(
                            labelText: t.tr('discountCode'),
                            isDense: true,
                            border: const OutlineInputBorder(),
                            suffixIcon:
                                _discount == null
                                    ? null
                                    : const Icon(
                                      Icons.check_circle,
                                      color: CaveStatus.success,
                                    ),
                          ),
                          onSubmitted: (_) => _applyCode(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: _busy ? null : _applyCode,
                        child: Text(t.tr('apply')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_planMismatch)
                    DiscountPlanNotice(
                      language: t.locale.languageCode,
                      planName: _planTitle(context, plan),
                      onContinue:
                          () => setState(() {
                            _planMismatch = false;
                            _codeCtrl.clear();
                          }),
                    ),
                  if (_discountAmount > 0)
                    _TotalLine(
                      label: t.tr('discount'),
                      value: formatMoney(
                        -_discountAmount,
                        null,
                        code: plan.currency,
                      ),
                    ),
                  _TotalLine(
                    label: t.tr('total'),
                    value: formatMoney(total, null, code: plan.currency),
                    strong: true,
                  ),
                  if (_noPaymentRequired)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(t.tr('subNoPaymentRequired')),
                    ),
                  if (!_noPaymentRequired && _method == 'cash')
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        t.tr('supportCashSteps'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  if (!_noPaymentRequired)
                    PaymentHelpCard(
                      shopName:
                          ref.watch(shopProfileProvider).valueOrNull?.name ??
                          '',
                      planName: _planTitle(context, plan),
                      amount: formatMoney(total, null, code: plan.currency),
                      discountCode: _discount?.code,
                    ),
                ],
                if (errorText != null) errorText,
              ],
            ),
          );
        },
      );
    }

    final confirmLabel =
        plan == null || plan.isFree || _noPaymentRequired
            ? t.tr('subActivate')
            : _method == 'cash'
            ? t.tr('subSendCashRequest')
            : t.tr('subPayWithWhish');
    return AlertDialog(
      title: Text(t.tr('subShopPlanTitle')),
      content: SizedBox(width: 520, child: body),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(t.tr(waiting ? 'close' : 'cancel')),
        ),
        if (waiting)
          FilledButton(
            onPressed: () => _check(),
            child: Text(t.tr('subCheckNow')),
          )
        else
          FilledButton.icon(
            icon:
                _busy
                    ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                    : Icon(
                      plan != null && !_noPaymentRequired && _method == 'whish'
                          ? Icons.open_in_new
                          : Icons.check,
                    ),
            label: Text(confirmLabel),
            onPressed: plan == null || _busy ? null : _confirm,
          ),
      ],
    );
  }
}

class _TotalLine extends StatelessWidget {
  const _TotalLine({
    required this.label,
    required this.value,
    this.strong = false,
  });
  final String label;
  final String value;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final style =
        strong
            ? Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)
            : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(child: Text(label, style: style)),
          Text(value, style: style, textDirection: TextDirection.ltr),
        ],
      ),
    );
  }
}

/// The shop's payment history - the same records mobile and web show -
/// with an invoice for every paid payment and cancelling a pending one.
class _PaymentHistorySection extends ConsumerWidget {
  const _PaymentHistorySection({required this.shopId});
  final String shopId;

  Future<void> _invoice(
    BuildContext context,
    WidgetRef ref,
    ShopPayment p,
    String planName, {
    required bool save,
  }) async {
    final t = AppLocalizations.of(context);
    final arabic = t.isRtl;
    try {
      final profile = await ref.read(shopServiceProvider).getProfile();
      final email = await ref.read(cloudSyncServiceProvider).getLinkedEmail();
      final bytes = await buildSubscriptionInvoicePdf(
        payment: p,
        billTo: InvoiceBillTo(
          shopName: profile.localizedName(arabic: arabic),
          email: email,
          phone: profile.phone,
        ),
        planName: planName,
        arabic: arabic,
      );
      final fileName =
          'cave-invoice-${p.id.substring(0, p.id.length.clamp(0, 8))}.pdf';
      if (!save) {
        await Printing.layoutPdf(onLayout: (_) async => bytes, name: fileName);
        return;
      }
      final path = await FilePicker.platform.saveFile(
        dialogTitle: t.tr('subSaveInvoice'),
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: ['pdf'],
        bytes: bytes,
      );
      if (path == null) return;
      final file = File(path.endsWith('.pdf') ? path : '$path.pdf');
      await file.writeAsBytes(bytes, flush: true);
      if (context.mounted) _snack(context, t.tr('subInvoiceSaved'));
    } catch (e) {
      if (context.mounted) {
        _snack(context, '${t.tr('error')}: $e', error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final payments = ref.watch(shopPaymentsProvider);
    final plans = ref.watch(_shopPlansProvider(shopId)).valueOrNull ?? const [];
    String methodLabel(String method) {
      final label = t.tr('paymentMethod_$method');
      return label == 'paymentMethod_$method' ? method : label;
    }

    String planName(ShopPayment p) {
      final plan = plans.where((x) => x.id == p.planId).firstOrNull;
      if (plan != null) return _planTitle(context, plan);
      return p.description?.isNotEmpty == true
          ? p.description!
          : t.tr('subShopPlanTitle');
    }

    Color statusColor(String status) => switch (status) {
      'paid' => CaveStatus.success,
      'pending' => CaveStatus.warning,
      'cancelled' || 'refunded' => Theme.of(context).colorScheme.outline,
      _ => Theme.of(context).colorScheme.error,
    };

    return _Section(
      icon: Icons.receipt_long_outlined,
      title: t.tr('subPaymentsTitle'),
      trailing: IconButton(
        tooltip: t.tr('refresh'),
        icon: const Icon(Icons.refresh),
        onPressed: () => ref.invalidate(shopPaymentsProvider),
      ),
      child: payments.when(
        loading: () => const SkeletonList(rows: 3, leading: false),
        error:
            (e, _) => _ErrorRetry(
              message: subscriptionError(t, e),
              onRetry: () => ref.invalidate(shopPaymentsProvider),
            ),
        data: (list) {
          if (list.isEmpty) return Text(t.tr('subNoPayments'));
          return Column(
            children: [
              for (final p in list) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Icon(
                        p.method == 'whish'
                            ? Icons.credit_card
                            : p.method == 'cash'
                            ? Icons.payments_outlined
                            : Icons.card_giftcard,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              planName(p),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              [
                                methodLabel(p.method),
                                if (p.createdAt != null)
                                  formatDateTime(
                                    p.createdAt!.toIso8601String(),
                                  ),
                              ].join('  •  '),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            formatMoney(p.amount, null, code: p.currency),
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            t.tr('paymentStatus_${p.status}'),
                            style: TextStyle(
                              fontSize: 12,
                              color: statusColor(p.status),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 48,
                        child:
                            p.status == 'paid'
                                ? PopupMenuButton<bool>(
                                  tooltip: t.tr('subInvoice'),
                                  icon: const Icon(Icons.description_outlined),
                                  onSelected:
                                      (save) => _invoice(
                                        context,
                                        ref,
                                        p,
                                        planName(p),
                                        save: save,
                                      ),
                                  itemBuilder:
                                      (_) => [
                                        PopupMenuItem(
                                          value: true,
                                          child: ListTile(
                                            leading: const Icon(Icons.download),
                                            title: Text(t.tr('subSaveInvoice')),
                                          ),
                                        ),
                                        PopupMenuItem(
                                          value: false,
                                          child: ListTile(
                                            leading: const Icon(
                                              Icons.print_outlined,
                                            ),
                                            title: Text(
                                              t.tr('subPrintInvoice'),
                                            ),
                                          ),
                                        ),
                                      ],
                                )
                                : null,
                      ),
                    ],
                  ),
                ),
                if (p != list.last) const Divider(height: 1),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// "An offer for you": personal win-back offers and invite rewards, each
/// with "Use" (opens the plan picker with the code applied).
class _OffersList extends ConsumerWidget {
  const _OffersList({required this.shopId, required this.onUse});
  final String shopId;
  final void Function(String code)? onUse;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final offers = ref.watch(personalOffersProvider(shopId)).valueOrNull;
    if (offers == null || offers.isEmpty) return const SizedBox.shrink();
    final green = CaveStatus.success;
    String date(DateTime d) => '${d.day}/${d.month}/${d.year}';
    return Column(
      children: [
        for (final o in offers)
          Container(
            margin: const EdgeInsets.only(top: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: green.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: green.withValues(alpha: 0.4)),
            ),
            child: Row(
              children: [
                Icon(
                  o.isReferral ? Icons.card_giftcard : Icons.local_offer,
                  color: green,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        o.isReferral
                            ? t
                                .tr('offersFreeMonthTitle')
                                .replaceAll(
                                  '{amount}',
                                  formatMoney(
                                    (o.maxDiscountAmount ?? 0).toDouble(),
                                    null,
                                    code: 'USD',
                                  ),
                                )
                            : t
                                .tr('offersDiscountTitle')
                                .replaceAll(
                                  '{percent}',
                                  '${o.percent.round()}',
                                ),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        t
                            .tr('offersDetails')
                            .replaceAll('{code}', o.code)
                            .replaceAll('{date}', date(o.endDate)),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                OutlinedButton(
                  onPressed: onUse == null ? null : () => onUse!(o.code),
                  child: Text(t.tr('offersUse')),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// "Invite a shop, get a free month": the shop's invite link to copy or
/// share on WhatsApp, and how many shops joined through it.
class _InviteSection extends ConsumerWidget {
  const _InviteSection({required this.shopId});
  final String shopId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final info = ref.watch(referralInfoProvider(shopId));
    if (info.hasError) return const SizedBox.shrink();
    final shopName = ref.watch(shopProfileProvider).valueOrNull?.name ?? '';
    return SettingsSectionCard(
      icon: Icons.card_giftcard,
      title: t.tr('inviteTitle'),
      subtitle: t.tr('inviteBody'),
      child: info.when(
        loading: () => const SkeletonLines(lines: 2),
        error: (_, __) => const SizedBox.shrink(),
        data:
            (r) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t
                      .tr('inviteStats')
                      .replaceAll('{invited}', '${r.invited}')
                      .replaceAll('{rewarded}', '${r.rewarded}'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                SelectableText(r.link, textDirection: TextDirection.ltr),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: r.link));
                        if (!context.mounted) return;
                        CaveToast.show(context, t.tr('inviteCopied'));
                      },
                      icon: const Icon(Icons.copy, size: 16),
                      label: Text(t.tr('inviteCopy')),
                    ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF25D366),
                      ),
                      onPressed:
                          () => launchUrl(
                            Uri.https('wa.me', '/', {
                              'text': t
                                  .tr('inviteShareMessage')
                                  .replaceAll('{shop}', shopName)
                                  .replaceAll('{link}', r.link),
                            }),
                            mode: LaunchMode.externalApplication,
                          ),
                      icon: const Icon(Icons.chat, size: 16),
                      label: Text(t.tr('inviteShareWhatsapp')),
                    ),
                  ],
                ),
              ],
            ),
      ),
    );
  }
}
