import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/entities.dart';
import '../../core/providers/providers.dart';
import '../../core/services/restaurant_floor_service.dart';
import '../../core/services/restaurant_floor_plan.dart';

String visitLabel(TableVisitKind kind, bool ar) => switch (kind) {
  TableVisitKind.available => ar ? 'متاحة' : 'Available',
  TableVisitKind.reserved => ar ? 'محجوزة' : 'Reserved',
  TableVisitKind.seated => ar ? 'ضيوف جالسون' : 'Guests seated',
  TableVisitKind.cleaning => ar ? 'تحتاج تنظيفاً' : 'Needs cleaning',
};

IconData visitIcon(TableVisitKind kind) => switch (kind) {
  TableVisitKind.available => Icons.circle_outlined,
  TableVisitKind.reserved => Icons.event_seat_outlined,
  TableVisitKind.seated => Icons.groups_outlined,
  TableVisitKind.cleaning => Icons.cleaning_services_outlined,
};

/// Records explicit local staff decisions; saving does not create a sale.
class TableVisitDialog extends ConsumerStatefulWidget {
  const TableVisitDialog({
    super.key,
    required this.actor,
    required this.table,
    required this.visit,
    required this.store,
    required this.arabic,
    required this.hasBill,
    this.capacity = 0,
  });
  final UserSession actor;
  final String table;
  final TableVisit visit;
  final RestaurantFloorService store;
  final bool arabic, hasBill;
  final int capacity;
  @override
  ConsumerState<TableVisitDialog> createState() => _VisitDialogState();
}

class _VisitDialogState extends ConsumerState<TableVisitDialog> {
  late TableVisitKind kind =
      widget.hasBill ? TableVisitKind.seated : widget.visit.kind;
  late final party = TextEditingController(
    text: '${widget.visit.partySize == 0 ? 1 : widget.visit.partySize}',
  );
  late final guest = TextEditingController(text: widget.visit.guest);
  late final note = TextEditingController(text: widget.visit.note);
  DateTime? reservedFor;
  bool busy = false;
  String? operation, error;
  bool? pendingOpen;
  bool get same =>
      mounted && identical(widget.actor, ref.read(currentUserProvider));
  String t(String en, String ar) => widget.arabic ? ar : en;

  @override
  void initState() {
    super.initState();
    reservedFor = widget.visit.reservedFor?.toLocal();
  }

  @override
  void dispose() {
    party.dispose();
    guest.dispose();
    note.dispose();
    super.dispose();
  }

