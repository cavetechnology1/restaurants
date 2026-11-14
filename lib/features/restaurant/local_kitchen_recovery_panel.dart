import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/database/app_database.dart';
import '../../core/providers/providers.dart';
import '../../core/services/local_kitchen_cashier.dart';
import '../../core/services/local_kitchen_fulfillment.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

final localKitchenRecoveryStoreFactoryProvider =
    Provider<LocalKitchenFulfillmentStore Function(bool Function())>(
      (ref) =>
          (authorize) => LocalKitchenFulfillmentStore(
            AppDatabase.instance.db,
            authorize: authorize,
          ),
    );

/// Explicit recovery of persisted food obligations, never an open mutable cart.
class LocalKitchenRecoveryPanel extends ConsumerStatefulWidget {
  const LocalKitchenRecoveryPanel({super.key});
  @override
  ConsumerState<LocalKitchenRecoveryPanel> createState() => _RecoveryState();
}

class _RecoveryState extends ConsumerState<LocalKitchenRecoveryPanel> {
  Object? _actor;
  List<LocalKitchenFulfillment>? _rows;
  bool _busy = false;
  String? _error;
  int _generation = 0;
  String t(String en, String ar) => ingredientText(context, en, ar);
  Future<void> _load() async {
    if (_busy) return;
    final actor = ref.read(currentUserProvider);
    if (actor == null) return;
    final generation = ++_generation;
    bool valid() =>
        mounted &&
        generation == _generation &&
        identical(actor, ref.read(currentUserProvider));
    setState(() {
      _busy = true;
      _error = null;
      _rows = null;
    });
    try {
      final rows = await ref
          .read(localKitchenRecoveryStoreFactoryProvider)(valid)
          .discover(actorId: actor.id, limit: 21);
      if (valid()) {
        setState(() {
          _rows = rows;
          _actor = actor;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = t(
                'Recovery unavailable. Refresh before acting.',
                'التعافي غير متاح. حدّث قبل التنفيذ.',
              ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<LocalKitchenCartLine>? _originalLines(LocalKitchenFulfillment row) {
    try {
      final List<LocalKitchenCartLine> lines;
      if (row.pendingOperation != null) {
        final payload =
            jsonDecode(row.pendingOperation!['payload'] as String)
                as Map<String, dynamic>;
        lines = [
          for (final raw in payload['lines'] as List)
            LocalKitchenCartLine.fromJson(
              Map<String, dynamic>.from(raw as Map),
            ),
        ];
      } else {
        lines = [
          for (final line in row.ordered.values)
            if (line.quantityMicros > (row.dispatched[line.lineId] ?? 0))
              LocalKitchenCartLine(
                lineId: line.lineId,
                productId: line.productId,
                name: line.name,
                note: line.note,
                quantityMicros:
                    line.quantityMicros - (row.dispatched[line.lineId] ?? 0),
              ),
        ];
      }
      if (lines.isEmpty ||
          lines.length > 500 ||
          lines.any(
            (l) =>
                l.lineId.isEmpty ||
                l.name.isEmpty ||
                l.productId < 1 ||
                l.quantityMicros <= 0 ||
                l.quantityMicros > 9007199254740991,
          )) {
        return null;
      }
      return List.unmodifiable(lines);
    } catch (_) {
      return null;
    }
  }

  String _lineText(LocalKitchenCartLine line) =>
      '${line.quantityMicros / 1000000} × ${line.name}${line.note.isEmpty ? '' : ' · ${line.note}'}';

  Future<void> _send(LocalKitchenFulfillment row) async {
    if (_busy) return;
    final originalLines = _originalLines(row);
    if (originalLines == null) return;
    var succeeded = false;
    final actor = ref.read(currentUserProvider);
    if (actor == null || !identical(actor, _actor)) return;
    if (row.pendingOperation != null &&
        row.pendingOperation!['actor_id'] != actor.id) {
      return;
    }
    bool valid() => mounted && identical(actor, ref.read(currentUserProvider));
    setState(() => _busy = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => Consumer(
              builder: (ctx, ref, _) {
                final current = identical(
                  actor,
                  ref.watch(currentUserProvider),
                );
                return AlertDialog(
                  title: Text(
                    ingredientText(
                      ctx,
                      'Confirm original kitchen Send',
                      'تأكيد إرسال المطبخ الأصلي',
                    ),
                  ),
                  content: SingleChildScrollView(
                    child: Text(
                      current
                          ? ingredientText(
                            ctx,
                            'Original quantities for ${row.tableLabel}, as ${actor.displayName}:\n${originalLines.map(_lineText).join('\n')}\n${row.pendingOperation != null ? 'May already be queued. Reconcile the same operation; do not prepare new food.' : 'Explicitly send the unsent food.'} No payment, refund, stock change or printing.',
                            'الكميات الأصلية للطاولة ${row.tableLabel} باسم ${actor.displayName}:\n${originalLines.map(_lineText).join('\n')}\n${row.pendingOperation != null ? 'قد تكون مرسلة بالفعل. طابق العملية نفسها ولا تحضّر طعاماً جديداً.' : 'أرسل الطعام غير المرسل صراحةً.'} لا دفع أو استرداد أو تغيير مخزون أو طباعة.',
                          )
                          : ingredientText(
                            ctx,
                            'Session changed. Close and review again.',
                            'تغيرت الجلسة. أغلق وراجع مجدداً.',
                          ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(ingredientText(ctx, 'Cancel', 'إلغاء')),
                    ),
                    if (current)
                      FilledButton(
                        key: const Key('kitchen-recovery-confirm'),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(
                          ingredientText(
                            ctx,
                            'Send these original quantities',
                            'إرسال هذه الكميات الأصلية',
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
      );
      if (confirmed != true || !valid()) return;
      final store = ref.read(localKitchenRecoveryStoreFactoryProvider)(valid);
      // prepareDispatch checks the original revision. Pending recovery uses the
      // already persisted operation key and its original actor, never takeover.
      await LocalKitchenCashier(store).send(state: row, actorId: actor.id);
      succeeded = true;
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = t(
                'Send not confirmed. Refresh and review the original operation.',
                'لم يتأكد الإرسال. حدّث وراجع العملية الأصلية.',
              ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (succeeded && mounted && valid()) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final actor = ref.watch(currentUserProvider);
    final rows = identical(actor, _actor) ? _rows : null;
    return ExpansionTile(
      key: const Key('kitchen-recovery-expand'),
      title: Text(
        t('Unsent and pending kitchen work', 'عمل المطبخ غير المرسل والمعلق'),
      ),
      children: [
        Text(
          t(
            'Closed paid bills may still need food sent. Opening this list never sends anything.',
            'قد تحتاج الفواتير المدفوعة المغلقة إلى إرسال الطعام. فتح القائمة لا يرسل شيئاً.',
          ),
        ),
        TextButton(
          key: const Key('kitchen-recovery-refresh'),
          onPressed: _busy || actor == null ? null : _load,
          child: Text(t('Refresh recovery list', 'تحديث قائمة التعافي')),
        ),
        if (_error != null) Text(_error!),
        if (rows != null && rows.isEmpty)
          Text(
            t(
              'No pending or unsent closed bills.',
              'لا فواتير مغلقة غير مرسلة أو معلقة.',
            ),
          ),
        if (rows != null && rows.length > 20)
          Text(
            t(
              'Showing the oldest 20. Complete and refresh to see more.',
              'تُعرض أقدم ٢٠. أكمل وحدّث لرؤية المزيد.',
            ),
          ),
        for (final row in rows?.take(20) ?? <LocalKitchenFulfillment>[])
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${row.tableLabel} · ${row.pendingOperation != null ? t('Pending original Send', 'إرسال أصلي معلق') : t('Closed bill, food unsent', 'فاتورة مغلقة، طعام غير مرسل')}',
                  ),
                  if (row.pendingOperation != null)
                    Text(
                      t(
                        'May already be queued. Reconcile the same operation; do not prepare new food.',
                        'قد تكون مرسلة بالفعل. طابق العملية نفسها ولا تحضّر طعاماً جديداً.',
                      ),
                    ),
                  if (_originalLines(row) == null)
                    Text(
                      t(
                        'Original quantities unavailable. Keep blocked and review.',
                        'الكميات الأصلية غير متاحة. أبقِ الحظر وراجع.',
                      ),
                    ),
                  for (final line
                      in _originalLines(row) ?? <LocalKitchenCartLine>[])
                    Text(_lineText(line)),
                  if (row.pendingOperation != null &&
                      row.pendingOperation!['actor_id'] != actor?.id)
                    Text(
                      t(
                        'Original operator ${row.pendingOperation!['actor_id']} must recover this Send. No takeover.',
                        'يجب أن يستعيد المستخدم الأصلي ${row.pendingOperation!['actor_id']} هذا الإرسال. لا نقل للصلاحية.',
                      ),
                    )
                  else
                    FilledButton(
                      key: ValueKey('kitchen-recovery-send-${row.billId}'),
                      onPressed:
                          _busy || _originalLines(row) == null
                              ? null
                              : () => _send(row),
                      child: Text(
                        t('Review original Send', 'مراجعة الإرسال الأصلي'),
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
