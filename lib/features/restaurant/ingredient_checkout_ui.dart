import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/auth/permissions.dart';
import '../../core/models/entities.dart';
import '../../core/providers/providers.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

class IngredientRecipeChoice {
  const IngredientRecipeChoice({
    required this.productId,
    required this.recipeId,
    required this.version,
    required this.summary,
  });
  final int productId, version;
  final String recipeId, summary;
}

class IngredientCheckoutRecovery {
  const IngredientCheckoutRecovery({
    required this.requestKey,
    required this.userId,
    required this.amount,
    required this.currencyCode,
    required this.itemsSummary,
    this.tableNumber,
  });
  final String requestKey, amount, currencyCode, itemsSummary;
  final int userId;
  final String? tableNumber;
}

abstract class IngredientCheckoutUiAdapter {
  bool get enabled;
  Future<List<IngredientRecipeChoice>> recipes(Set<int> productIds);
  Future<IngredientCheckoutRecovery?> pending();
  Future<OrderEntity> resume({required String expectedRequestKey});
  Future<void> abandon({
    required String expectedRequestKey,
    required String reason,
  });
}

class DisabledIngredientCheckoutUiAdapter
    implements IngredientCheckoutUiAdapter {
  @override
  bool get enabled => false;
  @override
  Future<List<IngredientRecipeChoice>> recipes(Set<int> productIds) async =>
      throw StateError('Not qualified');
  @override
  Future<IngredientCheckoutRecovery?> pending() async =>
      throw StateError('Not qualified');
  @override
  Future<void> abandon({
    required String expectedRequestKey,
    required String reason,
  }) async => throw StateError('Not qualified');
  @override
  Future<OrderEntity> resume({required String expectedRequestKey}) async =>
      throw StateError('Not qualified');
}

final ingredientCheckoutUiAdapterProvider =
    Provider<IngredientCheckoutUiAdapter>(
      (ref) => DisabledIngredientCheckoutUiAdapter(),
    );

/// Deliberately not routed. Selection only: caller must freeze/validate all sale
/// inputs before preparing the durable request. No default recipe is guessed.
class IngredientRecipeSelectionDialog extends ConsumerStatefulWidget {
  const IngredientRecipeSelectionDialog({
    super.key,
    required this.products,
    this.pinnedRecipes,
  });
  final Map<int, String>? pinnedRecipes;
  final List<ProductEntity> products;
  @override
  ConsumerState<IngredientRecipeSelectionDialog> createState() =>
      _IngredientRecipeSelectionDialogState();
}

