import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/purchase_service.dart';
import 'package:cave_restaurants/core/utils/purchases.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/features/shared/cloud_error.dart';

/// Purchases: orders to suppliers, and receiving what arrives - which adds
/// it to the stock here right away (works offline) and updates each
/// product's cost; the sync then adds it online, once. Orders made on the
/// web or phone can be received here too. Owner and managers.
class PurchasesScreen extends ConsumerStatefulWidget {
  const PurchasesScreen({super.key, this.draft});

  /// Lines to start a new order with (from Restock).
  final List<PurchaseItem>? draft;

  @override
  ConsumerState<PurchasesScreen> createState() => _PurchasesScreenState();
}

class _PurchasesScreenState extends ConsumerState<PurchasesScreen> {
  final _service = PurchaseService();
  List<LocalPurchase>? _purchases;
  List<ProductEntity> _products = const [];
  bool _cloudLinked = false;
  bool _history = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    _products = await ref.read(productServiceProvider).listProducts();
    await _load();
    final draft = widget.draft;
    if (draft != null && draft.isNotEmpty && mounted) {
      _edit(mode: 'order', items: draft);
    }
    final cloud = ref.read(cloudSyncServiceProvider);
    _cloudLinked = await cloud.isSyncEnabled();
    if (_cloudLinked) {
      await cloud.pushAllLocalPurchases();
      await cloud.syncPurchasesFromCloud();
      await _load();
    }
  }

  Future<void> _load() async {
    final list = await _service.list();
    if (mounted) setState(() => _purchases = list);
  }

  void _pushSoon() {
    if (!_cloudLinked) return;
    ref
        .read(cloudSyncServiceProvider)
        .pushAllLocalPurchases()
        .then((_) => _load());
  }

  /// mode: 'order' (new or [purchase] edit), 'quick' (stock that came
  /// without an order) or 'receive' ([purchase] arrived).
  Future<void> _edit({
    required String mode,
    LocalPurchase? purchase,
    List<PurchaseItem>? items,
  }) async {
    final t = AppLocalizations.of(context);
    final profile = await ref.read(shopServiceProvider).getProfile();
    final currencies = await ref.read(currencyListProvider.future);
    final currency = purchase?.currencyCode ?? profile.baseCurrency;
    if (purchase != null &&
        (purchase.currencyCode == null ||
            purchase.currencyCode != profile.baseCurrency)) {
      if (mounted) CaveToast.show(context, t.tr('purchaseReconciliation'));
      return;
    }
    final places =
        purchase?.currencyDecimalPlaces ??
        currencyByCode(currencies, currency)?.decimalPlaces ??
        currencyPreset(currency)?.decimalPlaces ??
        2;
    final suppliers = await _service.suppliers();
    if (!mounted) return;
    final result = await showDialog<_EditorResult>(
      context: context,
      builder:
          (_) => _PurchaseDialog(
            mode: mode,
            purchase: purchase,
            items: items ?? purchase?.items ?? const [],
            products: _products,
            suppliers: suppliers,
            money:
                (v) => formatMoney(
                  v,
                  currencyByCode(currencies, currency),
                  code: currency,
                  decimalPlaces: places,
                ),
            currencyCode: currency,
            decimalPlaces: places,
          ),
    );
    if (result == null) return;
    try {
      final branch = (await ThisBranch.load())?.id;
      String message;
      if (mode == 'receive' || result.receiveNow) {
        final id = await _service.receive(
          actorId: ref.read(currentUserProvider)?.id,
          id: purchase?.id,
          supplierName: result.supplierName,
          supplierPhone: result.supplierPhone,
          items: result.items,
          note: result.note,
          branchId: purchase?.branchId ?? branch,
          currencyCode: currency,
        );
        message = id == null ? 'purchasesAlreadyReceived' : 'purchasesReceived';
        // The products' stock and cost changed here.
        ref.invalidate(productListProvider);
        _products = await ref.read(productServiceProvider).listProducts();
      } else {
        await _service.saveOrder(
          id: purchase?.id,
          supplierName: result.supplierName,
          supplierPhone: result.supplierPhone,
          items: result.items,
          note: result.note,
          branchId: purchase?.branchId ?? branch,
          currencyCode: currency,
        );
        message = 'purchasesSaved';
      }
      await _load();
      _pushSoon();
      if (mounted) {
        CaveToast.show(context, t.tr(message));
      }
    } catch (error) {
      if (mounted) CaveToast.show(context, cloudErrorText(t, error));
    }
  }

  Future<void> _cancel(LocalPurchase p) async {
    final t = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (c) => AlertDialog(
            content: Text(t.tr('purchasesCancelConfirm')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(t.tr('purchasesCancelOrder')),
              ),
            ],
          ),
    );
    if (ok != true) return;
    await _service.cancel(p.id);
    await _load();
    _pushSoon();
  }

  Future<void> _sendWhatsApp(LocalPurchase p) async {
    final t = AppLocalizations.of(context);
    final arabic = t.locale.languageCode == 'ar';
    final shop = await ref.read(shopServiceProvider).getProfile();
    final text = purchaseOrderText(
      shopName: shop.localizedName(arabic: arabic),
      supplierName: p.supplierName,
      items: [for (final it in p.items) (name: it.name, qty: it.qty)],
      note: p.note,
      lang: arabic ? 'ar' : 'en',
    );
    await launchUrl(
      purchaseWhatsAppUri(p.supplierPhone, text),
      mode: LaunchMode.externalApplication,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final currencies =
        ref.watch(currencyListProvider).valueOrNull ?? const <CurrencyEntity>[];
    final theme = Theme.of(context);
    final all = _purchases;
    final shown =
        all
            ?.where(
              (p) => _history ? p.status != 'ordered' : p.status == 'ordered',
            )
            .toList();
    final openCount = all?.where((p) => p.status == 'ordered').length ?? 0;
    final dateFormat = MaterialLocalizations.of(context);

    return AppShell(
      currentRoute: Routes.purchases,
      body:
          shown == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.tr('purchasesTitle'),
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(t.tr('purchasesSubtitle')),
                          ],
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _edit(mode: 'quick'),
                        icon: const Icon(Icons.move_to_inbox_outlined),
                        label: Text(t.tr('purchasesReceiveStock')),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: () => _edit(mode: 'order'),
                        icon: const Icon(Icons.add),
                        label: Text(t.tr('purchasesNewOrder')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(
                        value: false,
                        label: Text(
                          '${t.tr('purchasesToReceive')}'
                          '${openCount > 0 ? ' ($openCount)' : ''}',
                        ),
                      ),
                      ButtonSegment(
                        value: true,
                        label: Text(t.tr('purchasesHistory')),
                      ),
                    ],
                    selected: {_history},
                    onSelectionChanged:
                        (v) => setState(() => _history = v.first),
                  ),
                  const SizedBox(height: 12),
                  if (shown.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(40),
                      child: Center(
                        child: Text(
                          t.tr(
                            _history
                                ? 'purchasesNoneHistory'
                                : 'purchasesNoneOpen',
                          ),
                        ),
                      ),
                    ),
                  for (final p in shown)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        p.supplierName.isEmpty
                                            ? t.tr('purchasesNoSupplier')
                                            : p.supplierName,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 16,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      _StatusChip(status: p.status),
                                      if (_cloudLinked &&
                                          p.syncStatus != 'synced')
                                        Padding(
                                          padding:
                                              const EdgeInsetsDirectional.only(
                                                start: 6,
                                              ),
                                          child: Tooltip(
                                            message: t.tr('expensesNotSynced'),
                                            child: Icon(
                                              Icons.cloud_off,
                                              size: 16,
                                              color: theme.disabledColor,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    [
                                      dateFormat.formatMediumDate(
                                        p.receivedAt ?? p.createdAt,
                                      ),
                                      if (p.source != 'desktop')
                                        t.tr('purchasesFromOnline'),
                                    ].join(' · '),
                                    style: theme.textTheme.bodySmall,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    p.items
                                        .map(
                                          (it) =>
                                              '${it.name} × ${qtyText(it.qty)}',
                                        )
                                        .join(', '),
                                  ),
                                ],
                              ),
                            ),
                            Text(
                              p.currencyCode == null
                                  ? '${formatAmount(p.total, decimalPlaces: 3)} ${t.tr('purchaseCurrencyUnknown')}'
                                  : formatMoney(
                                    p.total,
                                    currencyByCode(currencies, p.currencyCode!),
                                    code: p.currencyCode,
                                    decimalPlaces: p.currencyDecimalPlaces,
                                  ),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                            if (p.status == 'ordered') ...[
                              const SizedBox(width: 8),
                              IconButton(
                                tooltip: t.tr('purchasesSendWhatsApp'),
                                icon: const Icon(
                                  Icons.send,
                                  color: Color(0xFF25D366),
                                ),
                                onPressed: () => _sendWhatsApp(p),
                              ),
                              IconButton(
                                tooltip: t.tr('edit'),
                                icon: const Icon(Icons.edit_outlined),
                                onPressed:
                                    () => _edit(mode: 'order', purchase: p),
                              ),
                              IconButton(
                                tooltip: t.tr('purchasesCancelOrder'),
                                icon: const Icon(Icons.cancel_outlined),
                                onPressed: () => _cancel(p),
                              ),
                              FilledButton(
                                onPressed:
                                    () => _edit(mode: 'receive', purchase: p),
                                child: Text(t.tr('purchasesReceive')),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                ],
              ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});
  final String status;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return CaveBadge(
      t.tr('purchasesStatus_$status'),
      kind: switch (status) {
        'received' => CaveToneKind.success,
        'cancelled' => CaveToneKind.neutral,
        _ => CaveToneKind.warning,
      },
    );
  }
}

