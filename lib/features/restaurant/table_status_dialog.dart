import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../core/models/entities.dart';
import '../../core/providers/providers.dart';
import '../../core/services/restaurant_table_status.dart';

class TableStatusDialog extends ConsumerStatefulWidget {
  const TableStatusDialog({
    super.key,
    required this.actor,
    required this.table,
    required this.status,
    required this.store,
    required this.arabic,
  });
  final UserSession actor;
  final String table;
  final RestaurantTableStatus status;
  final RestaurantTableStatusStore store;
  final bool arabic;
  @override
  ConsumerState<TableStatusDialog> createState() => _State();
}

class _State extends ConsumerState<TableStatusDialog> {
  bool busy = false;
  String? error;
  String? operation, chosenKind;
  bool? chosenValue;
  String t(String en, String ar) => widget.arabic ? ar : en;
  bool get same =>
      mounted && identical(widget.actor, ref.read(currentUserProvider));
  Future<void> mark(String kind, bool value) async {
    if (busy || !same || widget.status.billId == null) return;
    // A failed response retains the exact operation for retry, never a new key.
    if (chosenKind != null && (chosenKind != kind || chosenValue != value)) {
      return;
    }
    chosenKind = kind;
    chosenValue = value;
    operation ??= const Uuid().v4();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.store.mark(
        actorId: widget.actor.id,
        tableLabel: widget.table,
        expectedBillId: widget.status.billId!,
        operationId: operation!,
        kind: kind,
        enabled: value,
        expectedRevision:
            kind == 'waiter'
                ? widget.status.waiterRevision
                : widget.status.billRevision,
      );
      if (mounted && same) Navigator.of(context).pop(true);
    } catch (_) {
      if (same) {
        setState(
          () =>
              error = t(
                'Could not confirm the request was saved. Retry the same action or close and refresh.',
                'تعذّر تأكيد حفظ الطلب. أعد نفس الإجراء أو أغلق وحدّث الحالة.',
              ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final actor = ref.watch(currentUserProvider);
    final valid = identical(actor, widget.actor);
    return AlertDialog(
      title: Text(
        valid
            ? t(
              'Table ${widget.table} · staff review',
              'طاولة ${widget.table} · مراجعة الموظف',
            )
            : t('Session changed', 'تغيّرت الجلسة'),
      ),
      content:
          !valid
              ? Text(t('Close and sign in again.', 'أغلق وسجّل الدخول مجدداً.'))
              : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t(
                        'These are staff-marked requests, not automatic customer calls or payment status.',
                        'هذه طلبات يحددها الموظف، وليست نداءات تلقائية من العميل أو حالة دفع.',
                      ),
                    ),
                    Text(
                      t(
                        'Kitchen tickets: queued ${widget.status.queued}, preparing ${widget.status.preparing}, ready ${widget.status.ready}.',
                        'تذاكر المطبخ: انتظار ${widget.status.queued}، تحضير ${widget.status.preparing}، جاهزة ${widget.status.ready}.',
                      ),
                    ),
                    if (widget.status.billId == null)
                      Text(
                        t(
                          'No current fulfillment session is established yet. Use the cashier table-order workflow first. No request can be attached yet.',
                          'لم تُنشأ جلسة تنفيذ الطلب الحالية بعد. استخدم مسار طلب الطاولة في نقطة البيع أولاً. لا يمكن إرفاق طلب الآن.',
                        ),
                      ),
                    if (widget.status.billId != null) ...[
                      for (final kind in ['waiter', 'bill'])
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: OutlinedButton(
                            onPressed:
                                busy ||
                                        (chosenKind != null &&
                                            chosenKind != kind)
                                    ? null
                                    : () => mark(
                                      kind,
                                      kind == 'waiter'
                                          ? !widget.status.waiterAttention
                                          : !widget.status.billRequested,
                                    ),
                            child: Text(
                              kind == 'waiter'
                                  ? (widget.status.waiterAttention
                                      ? t(
                                        'Clear staff-marked waiter attention',
                                        'إزالة طلب انتباه النادل المسجّل',
                                      )
                                      : t(
                                        'Mark waiter attention · staff',
                                        'تسجيل طلب انتباه النادل · موظف',
                                      ))
                                  : (widget.status.billRequested
                                      ? t(
                                        'Clear staff-marked bill request',
                                        'إزالة طلب الفاتورة المسجّل',
                                      )
                                      : t(
                                        'Mark bill requested · staff',
                                        'تسجيل طلب الفاتورة · موظف',
                                      )),
                            ),
                          ),
                        ),
                    ],
                    if (busy) const LinearProgressIndicator(),
                    if (error != null) Text(error!),
                  ],
                ),
              ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.of(context).pop(false),
          child: Text(t('Close', 'إغلاق')),
        ),
      ],
    );
  }
}
