import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../core/auth/permissions.dart';
import '../../core/database/app_database.dart';
import '../../core/providers/providers.dart';
import '../../core/services/disposition_review_service.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

final dispositionReviewServiceProvider = Provider<DispositionReviewService>(
  (ref) => DispositionReviewService(AppDatabase.instance.db),
);

/// Content-only manager screen. No inventory, payment or refund actions.
class DispositionReviewScreen extends ConsumerStatefulWidget {
  const DispositionReviewScreen({super.key});
  @override
  ConsumerState<DispositionReviewScreen> createState() =>
      _DispositionReviewScreenState();
}

class _DispositionReviewScreenState
    extends ConsumerState<DispositionReviewScreen> {
  List<Map<String, Object?>> _items = [], _history = [];
  String? _error;
  Object? _loadedActor;
  int _generation = 0;
  bool _loading = false;
  Future<void> _load() async {
    if (!mounted) {
      return;
    }
    final generation = ++_generation;
    final actor = ref.read(currentUserProvider);
    if (actor == null || !roleCan(actor.role, Permission.manageCatalog)) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = ref.read(dispositionReviewServiceProvider);
      final items = await service.items(actor.id);
      final history = await service.history(actor.id);
      if (!mounted ||
          !identical(actor, ref.read(currentUserProvider)) ||
          generation != _generation) {
        return;
      }
      setState(() {
        _items = items;
        _history = history;
        _loadedActor = actor;
      });
    } catch (_) {
      if (mounted && identical(actor, ref.read(currentUserProvider))) {
        setState(() => _error = 'Unable to load reviews');
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  @override
  Widget build(BuildContext context) {
    final actor = ref.watch(currentUserProvider);
    String t(String en, String ar) => ingredientText(context, en, ar);
    if (actor == null || !roleCan(actor.role, Permission.manageCatalog)) {
      return Center(
        child: Text(
          t('Owner or manager access required', 'يلزم حساب المالك أو المدير'),
        ),
      );
    }
    String label(Object? value) => switch (value) {
      'unknown' => t('Unknown', 'غير معروف'),
      'unprepared' => t('Unprepared', 'غير محضر'),
      'prepared' => t('Prepared', 'محضر'),
      'discarded' => t('Discarded', 'تم التخلص منه'),
      'needs_review' => t('Needs review', 'يحتاج مراجعة'),
      'retain_consumption' => t(
        'Retain recorded consumption',
        'إبقاء الاستهلاك المسجل',
      ),
      _ => t('Unknown', 'غير معروف'),
    };
    final visible = identical(_loadedActor, actor);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          t('Preparation review', 'مراجعة التحضير'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        Text(
          t(
            'Review only: no inventory, refund or payment changes. Applies to the whole original sale line, not a partial return. Unpaid table reviews are not supported here.',
            'للمراجعة فقط: لا تغيير للمخزون أو الأموال. تشمل المراجعة بند البيع الأصلي بالكامل وليس إرجاعاً جزئياً. مراجعة الطاولات غير المدفوعة غير مدعومة هنا.',
          ),
        ),
        TextButton(
          onPressed: _loading ? null : _load,
          child: Text(t('Refresh', 'تحديث')),
        ),
        if (_error != null)
          Text(t('Unable to load reviews', 'تعذر تحميل المراجعات')),
        if (_loading) const LinearProgressIndicator(),
        if (visible)
          ..._items.map(
            (item) => ListTile(
              title: Text('${item['product_name']} × ${item['qty']}'),
              subtitle: Text(
                '${t('Sale / item', 'البيع / البند')}: ${item['order_id']} / ${item['id']}',
              ),
              onTap: () async {
                await showDialog<void>(
                  context: context,
                  builder:
                      (_) => _ReviewDialog(
                        item: item,
                        actorId: actor.id,
                        actorSession: actor,
                      ),
                );
                if (mounted) {
                  await _load();
                }
              },
            ),
          ),
        Text(
          t(
            'Immutable review history (latest 100)',
            'سجل المراجعات غير القابل للتعديل (آخر ١٠٠)',
          ),
        ),
        if (visible)
          ..._history.map(
            (r) => ListTile(
              title: Text(
                '${r['order_id']}/${r['item_id']} · ${label(r['preparation'])} · ${label(r['decision'])}',
              ),
              subtitle: Text(
                '${r['reason']}\n${r['actor_name']} · ${r['created_at']}',
              ),
            ),
          ),
      ],
    );
  }
}

class _ReviewDialog extends ConsumerStatefulWidget {
  const _ReviewDialog({
    required this.item,
    required this.actorId,
    required this.actorSession,
  });
  final Map<String, Object?> item;
  final int actorId;
  final Object actorSession;
  @override
  ConsumerState<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends ConsumerState<_ReviewDialog> {
  final reason = TextEditingController();
  final keyId = const Uuid().v4();
  String preparation = 'unknown', decision = 'needs_review';
  String? error;
  bool busy = false;
  @override
  void dispose() {
    reason.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (busy) {
      return;
    }
    final actor = ref.read(currentUserProvider);
    if (!identical(actor, widget.actorSession) ||
        actor?.id != widget.actorId ||
        !roleCan(actor?.role, Permission.manageCatalog)) {
      setState(
        () =>
            error = ingredientText(
              context,
              'Session changed. Close and reopen.',
              'تغيرت الجلسة. أغلق وافتح مجدداً.',
            ),
      );
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ref
          .read(dispositionReviewServiceProvider)
          .record(
            operationKey: keyId,
            actorId: widget.actorId,
            orderId: widget.item['order_id'] as int,
            itemId: widget.item['id'] as int,
            preparation: preparation,
            decision: decision,
            reason: reason.text,
          );
      if (mounted && identical(actor, ref.read(currentUserProvider))) {
        Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              error = ingredientText(
                context,
                'Not saved. Check the reason and session; retry keeps the same key.',
                'لم يتم الحفظ. تحقق من السبب والجلسة؛ إعادة المحاولة تستخدم نفس المفتاح.',
              ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String en, String ar) => ingredientText(context, en, ar);
    final actor = ref.watch(currentUserProvider);
    if (!identical(actor, widget.actorSession) ||
        actor?.id != widget.actorId ||
        !roleCan(actor?.role, Permission.manageCatalog)) {
      return AlertDialog(
        title: Text(t('Session changed', 'تغيرت الجلسة')),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(t('Close', 'إغلاق')),
          ),
        ],
      );
    }
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(t('Record review only', 'تسجيل مراجعة فقط')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${widget.item['product_name']} × ${widget.item['qty']}'),
              DropdownButtonFormField<String>(
                initialValue: preparation,
                isExpanded: true,
                itemHeight: null,
                items: [
                  for (var i = 0; i < 4; i++)
                    DropdownMenuItem(
                      value: DispositionReviewService.states[i],
                      child: Text(
                        t(
                          ['Unknown', 'Unprepared', 'Prepared', 'Discarded'][i],
                          ['غير معروف', 'غير محضر', 'محضر', 'تم التخلص منه'][i],
                        ),
                      ),
                    ),
                ],
                onChanged:
                    busy ? null : (v) => setState(() => preparation = v!),
              ),
              DropdownButtonFormField<String>(
                initialValue: decision,
                isExpanded: true,
                itemHeight: null,
                items: [
                  DropdownMenuItem(
                    value: 'needs_review',
                    child: Text(t('Needs review', 'يحتاج مراجعة')),
                  ),
                  DropdownMenuItem(
                    value: 'retain_consumption',
                    child: Text(
                      t(
                        'Retain recorded consumption',
                        'إبقاء الاستهلاك المسجل',
                      ),
                    ),
                  ),
                ],
                onChanged: busy ? null : (v) => setState(() => decision = v!),
              ),
              TextField(
                controller: reason,
                enabled: !busy,
                maxLength: 200,
                decoration: InputDecoration(
                  labelText: t('Required reason', 'السبب مطلوب'),
                ),
              ),
              if (error != null) Text(error!),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(t('Cancel', 'إلغاء')),
          ),
          FilledButton(
            onPressed: busy ? null : save,
            child: Text(t('Save review', 'حفظ المراجعة')),
          ),
        ],
      ),
    );
  }
}