class _EditorResult {
  _EditorResult(
    this.supplierName,
    this.supplierPhone,
    this.items,
    this.note,
    this.receiveNow,
  );
  final String supplierName;
  final String supplierPhone;
  final List<PurchaseItem> items;
  final String note;
  final bool receiveNow;
}

class _Line {
  _Line(this.item)
    : qty = TextEditingController(text: item.qty > 0 ? qtyText(item.qty) : ''),
      cost = TextEditingController(
        text: item.unitCost > 0 ? qtyText(item.unitCost) : '',
      );
  final PurchaseItem item;
  final TextEditingController qty;
  final TextEditingController cost;

  PurchaseItem get value => PurchaseItem(
    productId: item.productId,
    localId: item.localId,
    name: item.name,
    qty: double.tryParse(qty.text.replaceAll(',', '.')) ?? 0,
    unitCost: double.tryParse(cost.text.replaceAll(',', '.')) ?? 0,
  );
}

class _PurchaseDialog extends StatefulWidget {
  const _PurchaseDialog({
    required this.mode,
    required this.purchase,
    required this.items,
    required this.products,
    required this.suppliers,
    required this.money,
    required this.currencyCode,
    required this.decimalPlaces,
  });

  final String Function(double) money;
  final String currencyCode;
  final int decimalPlaces;
  final String mode;
  final LocalPurchase? purchase;
  final List<PurchaseItem> items;
  final List<ProductEntity> products;
  final List<({String name, String phone})> suppliers;

