import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/auth/permissions.dart';
import '../../core/database/app_database.dart';
import '../../core/models/entities.dart';
import '../../core/providers/providers.dart';
import '../../core/services/order_stock_provenance.dart';
import '../../core/services/product_stock_config.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

final productStockConfigProvider = Provider<ProductStockConfig>(
  (ref) => ProductStockConfig(AppDatabase.instance.db),
);

class ProductStockConfigScreen extends ConsumerWidget {
  const ProductStockConfigScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actor = ref.watch(currentUserProvider);
    if (actor == null || !roleCan(actor.role, Permission.manageCatalog)) {
      return Center(
        child: Text(
          ingredientText(
            context,
            'Owner or manager access required',
            'يلزم حساب المالك أو المدير',
          ),
        ),
      );
    }
    // Replacing a session destroys its draft and pending privileged view.
    return _StockEditor(key: ObjectKey(actor), actor: actor);
  }
}

class _StockEditor extends ConsumerStatefulWidget {
  const _StockEditor({super.key, required this.actor});
  final UserSession actor;
  @override
  ConsumerState<_StockEditor> createState() => _StockEditorState();
}

class _StockEditorState extends ConsumerState<_StockEditor> {
  List<Map<String, Object?>> products = [], recipes = [];
  int? product;
  OrderStockSource? source;
  String? recipe;
  bool busy = false;
  String? status;
  int generation = 0;
  bool get same => identical(widget.actor, ref.read(currentUserProvider));
  @override
  void initState() {
    super.initState();
    Future.microtask(load);
  }

  Future<void> load() async {
    if (!mounted || !same) return;
    final run = ++generation;
    setState(() {
      busy = true;
      status = null;
    });
    try {
      final service = ref.read(productStockConfigProvider);
      final p = await service.list(widget.actor.id);
      final r = await service.listRecipes(widget.actor.id);
      if (!mounted || !same || run != generation) return;
      setState(() {
        products = p;
        recipes = r;
        product = null;
        source = null;
        recipe = null;
      });
    } catch (_) {
      if (mounted && same && run == generation) {
        setState(() => status = 'error');
      }
    } finally {
      if (mounted && same && run == generation) setState(() => busy = false);
    }
  }

  void selectProduct(int? id) {
    final row = products.where((p) => p['id'] == id).single;
    setState(() {
      product = id;
      source =
          OrderStockSource.values
              .where((value) => value.name == row['source'])
              .firstOrNull;
      recipe =
          recipes.any(
                (r) =>
                    r['id'] == row['recipe_version_id'] &&
                    r['product_id'] == id,
              )
              ? row['recipe_version_id'] as String?
              : null;
      status = row['source'] != null && source == null ? 'error' : null;
    });
  }

  Future<void> save() async {
    if (busy || !same || product == null || source == null) return;
    final id = product!;
    final selection = OrderStockSelection(
      source!,
      recipeVersionId: source == OrderStockSource.recipe ? recipe : null,
    );
    setState(() {
      busy = true;
      status = null;
    });
    try {
      await ref
          .read(productStockConfigProvider)
          .save(actorId: widget.actor.id, productId: id, selection: selection);
      if (!mounted || !same) return;
      await load();
      if (mounted && same) setState(() => status = 'saved');
    } catch (_) {
      if (mounted && same) setState(() => status = 'error');
    } finally {
      if (mounted && same) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String en, String ar) => ingredientText(context, en, ar);
    final versions = recipes.where((r) => r['product_id'] == product).toList();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          t('Product stock source', 'مصدر مخزون المنتج'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 12),
        Text(
          t(
            'Configuration only: automatic ingredient checkout remains OFF. Changes apply to future requests, never to recorded sales or pending payments.',
            'إعداد فقط: الدفع مع المكونات ما زال معطلاً. التغييرات للطلبات القادمة، ولا تغيّر المبيعات المسجلة أو الدفعات المعلقة.',
          ),
        ),
        const SizedBox(height: 12),
        Text(
          t(
            'Products without a selection keep the shop stock setting: finished stock when tracking is on, otherwise untracked. A recipe is never inferred.',
            'المنتجات دون اختيار تتبع إعداد المتجر: مخزون المنتج عند تفعيل التتبع، وإلا دون تتبع. لا تُختار وصفة تلقائياً.',
          ),
        ),
        const SizedBox(height: 20),
        if (busy) const LinearProgressIndicator(),
        DropdownButtonFormField<int>(
          key: ValueKey('product-$product'),
          initialValue: product,
          isExpanded: true,
          decoration: InputDecoration(labelText: t('Product', 'المنتج')),
          items: [
            for (final p in products)
              DropdownMenuItem(
                value: p['id'] as int,
                child: Text(
                  p['name'] as String,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: busy ? null : selectProduct,
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<OrderStockSource>(
          key: ValueKey('source-$product-$source'),
          initialValue: source,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: t('Explicit stock source', 'مصدر المخزون المحدد'),
          ),
          items: [
            DropdownMenuItem(
              value: OrderStockSource.recipe,
              child: Text(t('Recipe ingredients', 'مكونات الوصفة')),
            ),
            DropdownMenuItem(
              value: OrderStockSource.finished,
              child: Text(t('Finished product stock', 'مخزون المنتج')),
            ),
            DropdownMenuItem(
              value: OrderStockSource.untracked,
              child: Text(t('Untracked', 'دون تتبع')),
            ),
          ],
          onChanged:
              busy || product == null
                  ? null
                  : (v) => setState(() {
                    source = v;
                    recipe = null;
                    status = null;
                  }),
        ),
        if (source == OrderStockSource.recipe) ...[
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            key: ValueKey('recipe-$product-$recipe'),
            initialValue:
                versions.any((r) => r['id'] == recipe) ? recipe : null,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: t('Sealed recipe version', 'نسخة الوصفة المعتمدة'),
            ),
            items: [
              for (final r in versions)
                DropdownMenuItem(
                  value: r['id'] as String,
                  child: Text('${t('Version', 'نسخة')} ${r['version']}'),
                ),
            ],
            onChanged: busy ? null : (v) => setState(() => recipe = v),
          ),
          if (versions.isEmpty)
            Text(
              t(
                'Create a recipe for this product first.',
                'أنشئ وصفة لهذا المنتج أولاً.',
              ),
            ),
        ],
        const SizedBox(height: 20),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed:
                  busy ||
                          product == null ||
                          source == null ||
                          (source == OrderStockSource.recipe && recipe == null)
                      ? null
                      : save,
              child: Text(t('Save source', 'حفظ المصدر')),
            ),
            TextButton(
              onPressed: busy ? null : load,
              child: Text(t('Reload', 'إعادة التحميل')),
            ),
          ],
        ),
        if (status != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              status == 'saved'
                  ? t(
                    'Saved. Existing sales and pending requests are unchanged.',
                    'تم الحفظ. المبيعات والطلبات المعلقة لم تتغير.',
                  )
                  : t(
                    'Unable to complete. Check the session and recipe, then retry.',
                    'تعذر الإكمال. تحقق من الجلسة والوصفة ثم أعد المحاولة.',
                  ),
            ),
          ),
      ],
    );
  }
}
