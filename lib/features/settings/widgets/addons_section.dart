import 'discount_plan_notice.dart';
import 'dart:async';

import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/constants/feature_catalog.dart' as catalog;
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/addon.dart';
import 'package:cave_restaurants/core/models/discount_code.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'payment_help_card.dart';

const _categories = [
  'selling',
  'orders',
  'restaurant',
  'team',
  'capacity',
  'branding',
  'insights',
  'ai',
  'other',
];
const _soonDays = 7;

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// An add-on string with {name} placeholders filled from [params].
String addonText(
  AppLocalizations t,
  String key, [
  Map<String, Object?> params = const {},
]) {
  var text = t.tr(key);
  params.forEach(
    (name, value) => text = text.replaceAll('{$name}', '${value ?? ''}'),
  );
  return text;
}

/// The server's refusal in the owner's language.
String addonErrorText(AppLocalizations t, Object? error) {
  if ('$error'.contains('PAYMENT_CREATION_UNCERTAIN') ||
      '$error'.contains('PAYMENT_CREATION_PENDING') ||
      '$error'.contains('ENTITLEMENT_REFRESH_PENDING')) {
    return t.tr('paymentCreationUncertain');
  }
  final e = addonErrorCode('$error');
  final feature =
      e.feature == null
          ? ''
          : catalog.featureLabel(e.feature!, t.locale.languageCode);
  return addonText(
    t,
    e.code == null ? 'addonsErrGeneric' : 'addonsErr${e.code}',
    {'feature': feature},
  );
}

/// The add-ons running for the shop, with renew, and a button that opens the
/// dialog to buy more. [sub] is the shop's current subscription.
class AddonsSection extends ConsumerStatefulWidget {
  const AddonsSection({
    super.key,
    required this.shopId,
    required this.sub,
    required this.onChanged,
  });

  final String shopId;
  final ShopSubscription sub;

  /// Called after an order went through (the plan section refreshes).
  final Future<void> Function() onChanged;

  @override
  ConsumerState<AddonsSection> createState() => _AddonsSectionState();
}

class _AddonsSectionState extends ConsumerState<AddonsSection> {
  late Future<List<AddonOption>> _catalog = _load();

  /// The catalog, or nothing when it cannot be read (the section still works for buying).
  Future<List<AddonOption>> _load() =>
      ref.read(addonsApiProvider).catalog().catchError((_) => <AddonOption>[]);

  Future<void> _open({List<BasketLine> start = const []}) async {
    final catalogList = await _catalog;
    if (!mounted) return;
    final done = await showDialog<bool>(
      context: context,
      builder:
          (_) => AddonsDialog(
            shopId: widget.shopId,
            sub: widget.sub,
            catalog: catalogList,
            start: start,
          ),
    );
    if (done == true && mounted) {
      setState(() {
        _catalog = _load();
      });
      await widget.onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final lang = t.locale.languageCode;
    final theme = Theme.of(context);
    final running = widget.sub.addons;
    return Column(
      key: const Key('addons-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text(
          t.tr('addonsTitle'),
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        if (running.isEmpty)
          Text(t.tr('addonsNone'), style: theme.textTheme.bodySmall)
        else
          FutureBuilder<List<AddonOption>>(
            future: _catalog,
            builder: (context, snap) {
              final byId = {
                for (final a in snap.data ?? const <AddonOption>[]) a.id: a,
              };
              return Column(
                children: [
                  for (final r in running)
                    _runningRow(t, lang, r, byId[r.addonId]),
                ],
              );
            },
          ),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            key: const Key('open-addons'),
            icon: const Icon(Icons.extension_outlined),
            label: Text(t.tr('addonsBuy')),
            onPressed: widget.sub.isActive ? () => _open() : null,
          ),
        ),
      ],
    );
  }

  Widget _runningRow(
    AppLocalizations t,
    String lang,
    RunningAddon r,
    AddonOption? addon,
  ) {
    final ends = r.endDate;
    final ending =
        ends != null &&
        ends.isBefore(DateTime.now().add(const Duration(days: _soonDays)));
    final title =
        addon == null
            ? r.addonId
            : addon.isFeature
            ? addon.title(lang)
            : '${addon.title(lang)} · ${addonText(t, 'addonsUnits', {'count': r.units, 'unit': addon.unit(lang, t.tr('addonsUnitDefault'))})}';
    return Padding(
      key: Key('running-${r.addonId}'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (ends != null)
                  Text(
                    addonText(
                      t,
                      ending ? 'addonsExpiresSoon' : 'addonsExpires',
                      {'date': _date(ends)},
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          if (addon != null)
            TextButton.icon(
              key: Key('renew-${r.addonId}'),
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(t.tr('addonsRenew')),
              onPressed:
                  () => _open(
                    start: [
                      BasketLine(
                        addon,
                        r.units.clamp(
                          unitRange(addon).min,
                          unitRange(addon).max,
                        ),
                        renew: true,
                      ),
                    ],
                  ),
            ),
        ],
      ),
    );
  }
}