  @override
  State<_PurchaseDialog> createState() => _PurchaseDialogState();
}

class _PurchaseDialogState extends State<_PurchaseDialog> {
  late final _supplierName = TextEditingController(
    text: widget.purchase?.supplierName ?? '',
  );
  late final _supplierPhone = TextEditingController(
    text: widget.purchase?.supplierPhone ?? '',
  );
  late final _note = TextEditingController(text: widget.purchase?.note ?? '');

  // Lines from Restock come without a cost: start with the product's.
  late final List<_Line> _lines = [
    for (final it in widget.items)
      _Line(
        widget.purchase != null || it.unitCost > 0
            ? it
            : PurchaseItem(
              productId: it.productId,
              localId: it.localId,
              name: it.name,
              qty: it.qty,
              unitCost:
                  widget.products
                      .where((p) => p.id == it.localId)
                      .firstOrNull
                      ?.costPrice ??
                  0,
            ),
      ),
  ];

  bool get _receiving => widget.mode == 'receive';

  @override
  void dispose() {
    _supplierName.dispose();
    _supplierPhone.dispose();
    _note.dispose();
    for (final l in _lines) {
      l.qty.dispose();
      l.cost.dispose();
    }
    super.dispose();
  }

  void _addProduct(ProductEntity p) {
    if (p.currencyCode != widget.currencyCode) {
      CaveToast.show(
        context,
        AppLocalizations.of(context).tr('purchaseReconciliation'),
      );
      return;
    }
    setState(
      () => _lines.add(
        _Line(
          PurchaseItem(
            productId: p.cloudId ?? '',
            localId: p.id,
            name: p.name,
            qty: 0,
            unitCost: p.costPrice,
          ),
        ),
      ),
    );
  }

