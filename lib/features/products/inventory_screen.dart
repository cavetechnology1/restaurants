import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/inventory_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/sale_return_service.dart';
import 'package:url_launcher/url_launcher.dart';

class InventoryScreen extends ConsumerStatefulWidget {
  const InventoryScreen({super.key});
  @override
  ConsumerState<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends ConsumerState<InventoryScreen> {
  List<ProductEntity> _products = [];
  List<Map<String, Object?>> _history = [],
      _counts = [],
      _purchases = [],
      _sales = [],
      _returns = [],
      _catalog = [];
  bool _tracking = false,
      _linked = false,
      _busy = false,
      _reviewed = false,
      _ready = false;
  String? _error;
  int? _product;
  int _offset = 0;
  final _qty = TextEditingController(), _reason = TextEditingController();
  InventoryService get service =>
      InventoryService(ref.read(cloudSyncServiceProvider));
  int get actor => ref.read(currentUserProvider)!.id;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _qty.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    if (!mounted) return;
    try {
      final db = AppDatabase.instance.db;
      await InventoryService.requireActor(db, actor);
      final products = await ref.read(productServiceProvider).listProducts();
      final profile = await ref.read(shopServiceProvider).getProfile();
      final linked =
          await ref.read(cloudSyncServiceProvider).getLinkedShopId() != null;
      final history = await service.movements(
        actorId: actor,
        offset: more ? _offset + 100 : 0,
      );
      final counts = await db.rawQuery(
        "SELECT c.*,p.name FROM stock_count_intents c JOIN products p ON p.id=c.product_id WHERE c.status IN ('pending','conflict') ORDER BY c.created_at",
      );
      final purchases = await db.query(
        'purchases',
        where: "sync_status='pending'",
        orderBy: 'created_at',
      );
      final sales = await db.rawQuery(
        "SELECT o.*,s.conflict FROM orders o LEFT JOIN cloud_order_state s ON s.order_id=o.id WHERE (o.sync_status='pending' AND o.stock_applied=1) OR s.conflict IS NOT NULL ORDER BY o.created_at",
      );
      final catalog = await db.query(
        'products',
        columns: ['id', 'name'],
        where: "sync_status='pending'",
      );
      final returns = await db.rawQuery(
        '''SELECT s.id,s.status,s.error,o.receipt_number,s.local_applied
        FROM return_sync s JOIN orders o ON o.id=s.order_id WHERE s.canonical_id IS NULL AND s.status<>'cancelled'
        UNION ALL SELECT r.id,'pending',NULL,o.receipt_number,1 FROM sale_returns r
        JOIN orders o ON o.id=r.order_id LEFT JOIN return_sync s ON s.id=r.id WHERE s.id IS NULL''',
      );
      if (!mounted) return;
      setState(() {
        _products = products;
        _tracking = profile.trackStock;
        _linked = linked;
        _history = more ? [..._history, ...history] : history;
        _offset = more ? _offset + 100 : 0;
        _counts = counts;
        _purchases = purchases;
        _sales = sales;
        _catalog = catalog;
        _returns = returns;
        if (_product != null && !_products.any((p) => p.id == _product)) {
          _product = null;
        }
        _ready = true;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _ready = true;
        });
      }
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      ref.invalidate(productListProvider);
      ref.invalidate(shopProfileProvider);
    } catch (e) {
      debugPrint('[Inventory] action failed: $e');
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) await _load();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _count({bool reconcile = false}) async {
    final quantity = double.tryParse(_qty.text);
    if (_product == null ||
        quantity == null ||
        !quantity.isFinite ||
        quantity < 0 ||
        _reason.text.trim().isEmpty) {
      setState(() => _error = 'INVENTORY_INVALID_COUNT');
      return;
    }
    final t = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr(reconcile ? 'invRecount' : 'invSaveCount')),
            content: Text(
              '${_products.firstWhere((p) => p.id == _product).name}\n${t.tr('stock')}: $quantity\n${_reason.text.trim()}\n\n${t.tr('invCountConfirm')}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.tr('confirm')),
              ),
            ],
          ),
    );
    if (confirmed != true) return;
    await _run(() async {
      if (reconcile) {
        await service.recount(
          actorId: actor,
          productId: _product!,
          quantity: quantity,
          reason: _reason.text,
        );
      } else {
        await service.count(
          actorId: actor,
          productId: _product!,
          quantity: quantity,
          reason: _reason.text,
        );
      }
      _reason.clear();
    });
  }

  Future<void> _resolveReturn(String operationId) async {
    final t = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('returnResolveAction')),
            content: Text(t.tr('returnResolve')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.tr('confirm')),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;
    await _run(
      () => SaleReturnService(
        cloud: ref.read(cloudSyncServiceProvider),
      ).resolvePending(operationId: operationId, actorId: actor),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    String label(Object? value) =>
        t.tr('inv_$value') == 'inv_$value' ? '$value' : t.tr('inv_$value');
    final errorKey = switch (_error) {
      final String e when e.contains('INVENTORY_CLOUD_MANAGED') =>
        'invCloudManaged',
      final String e when e.contains('INVENTORY_INVALID_COUNT') =>
        'invInvalidCount',
      final String e when e.contains('INVENTORY_COUNTS_REVIEW_REQUIRED') =>
        'invReviewCounts',
      final String e when e.contains('INVENTORY_RECONCILE_PENDING_FIRST') =>
        'invPendingFirst',
      final String e when e.contains('INVENTORY_SYNC_REQUIRED') =>
        'invRefreshRequired',
      _ => 'invActionFailed',
    };
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(t.tr('inventory')),
          bottom: TabBar(
            tabs: [
              Tab(text: t.tr('invSetup')),
              Tab(text: t.tr('invHistory')),
              Tab(text: t.tr('invSync')),
            ],
          ),
        ),
        body:
            !_ready
                ? const Center(child: CircularProgressIndicator())
                : Column(
                  children: [
                    if (_busy) const LinearProgressIndicator(),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(t.tr(errorKey)),
                      ),
                    Expanded(
                      child: TabBarView(
                        children: [
                          ListView(
                            padding: const EdgeInsets.all(24),
                            children: [
                              ListTile(
                                leading: Icon(
                                  _tracking
                                      ? Icons.inventory
                                      : Icons.inventory_2_outlined,
                                ),
                                title: Text(
                                  t.tr(
                                    _tracking
                                        ? 'invTrackingOn'
                                        : 'invTrackingOff',
                                  ),
                                ),
                                subtitle: Text(
                                  t.tr(
                                    _linked
                                        ? (PosProductBoundary.legacyShopsEnabled
                                            ? 'invCloudManaged'
                                            : 'invLegacyRetained')
                                        : 'invLocalSetup',
                                  ),
                                ),
                              ),
                              if (_linked &&
                                  PosProductBoundary.legacyShopsEnabled)
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    OutlinedButton(
                                      onPressed:
                                          () => launchUrl(
                                            Uri.parse(
                                              'https://disabled.invalid',
                                            ),
                                            mode:
                                                LaunchMode.externalApplication,
                                          ),
                                      child: Text(t.tr('invOpenShop')),
                                    ),
                                    OutlinedButton(
                                      onPressed:
                                          _busy
                                              ? null
                                              : () => _run(() async {
                                                final r =
                                                    await ref
                                                        .read(
                                                          cloudSyncServiceProvider,
                                                        )
                                                        .syncShopProfile();
                                                if (!r.success) {
                                                  throw StateError(
                                                    'INVENTORY_SYNC_REQUIRED',
                                                  );
                                                }
                                              }),
                                      child: Text(t.tr('refresh')),
                                    ),
                                  ],
                                )
                              else if (!_linked) ...[
                                CheckboxListTile(
                                  value: _reviewed,
                                  onChanged:
                                      _busy
                                          ? null
                                          : (v) => setState(
                                            () => _reviewed = v ?? false,
                                          ),
                                  title: Text(t.tr('invReviewCounts')),
                                ),
                                SwitchListTile(
                                  value: _tracking,
                                  title: Text(t.tr('invTrackingSwitch')),
                                  onChanged:
                                      _busy
                                          ? null
                                          : (value) => _run(
                                            () =>
                                                service.configureLocalTracking(
                                                  actorId: actor,
                                                  enabled: value,
                                                  reviewed: _reviewed,
                                                ),
                                          ),
                                ),
                              ],
                              const Divider(),
                              Text(t.tr('invCountGuide')),
                              const SizedBox(height: 16),
                              DropdownButtonFormField<int>(
                                key: ValueKey(
                                  'count-$_product-${_products.length}',
                                ),
                                initialValue: _product,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  labelText: t.tr('product'),
                                ),
                                items: [
                                  for (final p in _products)
                                    DropdownMenuItem(
                                      value: p.id,
                                      child: Text(
                                        '${p.name} (${p.stockQty})',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                                onChanged:
                                    _busy
                                        ? null
                                        : (v) => setState(() {
                                          _product = v;
                                          _qty.text =
                                              _products
                                                  .firstWhere((p) => p.id == v)
                                                  .stockQty
                                                  .toString();
                                        }),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _qty,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: InputDecoration(
                                  labelText: t.tr('invPhysicalCount'),
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _reason,
                                decoration: InputDecoration(
                                  labelText: t.tr('invReason'),
                                ),
                              ),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  FilledButton(
                                    onPressed:
                                        _busy ||
                                                (_linked &&
                                                    !PosProductBoundary
                                                        .legacyShopsEnabled)
                                            ? null
                                            : () => _count(),
                                    child: Text(t.tr('invSaveCount')),
                                  ),
                                  if (_linked &&
                                      PosProductBoundary.legacyShopsEnabled)
                                    OutlinedButton(
                                      onPressed:
                                          _busy
                                              ? null
                                              : () => _count(reconcile: true),
                                      child: Text(t.tr('invRecount')),
                                    ),
                                ],
                              ),
                            ],
                          ),
                          ListView(
                            padding: const EdgeInsets.all(24),
                            children: [
                              Text(t.tr('invHistoryStart')),
                              for (final m in _history)
                                Card(
                                  child: ListTile(
                                    title: Text(
                                      '${m['product_name']} · ${label(m['kind'])} · ${m['delta']}',
                                    ),
                                    subtitle: Text(
                                      '${m['created_at']}\n${m['before_qty'] ?? '—'} → ${m['after_qty']} · ${m['actor_name'] ?? t.tr('invSystem')}\n${label(m['reason'])}${m['reference'] == null ? '' : ' · #${m['reference']}'}',
                                    ),
                                    isThreeLine: true,
                                  ),
                                ),
                              if (_history.isEmpty) Text(t.tr('invNoHistory')),
                              if (_history.length >= _offset + 100)
                                OutlinedButton(
                                  onPressed:
                                      _busy ? null : () => _load(more: true),
                                  child: Text(t.tr('invMore')),
                                ),
                            ],
                          ),
                          ListView(
                            padding: const EdgeInsets.all(24),
                            children: [
                              Text(t.tr('invSyncGuide')),
                              for (final r in _returns)
                                ListTile(
                                  title: Text(
                                    '${t.tr('returnTitle')} · ${r['receipt_number']} · ${label(r['status'])}',
                                  ),
                                  subtitle: Text(
                                    '${r['id']}\n${t.tr('returnPending')}${r['error'] == null ? '' : '\n${r['error']}'}',
                                  ),
                                  trailing:
                                      r['local_applied'] == 0 &&
                                              ref
                                                      .read(currentUserProvider)
                                                      ?.role ==
                                                  'owner'
                                          ? TextButton(
                                            onPressed:
                                                _busy
                                                    ? null
                                                    : () => _resolveReturn(
                                                      r['id'] as String,
                                                    ),
                                            child: Text(
                                              t.tr('returnResolveAction'),
                                            ),
                                          )
                                          : null,
                                ),
                              for (final c in _counts)
                                ListTile(
                                  title: Text(
                                    '${c['name']} · ${label(c['status'] == 'pending' && c['error'] != null ? 'failed' : c['status'])}',
                                  ),
                                  subtitle: Text(
                                    '${t.tr('invPhysicalCount')}: ${c['quantity']} · ${c['operation_id']}\n${t.tr(c['status'] == 'conflict'
                                        ? 'invConflictHelp'
                                        : c['error'] == null
                                        ? 'invPendingHelp'
                                        : 'invFailedHelp')}',
                                  ),
                                ),
                              for (final p in _purchases)
                                ListTile(
                                  title: Text(
                                    '${t.tr('purchasesTitle')} #${p['id']} · ${label(p['sync_error'] ?? 'pending')}',
                                  ),
                                  subtitle: Text(
                                    '${p['supplier_name']} · ${label(p['status'])}',
                                  ),
                                ),
                              for (final sale in _sales)
                                ListTile(
                                  title: Text(
                                    '${t.tr('receipt')} ${sale['receipt_number']} · ${label(sale['conflict'] == null ? 'pending' : 'conflict')}',
                                  ),
                                  subtitle: Text(
                                    t.tr(
                                      sale['conflict'] == null
                                          ? 'invPendingHelp'
                                          : 'invConflictHelp',
                                    ),
                                  ),
                                ),
                              for (final product in _catalog)
                                ListTile(
                                  title: Text(
                                    '${product['name']} · ${t.tr('inv_pending')}',
                                  ),
                                  subtitle: Text(t.tr('invCatalogPending')),
                                ),
                              if (_counts.isEmpty &&
                                  _purchases.isEmpty &&
                                  _sales.isEmpty &&
                                  _catalog.isEmpty &&
                                  _returns.isEmpty)
                                Text(t.tr('invNoPending')),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 8,
                                children: [
                                  OutlinedButton(
                                    onPressed: _busy ? null : () => _load(),
                                    child: Text(t.tr('refresh')),
                                  ),
                                  FilledButton(
                                    onPressed:
                                        _busy ||
                                                !_linked ||
                                                !PosProductBoundary
                                                    .legacyShopsEnabled
                                            ? null
                                            : () => _run(() async {
                                              final cloud = ref.read(
                                                cloudSyncServiceProvider,
                                              );
                                              if (!await cloud
                                                  .isSyncEnabled()) {
                                                throw StateError(
                                                  'INVENTORY_SYNC_REQUIRED',
                                                );
                                              }
                                              final sales =
                                                  await cloud
                                                      .retryPendingOrders();
                                              final products =
                                                  await cloud
                                                      .pushAllLocalProductEdits();
                                              final purchases =
                                                  await cloud
                                                      .pushAllLocalPurchases();
                                              await cloud.syncOrdersFromCloud();
                                              final returns =
                                                  await cloud.syncSaleReturns();
                                              await cloud
                                                  .syncProductsFromCloud();
                                              if (!sales.success ||
                                                  !products.success ||
                                                  !purchases.success ||
                                                  !returns.success) {
                                                throw StateError(
                                                  'INVENTORY_SYNC_REQUIRED',
                                                );
                                              }
                                            }),
                                    child: Text(t.tr('invRetrySafe')),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
      ),
    );
  }
}