class _IngredientRecipeSelectionDialogState
    extends ConsumerState<IngredientRecipeSelectionDialog> {
  late final UserSession? _actor;
  List<IngredientRecipeChoice>? _choices;
  String? _error;
  bool _submitting = false, _loadingChoices = false;
  int _choiceGeneration = 0;
  final _selected = <int, String>{};
  bool get _allowed =>
      ref.read(ingredientCheckoutUiAdapterProvider).enabled &&
      identical(_actor, ref.read(currentUserProvider)) &&
      roleCan(_actor?.role, Permission.sell);
  @override
  void initState() {
    super.initState();
    _actor = ref.read(currentUserProvider);
    Future.microtask(_load);
  }

  Future<void> _load() async {
    if (!mounted || !_allowed || _loadingChoices) return;
    final generation = ++_choiceGeneration;
    setState(() {
      _loadingChoices = true;
      _error = null;
      _choices = null;
    });
    try {
      final choices = await ref
          .read(ingredientCheckoutUiAdapterProvider)
          .recipes(widget.products.map((p) => p.id).toSet());
      if (!mounted || !_allowed || generation != _choiceGeneration) return;
      setState(() {
        _choices =
            widget.pinnedRecipes == null
                ? choices
                : choices
                    .where(
                      (c) => widget.pinnedRecipes![c.productId] == c.recipeId,
                    )
                    .toList();
        _error = null;
      });
    } catch (_) {
      if (mounted && generation == _choiceGeneration) {
        setState(() => _error = 'load');
      }
    } finally {
      if (mounted && generation == _choiceGeneration) {
        setState(() => _loadingChoices = false);
      }
    }
  }

  void _submit() {
    if (_submitting ||
        !_allowed ||
        widget.products.isEmpty ||
        widget.products.any((p) => !_selected.containsKey(p.id))) {
      return;
    }
    _submitting = true;
    Navigator.pop(context, Map<int, String>.unmodifiable(_selected));
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentUserProvider);
    ref.watch(ingredientCheckoutUiAdapterProvider);
    String t(String en, String ar) => ingredientText(context, en, ar);
    return AlertDialog(
      title: Text(t('Select exact recipes', 'اختيار الوصفات المحددة')),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                t(
                  'Automatic deduction remains disabled. Choose a sealed version for each product.',
                  'يبقى الخصم التلقائي معطلاً. اختر نسخة محفوظة لكل منتج.',
                ),
              ),
              if (!_allowed)
                Text(
                  t(
                    'Unavailable or session changed. Cancel.',
                    'غير متاح أو تغيرت الجلسة. ألغِ.',
                  ),
                )
              else if (_error != null)
                TextButton(
                  onPressed: _load,
                  child: Text(t('Retry loading', 'إعادة التحميل')),
                )
              else if (_choices == null)
                const LinearProgressIndicator()
              else
                for (final product
                    in {for (final p in widget.products) p.id: p}.values) ...[
                  const SizedBox(height: 16),
                  Text(
                    product.name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (!_choices!.any((c) => c.productId == product.id))
                    Text(
                      t('No sealed recipe available', 'لا توجد وصفة محفوظة'),
                    ),
                  for (final choice in _choices!.where(
                    (c) => c.productId == product.id,
                  ))
                    Card(
                      child: InkWell(
                        onTap:
                            _submitting
                                ? null
                                : () => setState(
                                  () => _selected[product.id] = choice.recipeId,
                                ),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                _selected[product.id] == choice.recipeId
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_off,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'v${choice.version}\n${choice.summary}',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('Cancel', 'إلغاء')),
        ),
        FilledButton(
          onPressed:
              _allowed &&
                      !_submitting &&
                      widget.products.isNotEmpty &&
                      widget.products.every((p) => _selected.containsKey(p.id))
                  ? _submit
                  : null,
          child: Text(t('Use selected versions', 'استخدام النسخ المحددة')),
        ),
      ],
    );
  }
}

/// No deletion/edit action. Explicit terminal review retains history. This panel
/// never prepares a new key. Adapter resume
/// must reauthorize the actor and reconcile the original durable request.
class IngredientCheckoutRecoveryPanel extends ConsumerStatefulWidget {
  const IngredientCheckoutRecoveryPanel({super.key, this.onResolved});
  final ValueChanged<OrderEntity>? onResolved;
  @override
  ConsumerState<IngredientCheckoutRecoveryPanel> createState() =>
      _IngredientCheckoutRecoveryPanelState();
}