  void _done(bool receiveNow) {
    final items = cleanPurchaseItems(_lines.map((l) => l.value));
    if (items.isEmpty) return;
    Navigator.pop(
      context,
      _EditorResult(
        _supplierName.text,
        _supplierPhone.text,
        items,
        _note.text,
        receiveNow,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final total = purchaseTotal(
      cleanPurchaseItems(_lines.map((l) => l.value)),
      decimalPlaces: widget.decimalPlaces,
    );
    final numbers = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))];
    const border = OutlineInputBorder();
    return AlertDialog(
      title: Text(
        t.tr(switch (widget.mode) {
          'receive' => 'purchasesReceiveTitle',
          'quick' => 'purchasesReceiveStock',
          _ =>
            widget.purchase == null
                ? 'purchasesNewOrder'
                : 'purchasesEditOrder',
        }),
      ),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_receiving)
                Card(
                  color: Theme.of(
                    context,
                  ).colorScheme.secondaryContainer.withValues(alpha: 0.5),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(t.tr('purchasesReceiveHelp')),
                  ),
                )
              else
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: Autocomplete<({String name, String phone})>(
                        initialValue: TextEditingValue(
                          text: _supplierName.text,
                        ),
                        optionsBuilder:
                            (v) => widget.suppliers.where(
                              (s) => s.name.toLowerCase().contains(
                                v.text.toLowerCase(),
                              ),
                            ),
                        displayStringForOption: (s) => s.name,
                        onSelected: (s) {
                          _supplierName.text = s.name;
                          _supplierPhone.text = s.phone;
                        },
                        fieldViewBuilder:
                            (c, controller, focus, onSubmit) => TextField(
                              controller: controller,
                              focusNode: focus,
                              onChanged: (v) => _supplierName.text = v,
                              decoration: InputDecoration(
                                labelText: t.tr('purchasesSupplier'),
                                border: border,
                              ),
                            ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _supplierPhone,
                        textDirection: TextDirection.ltr,
                        decoration: InputDecoration(
                          labelText: t.tr('purchasesSupplierPhone'),
                          border: border,
                        ),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 16),
              Text(
                t.tr('purchasesItems'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              for (final l in _lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Expanded(flex: 3, child: Text(l.item.name)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: l.qty,
                          textDirection: TextDirection.ltr,
                          inputFormatters: numbers,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: t.tr('purchasesQty'),
                            isDense: true,
                            border: border,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: l.cost,
                          textDirection: TextDirection.ltr,
                          inputFormatters: numbers,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: t.tr('purchasesUnitCost'),
                            isDense: true,
                            border: border,
                          ),
                        ),
                      ),
                      if (!_receiving)
                        IconButton(
                          tooltip: t.tr('delete'),
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() => _lines.remove(l)),
                        ),
                    ],
                  ),
                ),
              if (!_receiving)
                Autocomplete<ProductEntity>(
                  optionsBuilder:
                      (v) =>
                          v.text.isEmpty
                              ? const Iterable<ProductEntity>.empty()
                              : widget.products.where(
                                (p) =>
                                    p.name.toLowerCase().contains(
                                      v.text.toLowerCase(),
                                    ) ||
                                    p.barcode == v.text ||
                                    p.sku == v.text,
                              ),
                  displayStringForOption: (p) => p.name,
                  onSelected: _addProduct,
                  fieldViewBuilder:
                      (c, controller, focus, onSubmit) => TextField(
                        controller: controller,
                        focusNode: focus,
                        decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.add),
                          labelText: t.tr('purchasesAddItem'),
                          hintText: t.tr('purchasesSearchProduct'),
                          border: border,
                        ),
                        onSubmitted: (_) {
                          onSubmit();
                          controller.clear();
                        },
                      ),
                ),
              if (!_receiving) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _note,
                  decoration: InputDecoration(
                    labelText: t.tr('purchasesNote'),
                    border: border,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                '${t.tr('purchasesTotal')}: ${widget.money(total)}',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.tr('cancel')),
        ),
        if (widget.mode == 'order')
          OutlinedButton(
            onPressed: () => _done(false),
            child: Text(t.tr('purchasesSaveOrder')),
          ),
        if (widget.mode != 'order' || widget.purchase == null)
          FilledButton(
            onPressed: () => _done(true),
            child: Text(
              t.tr(
                _receiving ? 'purchasesConfirmReceive' : 'purchasesReceiveNow',
              ),
            ),
          ),
      ],
    );
  }
}
