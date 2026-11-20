import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/utils/receipt_text.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';
import 'package:cave_restaurants/features/shared/whatsapp_receipt.dart'
    show shopsWebUrl;

/// Where the Online tab reads its orders (replaced in screenshots and tests).
final onlineOrdersLoaderProvider =
    Provider<Future<List<OnlineOrder>?> Function()>(
      (ref) => ref.read(cloudSyncServiceProvider).fetchOpenOnlineOrders,
    );

/// The Orders screen's Online tab: every open order placed online (shop
/// page, table QR code, a waiter's phone), oldest first, each with its next
/// step, cancel, and a WhatsApp message to the customer about it. The same
/// orders and steps as the web console and the phone app. Checks again
/// every 30 seconds while open; needs internet.
class OnlineOrdersPanel extends ConsumerStatefulWidget {
  const OnlineOrdersPanel({super.key, this.onCount});

  /// How many orders are waiting, for the tab's label.
  final ValueChanged<int>? onCount;

  @override
  ConsumerState<OnlineOrdersPanel> createState() => _OnlineOrdersPanelState();
}

class _OnlineOrdersPanelState extends ConsumerState<OnlineOrdersPanel> {
  List<OnlineOrder>? _orders;
  bool _offline = false;
  String? _busy;
  Timer? _timer;
  bool? _wasVisible;
  // The plan has order tracking and the owner hasn't turned it off: then
  // the customer confirms a delivery arrived.
  bool _trackingAllowed = false;
  bool _trackingOn = true;
  bool get _customerConfirms => _trackingAllowed && _trackingOn;

