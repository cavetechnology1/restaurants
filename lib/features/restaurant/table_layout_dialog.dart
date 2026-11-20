import 'package:flutter/material.dart';

import '../../core/services/restaurant_floor_plan.dart';

Future<TablePosition?> showTableLayoutDialog(
  BuildContext context, {
  required String table,
  required TablePosition position,
  required bool canArchive,
}) => showDialog<TablePosition>(
  context: context,
  builder:
      (_) => _LayoutDialog(
        table: table,
        position: position,
        canArchive: canArchive,
      ),
);

class _LayoutDialog extends StatefulWidget {
  const _LayoutDialog({
    required this.table,
    required this.position,
    required this.canArchive,
  });
  final String table;
  final TablePosition position;
  final bool canArchive;
  @override
  State<_LayoutDialog> createState() => _LayoutDialogState();
}

class _LayoutDialogState extends State<_LayoutDialog> {
  late final zone = TextEditingController(text: widget.position.zone);
  late final seats = TextEditingController(text: '${widget.position.seats}');
  late String shape = widget.position.shape;
  late double size = widget.position.size;
  late bool archived = widget.position.archived;
  String? error;
  String t(String en, String ar) =>
      Directionality.of(context) == TextDirection.rtl ? ar : en;
  @override
  void dispose() {
    zone.dispose();
    seats.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t('Table ${widget.table}', 'طاولة ${widget.table}')),
    content: SizedBox(
      width: 380,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t(
                'Table identity and existing bills are preserved.',
                'تبقى هوية الطاولة وفواتيرها محفوظة.',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: zone,
              maxLength: 60,
              decoration: InputDecoration(
                labelText: t('Room or zone', 'الغرفة أو المنطقة'),
              ),
            ),
            TextField(
              controller: seats,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: t(
                  'Seats (0 = not configured)',
                  'المقاعد (٠ = غير محددة)',
                ),
              ),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: shape,
              decoration: InputDecoration(
                labelText: t('Table shape', 'شكل الطاولة'),
              ),
              items: [
                DropdownMenuItem(
                  value: 'rectangle',
                  child: Text(t('Rectangle', 'مستطيلة')),
                ),
                DropdownMenuItem(
                  value: 'square',
                  child: Text(t('Square', 'مربعة')),
                ),
                DropdownMenuItem(
                  value: 'round',
                  child: Text(t('Round', 'دائرية')),
                ),
              ],
              onChanged: (value) => setState(() => shape = value!),
            ),
            const SizedBox(height: 16),
            Text(t('Furniture size', 'حجم الأثاث')),
            Slider(
              value: size,
              min: .75,
              max: 1.25,
              divisions: 4,
              label: '${(size * 100).round()}%',
              onChanged: (value) => setState(() => size = value),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: archived,
              title: Text(t('Archive table', 'أرشفة الطاولة')),
              subtitle: Text(
                widget.canArchive
                    ? t(
                      'Hidden during service; restore it here. History is retained.',
                      'تُخفى أثناء الخدمة ويمكن استعادتها هنا. يبقى السجل محفوظاً.',
                    )
                    : t(
                      'Finish its bill and visit before archiving.',
                      'أنه الفاتورة والزيارة قبل الأرشفة.',
                    ),
              ),
              onChanged:
                  widget.canArchive || archived
                      ? (value) => setState(() => archived = value)
                      : null,
            ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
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
        onPressed: () {
          final count = RestaurantFloorPlan.parseCount(seats.text);
          if (count == null || count < 0 || count > 30) {
            setState(
              () => error = t('Enter 0–30 seats.', 'أدخل من ٠ إلى ٣٠ مقعداً.'),
            );
            return;
          }
          Navigator.pop(
            context,
            widget.position
                .copyWith(
                  zone: zone.text.trim(),
                  seats: count,
                  shape: shape,
                  size: size,
                  archived: archived,
                )
                .clamped(),
          );
        },
        child: Text(t('Apply to layout', 'تطبيق على المخطط')),
      ),
    ],
  );
}