  Future<void> chooseTime() async {
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, now.day);
    final last = now.add(const Duration(days: 365));
    final candidate = reservedFor ?? now;
    final initial =
        candidate.isBefore(first)
            ? now
            : candidate.isAfter(last)
            ? last
            : candidate;
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
    if (!mounted || date == null) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (!mounted || time == null) return;
    setState(
      () =>
          reservedFor = DateTime(
            date.year,
            date.month,
            date.day,
            time.hour,
            time.minute,
          ),
    );
  }

  Future<void> save({bool open = false}) async {
    if (busy || !same || (pendingOpen != null && pendingOpen != open)) return;
    final count = RestaurantFloorPlan.parseCount(party.text);
    final hasParty =
        kind == TableVisitKind.reserved || kind == TableVisitKind.seated;
    if (hasParty &&
        (count == null ||
            count < 1 ||
            count > 30 ||
            (widget.capacity > 0 && count > widget.capacity))) {
      setState(
        () =>
            error = t(
              'Enter a guest count within this table’s capacity (1–30).',
              'أدخل عدد ضيوف ضمن سعة الطاولة (١–٣٠).',
            ),
      );
      return;
    }
    if (kind == TableVisitKind.reserved && reservedFor == null) {
      setState(
        () =>
            error = t(
              'Choose the reservation date and time.',
              'اختر تاريخ الحجز ووقته.',
            ),
      );
      return;
    }
    operation ??= const Uuid().v4();
    pendingOpen = open;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.store.mark(
        actorId: widget.actor.id,
        table: widget.table,
        operationId: operation!,
        expectedRevision: widget.visit.revision,
        kind: kind,
        partySize: hasParty ? count! : 0,
        guest: hasParty ? guest.text.trim() : '',
        note: note.text.trim(),
        reservedFor: kind == TableVisitKind.reserved ? reservedFor : null,
      );
      if (mounted && same) Navigator.of(context).pop(open);
    } catch (_) {
      if (same) {
        setState(
          () =>
              error = t(
                'Could not confirm the change. Retry the same action, or close and refresh. An open bill must be settled before changing availability.',
                'تعذّر تأكيد التغيير. أعد الإجراء نفسه أو أغلق وحدّث. يجب تسوية الفاتورة المفتوحة قبل تغيير إتاحة الطاولة.',
              ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final valid = identical(widget.actor, ref.watch(currentUserProvider));
    final locked = busy || operation != null;
    final hasParty =
        kind == TableVisitKind.reserved || kind == TableVisitKind.seated;
    return AlertDialog(
      title: Text(
        valid
            ? t(
              'Table ${widget.table} · guests',
              'طاولة ${widget.table} · الضيوف',
            )
            : t('Session changed', 'تغيّرت الجلسة'),
      ),
      content: SizedBox(
        width: 440,
        child:
            !valid
                ? Text(
                  t('Close and sign in again.', 'أغلق وسجّل الدخول مجدداً.'),
                )
                : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t(
                          'Availability is marked by staff on this device. Reservations have a date and time; they do not charge guests.',
                          'يحدد الموظف حالة الطاولة على هذا الجهاز. للحجوزات تاريخ ووقت ولا تُحصّل أي دفعة من الضيوف.',
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final value in TableVisitKind.values)
                            ChoiceChip(
                              label: Text(visitLabel(value, widget.arabic)),
                              avatar: Icon(visitIcon(value), size: 18),
                              selected: kind == value,
                              onSelected:
                                  locked ||
                                          (widget.hasBill &&
                                              value != TableVisitKind.seated)
                                      ? null
                                      : (_) => setState(() {
                                        kind = value;
                                        error = null;
                                      }),
                            ),
                        ],
                      ),
                      if (widget.hasBill)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            t(
                              'Open bill: settle it before marking this table available, reserved or ready for cleaning.',
                              'فاتورة مفتوحة: سوّها قبل جعل الطاولة متاحة أو محجوزة أو بانتظار التنظيف.',
                            ),
                          ),
                        ),
                      if (hasParty) ...[
                        const SizedBox(height: 16),
                        TextField(
                          controller: party,
                          enabled: !locked,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: t('Guests', 'عدد الضيوف'),
                            helperText:
                                widget.capacity > 0
                                    ? t(
                                      '${widget.capacity} seats configured',
                                      'سعة الطاولة ${widget.capacity} مقاعد',
                                    )
                                    : t(
                                      'Seat capacity is not configured',
                                      'سعة الطاولة غير محددة',
                                    ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: guest,
                          enabled: !locked,
                          maxLength: 100,
                          decoration: InputDecoration(
                            labelText: t(
                              'Guest name (optional)',
                              'اسم الضيف (اختياري)',
                            ),
                          ),
                        ),
                      ],
                      if (kind == TableVisitKind.reserved) ...[
                        OutlinedButton.icon(
                          onPressed: locked ? null : chooseTime,
                          icon: const Icon(Icons.calendar_month_outlined),
                          label: Text(
                            reservedFor == null
                                ? t(
                                  'Choose date and time',
                                  'اختر التاريخ والوقت',
                                )
                                : '${MaterialLocalizations.of(context).formatMediumDate(reservedFor!)} · ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(reservedFor!))}',
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      TextField(
                        controller: note,
                        enabled: !locked,
                        maxLength: 300,
                        maxLines: 2,
                        decoration: InputDecoration(
                          labelText: t(
                            'Staff note (optional)',
                            'ملاحظة للموظفين (اختياري)',
                          ),
                        ),
                      ),
                      if (busy) const LinearProgressIndicator(),
                      if (error != null)
                        Text(
                          error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                    ],
                  ),
                ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: Text(t('Close', 'إغلاق')),
        ),
        if (valid) ...[
          OutlinedButton(
            onPressed: busy || pendingOpen == true ? null : save,
            child: Text(t('Save', 'حفظ')),
          ),
          if (kind == TableVisitKind.seated)
            FilledButton.icon(
              onPressed:
                  busy || pendingOpen == false ? null : () => save(open: true),
              icon: const Icon(Icons.point_of_sale),
              label: Text(
                t('Seat and open bill', 'تسجيل الجلوس وفتح الفاتورة'),
              ),
            ),
        ],
      ],
    );
  }
}