class _IngredientCheckoutRecoveryPanelState
    extends ConsumerState<IngredientCheckoutRecoveryPanel> {
  IngredientCheckoutRecovery? _attempt;
  bool _loading = true, _busy = false, _reviewing = false;
  String? _error;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  bool get _canUse =>
      ref.read(ingredientCheckoutUiAdapterProvider).enabled &&
      roleCan(ref.read(currentUserProvider)?.role, Permission.sell);
  bool get _owner =>
      _canUse && _attempt?.userId == ref.read(currentUserProvider)?.id;
  Future<void> _load() async {
    if (!mounted) return;
    final generation = ++_generation;
    final actor = ref.read(currentUserProvider);
    if (!_canUse) {
      setState(() {
        _loading = false;
        _attempt = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _attempt = null;
    });
    try {
      final a = await ref.read(ingredientCheckoutUiAdapterProvider).pending();
      if (mounted &&
          generation == _generation &&
          identical(actor, ref.read(currentUserProvider))) {
        setState(() => _attempt = a);
      }
    } catch (_) {
      if (mounted && generation == _generation) setState(() => _error = 'load');
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _abandon() async {
    if (_busy || _reviewing || !_owner) return;
    final actor = ref.read(currentUserProvider);
    final key = _attempt!.requestKey;
    String reason = '';
    setState(() => _reviewing = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder:
            (ctx) => AlertDialog(
              title: Text(
                ingredientText(
                  ctx,
                  'Release uncommitted request?',
                  'تحرير الطلب غير المكتمل؟',
                ),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      ingredientText(
                        ctx,
                        'This preserves history and does not refund money or restore stock. If payment is uncertain, keep it pending and review.',
                        'يحفظ هذا الإجراء السجل ولا يعيد الأموال أو المخزون. إذا كانت حالة الدفع غير مؤكدة، احتفظ بالطلب للمراجعة.',
                      ),
                    ),
                    TextFormField(
                      onChanged: (value) => reason = value,
                      maxLength: 160,
                      decoration: InputDecoration(
                        labelText: ingredientText(ctx, 'Reason', 'السبب'),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(
                    ingredientText(ctx, 'Keep pending', 'إبقاء معلّقاً'),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(
                    ingredientText(ctx, 'Release request', 'تحرير الطلب'),
                  ),
                ),
              ],
            ),
      );
      if (confirmed != true || !mounted) return;
      if (!identical(actor, ref.read(currentUserProvider)) ||
          !_owner ||
          _attempt?.requestKey != key) {
        return;
      }
      if (reason.trim().isEmpty) throw ArgumentError('Reason required');
      setState(() => _busy = true);
      await ref
          .read(ingredientCheckoutUiAdapterProvider)
          .abandon(expectedRequestKey: key, reason: reason.trim());
      if (!mounted ||
          !identical(actor, ref.read(currentUserProvider)) ||
          _attempt?.requestKey != key) {
        return;
      }
      setState(() {
        _attempt = null;
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'abandon');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _reviewing = false;
        });
      }
    }
  }

  Future<void> _resume() async {
    if (_busy || _reviewing || !_owner) return;
    final actor = ref.read(currentUserProvider);
    final key = _attempt!.requestKey;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final receipt = await ref
          .read(ingredientCheckoutUiAdapterProvider)
          .resume(expectedRequestKey: key);
      if (!mounted ||
          !identical(actor, ref.read(currentUserProvider)) ||
          _attempt?.requestKey != key) {
        return;
      }
      setState(() => _attempt = null);
      widget.onResolved?.call(receipt);
    } catch (_) {
      if (mounted) setState(() => _error = 'resume');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentUserProvider);
    ref.watch(ingredientCheckoutUiAdapterProvider);
    ref.listen(currentUserProvider, (_, next) {
      _generation++;
      _attempt = null;
      Future.microtask(_load);
    });
    String t(String en, String ar) => ingredientText(context, en, ar);
    if (!_canUse) {
      return Text(
        t('Ingredient checkout unavailable', 'دفع المكونات غير متاح'),
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Pending checkout recovery', 'استعادة الدفع المعلّق'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (_loading || _busy) const LinearProgressIndicator(),
            if (_attempt != null && !_owner)
              Text(
                t(
                  'Only the original operator can resume. Do not start another checkout.',
                  'يمكن للمستخدم الأصلي فقط الاستئناف. لا تبدأ عملية دفع أخرى.',
                ),
              ),
            if (_owner) ...[
              Text('${t('Operator', 'المستخدم')}: ${_attempt!.userId}'),
              if (_attempt!.tableNumber != null)
                Text('${t('Table', 'الطاولة')}: ${_attempt!.tableNumber}'),
              Text('${_attempt!.amount} ${_attempt!.currencyCode}'),
              Text(_attempt!.itemsSummary),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy || _reviewing ? null : _resume,
                child: Text(
                  t(
                    'Retry / reconcile original checkout',
                    'إعادة المحاولة / مطابقة الدفع الأصلي',
                  ),
                ),
              ),
            ],
            if (_owner)
              TextButton(
                onPressed: _busy || _reviewing ? null : _abandon,
                child: Text(
                  t('Review uncommitted request', 'مراجعة الطلب غير المكتمل'),
                ),
              ),
            if (_error != null)
              Text(
                t(
                  'Recovery not completed. Original request retained.',
                  'لم تكتمل الاستعادة. تم الاحتفاظ بالطلب الأصلي.',
                ),
              ),
            if (!_loading && _attempt == null && _error == null)
              Text(t('No pending checkout', 'لا توجد عملية دفع معلّقة')),
            if (_error == 'load')
              TextButton(
                onPressed: _busy ? null : _load,
                child: Text(t('Retry loading', 'إعادة التحميل')),
              ),
          ],
        ),
      ),
    );
  }
}