  @override
  void initState() {
    super.initState();
    _load();
    _loadTracking();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && TickerMode.valuesOf(context).enabled) _load();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (_wasVisible == false && visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && TickerMode.valuesOf(context).enabled) {
          _load();
        }
      });
    }
    _wasVisible = visible;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _loadTracking() async {
    final cloud = ref.read(cloudSyncServiceProvider);
    final on = await cloud.fetchOrderTrackingEnabled();
    if (!mounted) return;
    final allowed =
        ref
            .read(licenseStatusProvider)
            .valueOrNull
            ?.license
            ?.hasFeature('ORDER_TRACKING') ??
        false;
    setState(() {
      _trackingOn = on;
      _trackingAllowed = allowed;
    });
  }

  Future<void> _setTracking(bool value) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _trackingOn = value);
    final ok = await ref
        .read(cloudSyncServiceProvider)
        .setOrderTrackingEnabled(value);
    if (ok || !mounted) return;
    setState(() => _trackingOn = !value);
    CaveToast.showOn(messenger, t.tr('onlineTrackingSaveFailed'));
  }

  Future<void> _load() async {
    final list = await ref.read(onlineOrdersLoaderProvider)();
    if (!mounted) return;
    setState(() {
      _offline = list == null;
      if (list != null) _orders = list;
    });
    if (list != null) widget.onCount?.call(list.length);
  }

  String _statusLabel(AppLocalizations t, OnlineOrder o, String status) {
    if (status == 'ready') {
      return t.tr(
        o.orderType == 'delivery'
            ? 'onlineStatus_readyDelivery'
            : o.orderType == 'takeaway'
            ? 'onlineStatus_readyPickup'
            : 'onlineStatus_ready',
      );
    }
    return t.tr('onlineStatus_$status');
  }

  String? _nextOf(OnlineOrder o) => nextOnlineStatus(
    o.status,
    orderType: o.orderType,
    customerConfirms: _customerConfirms,
  );

  Future<void> _tell(OnlineOrder o, String status) async {
    final cloud = ref.read(cloudSyncServiceProvider);
    final phone = o.customerPhone ?? await cloud.customerPhoneOf(o.id);
    final shop = await ref.read(shopProfileProvider.future);
    final t = mounted ? AppLocalizations.of(context) : null;
    final arabic = o.lang == null ? (t?.isRtl ?? false) : o.lang == 'ar';
    final tracking = _customerConfirms;
    final token = o.reviewToken;
    final text = orderUpdateText(
      arabic: arabic,
      name: o.customerName ?? '',
      number: o.number ?? '',
      shopName: shop.localizedName(arabic: arabic),
      status: status,
      orderType: o.orderType,
      trackLink: tracking && token != null ? '$shopsWebUrl/track/$token' : null,
      reviewLink: token != null ? '$shopsWebUrl/review/$token' : null,
    );
    if (text.isEmpty) return;
    final number = whatsappNumber(phone);
    await launchUrl(
      Uri.parse(
        number.isEmpty
            ? 'https://wa.me/?text=${Uri.encodeComponent(text)}'
            : 'https://wa.me/$number?text=${Uri.encodeComponent(text)}',
      ),
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> _move(OnlineOrder o, String status) async {
    final t = AppLocalizations.of(context);
    if (status == 'cancelled') {
      final ok = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(t.tr('onlineCancelTitle')),
              content: Text(t.tr('onlineCancelBody')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t.tr('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(t.tr('onlineCancelOrder')),
                ),
              ],
            ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = o.id);
    final ok = await ref
        .read(cloudSyncServiceProvider)
        .moveOnlineOrder(o.id, status);
    if (!mounted) return;
    setState(() => _busy = null);
    final messenger = ScaffoldMessenger.of(context);
    if (!ok) {
      CaveToast.showOn(messenger, t.tr('onlineNeedsInternet'));
      return;
    }
    ref.invalidate(localOrderDataProvider);
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 8),
        content: Text(
          t
              .tr('onlineMoved')
              .replaceAll('{status}', _statusLabel(t, o, status)),
        ),
        action: SnackBarAction(
          label: t.tr('onlineTell'),
          onPressed: () => _tell(o, status),
        ),
      ),
    );
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final money = ref.watch(moneyFormatterProvider);
    final cs = Theme.of(context).colorScheme;
    final orders = _orders;

    if (orders == null) {
      return Center(
        child:
            _offline
                ? Text(t.tr('onlineNeedsInternet'))
                : const CircularProgressIndicator(),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        children: [
          if (_trackingAllowed)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _trackingOn,
              onChanged: _setTracking,
              title: Text(t.tr('onlineTrackingToggle')),
              subtitle:
                  _trackingOn ? Text(t.tr('onlineTrackingToggleHint')) : null,
            ),
          if (_offline)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                t.tr('onlineNeedsInternet'),
                style: TextStyle(color: cs.error),
              ),
            ),
          if (orders.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Column(
                children: [
                  Icon(Icons.inbox_outlined, size: 40, color: cs.outline),
                  const SizedBox(height: 8),
                  Text(
                    t.tr('onlineEmptyTitle'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(t.tr('onlineEmptyText'), textAlign: TextAlign.center),
                ],
              ),
            ),
          for (final o in orders)
            Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (o.number != null)
                                LtrText(
                                  o.number!,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              Text(
                                o.customerName?.isNotEmpty == true
                                    ? o.customerName!
                                    : t.tr('walkIn'),
                              ),
                              Chip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  o.table != null
                                      ? '${t.tr('onlineType_dineIn')} ${o.table}'
                                      : t.tr(
                                        'onlineType_${o.orderType ?? 'online'}',
                                      ),
                                ),
                              ),
                              if (o.paid)
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(t.tr('paymentStatus_paid')),
                                ),
                            ],
                          ),
                        ),
                        Chip(
                          visualDensity: VisualDensity.compact,
                          backgroundColor: cs.primaryContainer,
                          label: Text(_statusLabel(t, o, o.status)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (final it in o.items)
                      Text(
                        '${it.qty == it.qty.roundToDouble() ? it.qty.toInt() : it.qty} × ${t.isRtl && it.nameAr.isNotEmpty ? it.nameAr : it.name}',
                      ),
                    if (o.deliveryArea != null || o.deliveryAreaAr != null)
                      Text(
                        '${t.tr('onlineDelivery')} (${t.isRtl && (o.deliveryAreaAr ?? '').isNotEmpty ? o.deliveryAreaAr : (o.deliveryArea ?? o.deliveryAreaAr)}): ${money(o.deliveryFee, code: o.currency)}',
                      ),
                    if (o.note?.isNotEmpty == true)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          o.note!,
                          style: TextStyle(color: cs.onSurfaceVariant),
                        ),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Text(
                          money(o.total, code: o.currency),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        const Spacer(),
                        IconButton(
                          tooltip: t.tr('onlineTell'),
                          icon: const FaIcon(
                            FontAwesomeIcons.whatsapp,
                            size: 18,
                            color: Color(0xFF25D366),
                          ),
                          onPressed:
                              o.status == 'pending'
                                  ? null
                                  : () => _tell(o, o.status),
                        ),
                        TextButton(
                          onPressed:
                              _busy == o.id
                                  ? null
                                  : () => _move(o, 'cancelled'),
                          child: Text(t.tr('onlineCancelOrder')),
                        ),
                        const SizedBox(width: 8),
                        if (awaitsCustomer(
                          o.status,
                          o.orderType,
                          customerConfirms: _customerConfirms,
                        )) ...[
                          Text(
                            t.tr('onlineWaitingCustomer'),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          TextButton(
                            onPressed:
                                _busy == o.id
                                    ? null
                                    : () => _move(o, 'delivered'),
                            child: Text(t.tr('onlineAdvance_delivered')),
                          ),
                        ],
                        if (_nextOf(o) != null)
                          FilledButton(
                            onPressed:
                                _busy == o.id
                                    ? null
                                    : () => _move(o, _nextOf(o)!),
                            child: Text(t.tr('onlineAdvance_${_nextOf(o)}')),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