String _date(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Buy or renew add-ons: pick them, choose the cycle, add a code, pay with
/// Whish (opens in the browser; this dialog checks until it is paid) or ask
/// for a cash confirmation. The server prices the order.
class AddonsDialog extends ConsumerStatefulWidget {
  const AddonsDialog({
    super.key,
    required this.shopId,
    required this.sub,
    required this.catalog,
    this.start = const [],
  });

  final String shopId;
  final ShopSubscription sub;
  final List<AddonOption> catalog;
  final List<BasketLine> start;

  @override
  ConsumerState<AddonsDialog> createState() => _AddonsDialogState();
}

class _AddonsDialogState extends ConsumerState<AddonsDialog> {
  final _code = TextEditingController();
  late final Map<String, BasketLine> _basket = {
    for (final l in widget.start) l.addon.id: l,
  };
  final Map<String, int> _draft = {};
  String _cycle = 'monthly';
  String _category = 'all';
  String _method = 'whish';
  DiscountCode? _discount;
  String? _codeError;
  bool _planMismatch = false;
  String? _error;
  bool _busy = false;
  String? _externalId;
  Timer? _poll;

  @override
  void dispose() {
    _poll?.cancel();
    _code.dispose();
    super.dispose();
  }

  Map<String, int> get _running => {
    for (final r in widget.sub.addons) r.addonId: r.units,
  };
  num get _total => basketTotal(_basket.values, _cycle);
  BillingQuote get _quote => BillingQuote.from(
    amount: _total,
    currency: _currency,
    discount: _discount,
  );
  num get _discountAmount => _quote.discountAmount;
  num get _final => _quote.total;
  bool get _free => _basket.isNotEmpty && _quote.total == 0;
  String get _currency => _basket.values.firstOrNull?.addon.currency ?? 'USD';
  bool get _waiting => _externalId != null;

  AddonBlock? _blocker(AddonOption a) => addonBlocker(
    a,
    planId: widget.sub.planId,
    features: widget.sub.features.toSet(),
    running: _running,
    legacy: widget.sub.entitlementVersion < 2,
  );

  String _blockerText(AppLocalizations t, AddonBlock b) => switch (b.kind) {
    AddonBlockKind.active => t.tr('addonsBlockedActive'),
    AddonBlockKind.included => t.tr('addonsBlockedIncluded'),
    AddonBlockKind.max => t.tr('addonsBlockedMax'),
    AddonBlockKind.unavailable => t.tr('addonsBlockedUnavailable'),
    AddonBlockKind.requires => addonText(t, 'addonsBlockedRequires', {
      'feature': catalog.featureLabel(b.feature ?? '', t.locale.languageCode),
    }),
  };

  void _step(AddonOption a, int delta) {
    final range = unitRange(a);
    final inOrder = _basket[a.id];
    final current =
        inOrder != null && !inOrder.renew
            ? inOrder.units
            : (_draft[a.id] ?? range.min);
    final next = (current + delta).clamp(range.min, range.max);
    setState(() {
      if (inOrder != null && !inOrder.renew) {
        _basket[a.id] = BasketLine(a, next);
      } else {
        _draft[a.id] = next;
      }
    });
  }

  Future<void> _applyCode() async {
    final t = AppLocalizations.of(context);
    final text = _code.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _busy = true;
      _codeError = null;
      _planMismatch = false;
      _discount = null;
    });
    try {
      final r = await ref.read(addonsApiProvider).discount(text);
      if (!mounted) return;
      final reason = r.code?.invalidReason(
        forShop: widget.shopId,
        checkPlan: true,
      );
      setState(() {
        _planMismatch = reason == 'otherPlan';
        if (r.code != null &&
            reason == null &&
            r.code!.calculateDiscount(_total) > 0) {
          _discount = r.code;
        } else {
          _discount = null;
          _codeError =
              r.error != null
                  ? cloudMessage(t, r.error)
                  : reason == 'otherPlan'
                  ? null
                  : t.tr(
                    DiscountCode.reasonKey(
                      reason ?? (r.code == null ? 'invalid' : null),
                    ),
                  );
        }
      });
    } catch (e) {
      if (mounted) setState(() => _codeError = addonErrorText(t, e));
    }
    if (mounted) setState(() => _busy = false);
  }

  String cloudMessage(AppLocalizations t, Object? error) =>
      '$error' == 'Not signed in.'
          ? t.tr('addonsErrGeneric')
          : t.tr('discountCodeInvalid');

  Future<void> _confirm() async {
    if (_busy) return;
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final lines = _basket.values.toList();
      final method = _free ? 'cash' : _method;
      final result = await ref
          .read(addonsApiProvider)
          .order(
            shopId: widget.shopId,
            quote: _quote,
            cycle: _cycle,
            method: method,
            discountCodeId: _discountAmount > 0 ? _discount?.id : null,
            items: [
              for (final l in lines)
                {
                  'addonId': l.addon.id,
                  'units': l.units,
                  if (l.renew) 'renew': true,
                },
            ],
          );
      if (!mounted) return;
      if (result.status != 'paid' &&
          method == 'whish' &&
          result.collectUrl != null &&
          result.externalId != null) {
        final opened = await launchUrl(
          Uri.parse(result.collectUrl!),
          mode: LaunchMode.externalApplication,
        );
        if (!mounted) return;
        setState(() {
          _externalId = result.externalId;
          if (!opened) _error = t.tr('subBrowserFailed');
        });
        // Whish is an external browser page; the server activates the order on
        // its own. Check every 5s for up to 5 minutes, and offer a manual check.
        var attempts = 0;
        _poll = Timer.periodic(const Duration(seconds: 5), (timer) async {
          attempts++;
          final done = await _check(silent: true);
          if (done || attempts >= 60) timer.cancel();
        });
        return;
      }
      Navigator.of(context).pop(true);
      CaveToast.showOn(
        messenger,
        t.tr(result.status == 'paid' ? 'addonsActivated' : 'addonsRequested'),
        success: true,
      );
    } catch (e) {
      if (!mounted) return;
      final text = addonErrorText(t, e);
      setState(() {
        if (_discount != null && addonErrorCode('$e').code == 'DISCOUNT') {
          _discount = null;
          _codeError = t.tr('addonsDiscountGone');
        } else {
          _error = text;
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Returns true once the payment is settled (paid or failed).
  Future<bool> _check({bool silent = false}) async {
    final id = _externalId;
    if (id == null) return false;
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final status = await ref.read(addonsApiProvider).verify(id);
      if (!mounted) return true;
      if (status == 'paid') {
        _poll?.cancel();
        Navigator.of(context).pop(true);
        CaveToast.showOn(messenger, t.tr('addonsPaid'), success: true);
        return true;
      }
      if (status != 'pending') {
        setState(() => _error = t.tr('subPaymentFailed'));
        return true;
      }
      if (!silent) setState(() => _error = t.tr('subStillPending'));
    } catch (e) {
      if (!silent && mounted) setState(() => _error = addonErrorText(t, e));
    }
    return false;
  }

  String _money(num amount, [String? code]) =>
      formatMoney(amount.toDouble(), null, code: code ?? _currency);

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final lang = t.locale.languageCode;
    final theme = Theme.of(context);
    final present =
        _categories
            .where((c) => widget.catalog.any((a) => a.category == c))
            .toList();
    final visible =
        widget.catalog
            .where((a) => _category == 'all' || a.category == _category)
            .toList();

    final Widget body;
    if (_waiting) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 8),
          const CircularProgressIndicator(),
          const SizedBox(height: 12),
          Text(t.tr('subWaitingForPayment')),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
        ],
      );
    } else if (widget.catalog.isEmpty) {
      body = Text(t.tr('addonsNoCatalog'));
    } else {
      body = SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.tr('addonsBody'), style: theme.textTheme.bodySmall),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: [
                ButtonSegment(
                  value: 'monthly',
                  label: Text(t.tr('addonsMonthly')),
                ),
                ButtonSegment(
                  value: 'yearly',
                  label: Text(t.tr('addonsYearly')),
                ),
              ],
              selected: {_cycle},
              onSelectionChanged:
                  (s) => setState(() {
                    _cycle = s.first;
                    _discount = null;
                  }),
            ),
            if (present.length > 1) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final c in ['all', ...present])
                    ChoiceChip(
                      key: Key('category-$c'),
                      label: Text(t.tr('addonsCat${_cap(c)}')),
                      selected: _category == c,
                      onSelected: (_) => setState(() => _category = c),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            for (final a in visible) _card(t, lang, theme, a),
            if (_basket.isNotEmpty) ...[
              const Divider(),
              Text(t.tr('addonsOrder'), style: theme.textTheme.labelLarge),
              for (final l in _basket.values)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${l.addon.title(lang)}'
                          '${l.addon.isFeature ? '' : ' · ${addonText(t, 'addonsUnits', {'count': l.units, 'unit': l.addon.unit(lang, t.tr('addonsUnitDefault'))})}'}'
                          '${l.renew ? ' · ${t.tr('addonsRenewal')}' : ''}',
                        ),
                      ),
                      Text(_money(l.total(_cycle), l.addon.currency)),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('addon-code'),
                      controller: _code,
                      onChanged:
                          (_) => setState(() {
                            _planMismatch = false;
                            _codeError = null;
                          }),
                      enabled: _discount == null && !_busy,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: t.tr('discountCode'),
                        isDense: true,
                        border: const OutlineInputBorder(),
                        errorText: _codeError,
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
                  _discount == null
                      ? OutlinedButton(
                        key: const Key('addon-apply'),
                        onPressed: _busy ? null : _applyCode,
                        child: Text(t.tr('apply')),
                      )
                      : TextButton(
                        onPressed:
                            () => setState(() {
                              _discount = null;
                              _code.clear();
                            }),
                        child: Text(t.tr('addonsRemove')),
                      ),
                ],
              ),
              const SizedBox(height: 8),
              if (_planMismatch)
                DiscountPlanNotice(
                  language: lang,
                  onContinue:
                      () => setState(() {
                        _planMismatch = false;
                        _code.clear();
                      }),
                ),
              if (_discountAmount > 0)
                _line(t.tr('discount'), _money(-_discountAmount)),
              _line(
                t.tr('total'),
                _money(_final),
                strong: true,
                key: const Key('addons-total'),
              ),
              if (_free)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    t.tr('addonsFree'),
                    key: const Key('addons-free'),
                  ),
                )
              else ...[
                const SizedBox(height: 8),
                Text(t.tr('subPayWith'), style: theme.textTheme.labelLarge),
                RadioGroup<String>(
                  groupValue: _method,
                  onChanged: (v) => setState(() => _method = v ?? 'whish'),
                  child: Column(
                    children: [
                      RadioListTile<String>(
                        value: 'whish',
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Whish Pay'),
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
                PaymentHelpCard(
                  shopName:
                      ref.watch(shopProfileProvider).valueOrNull?.name ?? '',
                  planName: _basket.values
                      .map((l) => l.addon.title(lang))
                      .join(', '),
                  amount: _money(_final),
                  discountCode: _discount?.code,
                ),
              ],
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  key: const Key('addons-error'),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
          ],
        ),
      );
    }

    return AlertDialog(
      title: Text(t.tr('addonsTitle')),
      content: SizedBox(width: 640, child: body),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(t.tr(_waiting ? 'close' : 'cancel')),
        ),
        if (_waiting)
          FilledButton(
            onPressed: () => _check(),
            child: Text(t.tr('subCheckNow')),
          )
        else
          FilledButton(
            key: const Key('addons-confirm'),
            onPressed: _basket.isEmpty || _busy ? null : _confirm,
            child:
                _busy
                    ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                    : Text(
                      _free
                          ? t.tr('addonsActivate')
                          : _method == 'cash'
                          ? t.tr('subSendCashRequest')
                          : t.tr('subPayWithWhish'),
                    ),
          ),
      ],
    );
  }

  Widget _line(String label, String value, {bool strong = false, Key? key}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(fontWeight: strong ? FontWeight.w700 : null),
              ),
            ),
            Text(
              value,
              key: key,
              style: TextStyle(fontWeight: strong ? FontWeight.w700 : null),
            ),
          ],
        ),
      );

  Widget _card(
    AppLocalizations t,
    String lang,
    ThemeData theme,
    AddonOption a,
  ) {
    final block = _blocker(a);
    final range = unitRange(a);
    final inOrder = _basket[a.id];
    final adding = inOrder != null && !inOrder.renew;
    final units = adding ? inOrder.units : (_draft[a.id] ?? range.min);
    final unit = a.unit(lang, t.tr('addonsUnitDefault'));
    final price = unitPriceOf(a, _cycle);
    final regular = regularUnitPriceOf(a, _cycle);
    final percent = addonDiscountPercent(a);
    final benefits = a.benefits(lang);
    return Card(
      key: Key('addon-${a.id}'),
      margin: const EdgeInsets.symmetric(vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color:
              adding
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outlineVariant,
          width: adding ? 2 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if ((a.imageUrl ?? '').isNotEmpty) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.network(
                  a.imageUrl!,
                  height: 150,
                  width: double.infinity,
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
              const SizedBox(height: 10),
            ],
            Row(
              children: [
                Expanded(
                  child: Text(
                    a.title(lang),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                SettingsChipLabel(
                  t.tr(
                    a.isFeature ? 'addonsKindFeature' : 'addonsKindQuantity',
                  ),
                ),
              ],
            ),
            if (a.detail(lang).isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(a.detail(lang), style: theme.textTheme.bodySmall),
              ),
            if (benefits.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final b in benefits)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text(b),
                      ),
                  ],
                ),
              ),
            if (!a.isFeature && a.allowanceKey != null)
              Text(
                addonText(t, 'addonsPlusUnits', {
                  'count': allowanceShown(a.allowanceKey!, a.allowanceAmount),
                  'what': unit,
                }),
                style: theme.textTheme.bodySmall,
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  _money(price, a.currency),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (regular != null)
                  Text(
                    _money(regular, a.currency),
                    style: const TextStyle(
                      decoration: TextDecoration.lineThrough,
                    ),
                  ),
                if (percent != null)
                  Text(
                    addonText(t, 'addonsOff', {'percent': percent}),
                    style: const TextStyle(
                      color: CaveStatus.success,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                Text(
                  a.isFeature
                      ? t.tr(
                        _cycle == 'yearly' ? 'addonsPerYear' : 'addonsPerMonth',
                      )
                      : addonText(
                        t,
                        _cycle == 'yearly'
                            ? 'addonsPerUnitYearly'
                            : 'addonsPerUnitMonthly',
                        {'unit': unit},
                      ),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (block != null)
              Text(
                _blockerText(t, block),
                key: Key('blocked-${a.id}'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              Row(
                children: [
                  if (!a.isFeature) ...[
                    IconButton(
                      tooltip: t.tr('addonsFewer'),
                      onPressed: units <= range.min ? null : () => _step(a, -1),
                      icon: const Icon(Icons.remove),
                    ),
                    Text(
                      '$units',
                      key: Key('units-${a.id}'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    IconButton(
                      key: Key('more-${a.id}'),
                      tooltip: t.tr('addonsMore'),
                      onPressed: units >= range.max ? null : () => _step(a, 1),
                      icon: const Icon(Icons.add),
                    ),
                  ],
                  const Spacer(),
                  adding
                      ? OutlinedButton(
                        key: Key('remove-${a.id}'),
                        onPressed: () => setState(() => _basket.remove(a.id)),
                        child: Text(t.tr('addonsRemove')),
                      )
                      : FilledButton.tonal(
                        key: Key('add-${a.id}'),
                        onPressed:
                            () => setState(() {
                              _discount = null;
                              _basket[a.id] = BasketLine(
                                a,
                                _draft[a.id] ?? range.min,
                              );
                            }),
                        child: Text(t.tr('addonsAdd')),
                      ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// A small neutral label next to an add-on's name.
class SettingsChipLabel extends StatelessWidget {
  const SettingsChipLabel(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(label, style: Theme.of(context).textTheme.labelSmall),
    );
  }
}
