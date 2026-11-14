import 'ingredient_checkout_settings_screen.dart';
import 'product_stock_config_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../core/models/restaurant_ingredient.dart';
import '../../core/providers/providers.dart';
import 'ingredient_inventory_provider.dart';
import 'disposition_review_screen.dart';

String ingredientText(BuildContext c, String en, String ar) =>
    Localizations.localeOf(c).languageCode == 'ar' ? ar : en;

/// Content-only screen; parent router supplies the application shell.
class IngredientInventoryScreen extends ConsumerStatefulWidget {
  const IngredientInventoryScreen({super.key});
  @override
  ConsumerState<IngredientInventoryScreen> createState() =>
      _IngredientInventoryScreenState();
}

class _IngredientInventoryScreenState
    extends ConsumerState<IngredientInventoryScreen> {
  IngredientInventoryData? _data;
  bool _loading = false;
  String? _error;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  Future<void> _load() async {
    if (!mounted || !ref.read(ingredientInventoryPermissionProvider)) return;
    final actor = ref.read(currentUserProvider);
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await ref.read(ingredientInventoryRepositoryProvider).load();
      if (!mounted ||
          generation != _generation ||
          !identical(actor, ref.read(currentUserProvider))) {
        return;
      }
      setState(() => _data = data);
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = ingredientText(
                context,
                'Unable to load. Retry.',
                'تعذر التحميل. أعد المحاولة.',
              ),
        );
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _edit(String kind, [Map<String, Object?>? item]) async {
    if (!ref.read(ingredientInventoryPermissionProvider) || _data == null) {
      return;
    }
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _IngredientEditor(kind: kind, data: _data!, item: item),
    );
    if (changed == true && mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final allowed = ref.watch(ingredientInventoryPermissionProvider);
    ref.listen(currentUserProvider, (previous, next) {
      _generation++;
      _data = null;
      if (mounted) Future.microtask(_load);
    });
    if (!allowed) {
      return Center(
        child: Text(
          ingredientText(
            context,
            'Manager access required',
            'يلزم وصول المدير',
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          ingredientText(context, 'Ingredients & recipes', 'المكونات والوصفات'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 12),
        Text(
          ingredientText(
            context,
            'Local inventory only. Automatic sale deduction and return restocking are OFF. Recipes specify ingredients for ONE product unit.',
            'مخزون محلي فقط. الخصم التلقائي عند البيع وإعادة التخزين عند الإرجاع معطّلان. الوصفة تحدد مكونات وحدة واحدة من المنتج.',
          ),
        ),
        const SizedBox(height: 16),
        TextButton(
          onPressed:
              () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder:
                      (_) => Scaffold(
                        appBar: AppBar(
                          title: Text(
                            ingredientText(
                              context,
                              'Checkout preference',
                              'تفضيل الدفع',
                            ),
                          ),
                        ),
                        body: const IngredientCheckoutSettingsScreen(),
                      ),
                ),
              ),
          child: Text(
            ingredientText(
              context,
              'Checkout preference and recovery',
              'تفضيل الدفع والمراجعة',
            ),
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed: _data == null ? null : () => _edit('create'),
              child: Text(
                ingredientText(context, 'New ingredient', 'مكوّن جديد'),
              ),
            ),
            OutlinedButton(
              onPressed:
                  _data == null ||
                          _data!.ingredients.isEmpty ||
                          _data!.products.isEmpty
                      ? null
                      : () => _edit('recipe'),
              child: Text(
                ingredientText(
                  context,
                  'New recipe version',
                  'نسخة وصفة جديدة',
                ),
              ),
            ),
            IconButton(
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
              tooltip: ingredientText(context, 'Refresh', 'تحديث'),
            ),
          ],
        ),
        TextButton(
          onPressed:
              () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder:
                      (_) => Scaffold(
                        appBar: AppBar(
                          title: Text(
                            ingredientText(
                              context,
                              'Product stock source',
                              'مصدر مخزون المنتج',
                            ),
                          ),
                        ),
                        body: const ProductStockConfigScreen(),
                      ),
                ),
              ),
          child: Text(
            ingredientText(
              context,
              'Product stock source',
              'مصدر مخزون المنتج',
            ),
          ),
        ),
        TextButton(
          onPressed:
              () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder:
                      (_) => Scaffold(
                        appBar: AppBar(
                          title: Text(
                            ingredientText(
                              context,
                              'Preparation review',
                              'مراجعة التحضير',
                            ),
                          ),
                        ),
                        body: const DispositionReviewScreen(),
                      ),
                ),
              ),
          child: Text(
            ingredientText(context, 'Preparation review', 'مراجعة التحضير'),
          ),
        ),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        for (final item in _data?.ingredients ?? <Map<String, Object?>>[])
          Card(
            child: ListTile(
              title: Text(item['name'] as String),
              subtitle: Text(
                '${ingredientDecimal(item['balance_micro'] as int)} ${item['base_unit']}',
              ),
              trailing: IconButton(
                icon: const Icon(Icons.edit_note),
                tooltip: ingredientText(
                  context,
                  'Record movement',
                  'تسجيل حركة',
                ),
                onPressed: () => _edit('movement', item),
              ),
            ),
          ),
        ExpansionTile(
          title: Text(
            ingredientText(
              context,
              'Latest 100 manual movements',
              'آخر ١٠٠ حركة يدوية',
            ),
          ),
          children: [
            for (final movement in _data?.movements ?? <Map<String, Object?>>[])
              ListTile(
                title: Text(
                  '${movement['name']}: ${ingredientDecimal(movement['delta_micro'] as int)} ${movement['base_unit']}',
                ),
                subtitle: Text(
                  '${ingredientText(context, movement['reason'] as String, const {'opening': 'رصيد افتتاحي', 'adjustment': 'تسوية', 'waste': 'هدر', 'reversal': 'عكس تصحيحي'}[movement['reason']] ?? movement['reason'] as String)} · ${movement['created_at']}\n${movement['source_reference']}',
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          ingredientText(
            context,
            'Saved immutable recipe versions',
            'نسخ الوصفات المحفوظة غير القابلة للتعديل',
          ),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        for (final recipe in _data?.recipes ?? <Map<String, Object?>>[])
          ExpansionTile(
            title: Text(
              '${_data!.products.where((p) => p['id'] == recipe['product_id']).map((p) => p['name']).firstOrNull ?? recipe['product_id']} · v${recipe['version']}',
            ),
            children: [
              for (final line in _data!.lines.where(
                (l) => l['recipe_id'] == recipe['id'],
              ))
                ListTile(
                  title: Text(
                    '${line["name"]}: ${ingredientDecimal(line["quantity_micro"] as int)} ${line["base_unit"]}',
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class _IngredientEditor extends ConsumerStatefulWidget {
  const _IngredientEditor({required this.kind, required this.data, this.item});
  final String kind;
  final IngredientInventoryData data;
  final Map<String, Object?>? item;
  @override
  ConsumerState<_IngredientEditor> createState() => _IngredientEditorState();
}

class _IngredientEditorState extends ConsumerState<_IngredientEditor> {
  final _name = TextEditingController(),
      _amount = TextEditingController(),
      _note = TextEditingController();
  final _quantities = <String, TextEditingController>{};
  IngredientMeasure _measure = IngredientMeasure.mass;
  IngredientUnit _unit = IngredientUnit.gram;
  IngredientMovementReason _reason = IngredientMovementReason.opening;
  int? _product;
  bool _busy = false;
  String? _error;
  final _key = const Uuid().v4();
  late final Object? _actor;
  @override
  void initState() {
    super.initState();
    _actor = ref.read(currentUserProvider);
    _product = widget.data.products.firstOrNull?['id'] as int?;
    if (widget.item != null) {
      _measure = IngredientMeasure.values.singleWhere(
        (v) => v.baseUnit == widget.item!['base_unit'],
      );
      _unit = IngredientUnit.values.firstWhere((v) => v.measure == _measure);
    }
    for (final i in widget.data.ingredients) {
      _quantities[i['id'] as String] = TextEditingController();
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    _note.dispose();
    for (final c in _quantities.values) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _authorized =>
      ref.read(ingredientInventoryPermissionProvider) &&
      identical(_actor, ref.read(currentUserProvider));
  Future<void> _save() async {
    if (_busy || !_authorized) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(ingredientInventoryRepositoryProvider);
      if (widget.kind == 'create') {
        if (_name.text.trim().isEmpty) throw ArgumentError();
        await repo.create(_name.text.trim(), _measure);
      } else if (widget.kind == 'movement') {
        final q = IngredientQuantity.parse(_amount.text, _unit);
        if (_note.text.trim().isEmpty) throw ArgumentError();
        await repo.movement(
          widget.item!['id'] as String,
          q,
          _reason,
          'operator:${ref.read(currentUserProvider)!.id}; ${_note.text.trim()}',
          _key,
        );
      } else {
        final lines = <IngredientRecipeLine>[];
        for (final item in widget.data.ingredients) {
          final raw = _quantities[item['id']]!.text;
          if (raw.isEmpty) continue;
          final measure = IngredientMeasure.values.singleWhere(
            (v) => v.baseUnit == item['base_unit'],
          );
          lines.add(
            IngredientRecipeLine(
              ingredientId: item['id'] as String,
              quantity: IngredientQuantity.parse(
                raw,
                IngredientUnit.values.firstWhere((v) => v.measure == measure),
              ),
            ),
          );
        }
        if (lines.isEmpty || _product == null) throw ArgumentError();
        await repo.recipe(_product!, lines);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = ingredientText(
                context,
                'Not saved. Check quantity, direction, available balance and reason. Use decimals with up to 6 places.',
                'لم يتم الحفظ. تحقق من الكمية والاتجاه والرصيد والسبب. استخدم أرقاماً عشرية حتى ٦ خانات.',
              ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentUserProvider);
    ref.watch(ingredientInventoryPermissionProvider);
    String text(String en, String ar) => ingredientText(context, en, ar);
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(
          widget.kind == 'create'
              ? text('New ingredient', 'مكوّن جديد')
              : widget.kind == 'recipe'
              ? text('New recipe version', 'نسخة وصفة جديدة')
              : text('Record movement', 'تسجيل حركة'),
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!_authorized)
                  Text(
                    text(
                      'Session changed. Cancel and sign in again.',
                      'تغيرت الجلسة. ألغِ وسجّل الدخول مجدداً.',
                    ),
                  ),
                if (widget.kind == 'create') ...[
                  TextField(
                    controller: _name,
                    enabled: !_busy,
                    decoration: InputDecoration(
                      labelText: text('Name', 'الاسم'),
                    ),
                  ),
                  DropdownButtonFormField<IngredientMeasure>(
                    initialValue: _measure,
                    isExpanded: true,
                    items:
                        IngredientMeasure.values
                            .map(
                              (v) => DropdownMenuItem(
                                value: v,
                                child: Text(v.baseUnit),
                              ),
                            )
                            .toList(),
                    onChanged:
                        _busy ? null : (v) => setState(() => _measure = v!),
                  ),
                ] else if (widget.kind == 'movement') ...[
                  Text(widget.item!['name'] as String),
                  DropdownButtonFormField<IngredientMovementReason>(
                    initialValue: _reason,
                    isExpanded: true,
                    items:
                        [
                              IngredientMovementReason.opening,
                              IngredientMovementReason.adjustment,
                              IngredientMovementReason.waste,
                            ]
                            .map(
                              (v) => DropdownMenuItem(
                                value: v,
                                child: Text(
                                  v == IngredientMovementReason.opening
                                      ? text('Opening (+)', 'رصيد افتتاحي (+)')
                                      : v == IngredientMovementReason.waste
                                      ? text('Waste (−)', 'هدر (−)')
                                      : text('Adjustment (+/−)', 'تسوية (+/−)'),
                                ),
                              ),
                            )
                            .toList(),
                    onChanged:
                        _busy ? null : (v) => setState(() => _reason = v!),
                  ),
                  TextField(
                    controller: _amount,
                    enabled: !_busy,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      labelText: text('Signed quantity', 'الكمية مع الإشارة'),
                    ),
                  ),
                  DropdownButtonFormField<IngredientUnit>(
                    initialValue: _unit,
                    isExpanded: true,
                    items:
                        IngredientUnit.values
                            .where((v) => v.measure == _measure)
                            .map(
                              (v) => DropdownMenuItem(
                                value: v,
                                child: Text(
                                  v == IngredientUnit.kilogram
                                      ? 'kg'
                                      : v == IngredientUnit.litre
                                      ? 'L'
                                      : v.measure.baseUnit,
                                ),
                              ),
                            )
                            .toList(),
                    onChanged: _busy ? null : (v) => setState(() => _unit = v!),
                  ),
                  TextField(
                    controller: _note,
                    maxLength: 150,
                    enabled: !_busy,
                    decoration: InputDecoration(
                      labelText: text(
                        'Reason / reference (required)',
                        'السبب / المرجع (مطلوب)',
                      ),
                    ),
                  ),
                ] else ...[
                  Text(
                    text(
                      'Per ONE product unit. Blank ingredients are excluded. Saving creates a new version, never replaces an old one.',
                      'لكل وحدة واحدة من المنتج. تُستبعد المكونات الفارغة. الحفظ ينشئ نسخة جديدة ولا يستبدل النسخة السابقة.',
                    ),
                  ),
                  DropdownButtonFormField<int>(
                    initialValue: _product,
                    isExpanded: true,
                    items:
                        widget.data.products
                            .map(
                              (p) => DropdownMenuItem(
                                value: p['id'] as int,
                                child: Text(
                                  p['name'] as String,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                    onChanged:
                        _busy ? null : (v) => setState(() => _product = v),
                  ),
                  for (final item in widget.data.ingredients)
                    TextField(
                      controller: _quantities[item['id']],
                      enabled: !_busy,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: '${item['name']} (${item['base_unit']})',
                      ),
                    ),
                ],
                const SizedBox(height: 12),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (_busy) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context, false),
            child: Text(text('Cancel', 'إلغاء')),
          ),
          FilledButton(
            onPressed: _busy || !_authorized ? null : _save,
            child: Text(text('Save', 'حفظ')),
          ),
        ],
      ),
    );
  }
}
