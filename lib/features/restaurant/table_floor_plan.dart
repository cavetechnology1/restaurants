import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';

/// Offline layout editor. Table activation is delegated to the existing till.
class TableFloorPlan extends StatefulWidget {
  const TableFloorPlan({
    super.key,
    required this.tables,
    required this.positions,
    required this.onSave,
    required this.onOpen,
    required this.tableDetails,
    required this.busyTables,
    required this.labels,
    this.canEdit = false,
    this.statusDetails,
    this.onStatus,
    this.attentionTables = const {},
    this.readyTables = const {},
  });
  final bool canEdit;
  final Set<String> attentionTables, readyTables;
  final String Function(String)? statusDetails;
  final ValueChanged<String>? onStatus;
  final List<String> tables;
  final Map<String, TablePosition> positions;
  final Future<void> Function(Map<String, TablePosition>) onSave;
  final ValueChanged<String> onOpen;
  final String Function(String) tableDetails;
  final Set<String> busyTables;
  final Map<String, String> labels;

  @override
  State<TableFloorPlan> createState() => _TableFloorPlanState();
}

class _TableFloorPlanState extends State<TableFloorPlan> {
  bool _editing = false;
  bool _saving = false;
  bool _failed = false;
  Map<String, TablePosition> _draft = {};
  String label(String key) => widget.labels[key] ?? key;

  void _edit() {
    if (!widget.canEdit) return;
    setState(() {
      _draft = Map.of(widget.positions);
      // Materialize defaults once so resizing or table-list changes during edit
      // cannot silently relocate existing tables. Unknown saved tables survive.
      for (var i = 0; i < widget.tables.length; i++) {
        _draft.putIfAbsent(
          widget.tables[i],
          () => RestaurantFloorPlan.defaultPosition(i, widget.tables.length),
        );
      }
      _editing = true;
      _failed = false;
    });
  }

  Future<void> _save() async {
    if (_saving || !widget.canEdit) return;
    setState(() => _saving = true);
    try {
      await widget.onSave(Map.of(_draft));
      if (mounted) {
        setState(() {
          _editing = false;
          _failed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void didUpdateWidget(covariant TableFloorPlan oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.canEdit && _editing) {
      _editing = false;
      _draft = {};
      _failed = false;
    }
  }

  String phrase(String key, String en, String ar) =>
      widget.labels[key] ??
      (Directionality.of(context) == TextDirection.rtl ? ar : en);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final contentDirection = Directionality.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              label('title'),
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            if (!_editing && widget.canEdit)
              OutlinedButton.icon(
                onPressed: _edit,
                icon: const Icon(Icons.edit_location_alt_outlined),
                label: Text(label('edit')),
              )
            else if (_editing && widget.canEdit) ...[
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.check_rounded),
                label: Text(label('save')),
              ),
              TextButton(
                onPressed:
                    _saving
                        ? null
                        : () => setState(() {
                          _editing = false;
                          _failed = false;
                        }),
                child: Text(label('cancel')),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Text(
          label(_editing ? 'hint' : 'openHint'),
          style: TextStyle(color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 16,
          runSpacing: 10,
          children: [
            _Legend(
              icon: Icons.circle_outlined,
              color: cs.outline,
              text: phrase('free', 'No open bill', 'لا توجد فاتورة مفتوحة'),
            ),
            _Legend(
              icon: Icons.receipt_long_outlined,
              color: cs.primary,
              text: phrase('busy', 'Open bill', 'فاتورة مفتوحة'),
            ),
            _Legend(
              icon: Icons.restaurant_rounded,
              color: cs.tertiary,
              text: phrase('ready', 'Kitchen ready', 'جاهز من المطبخ'),
            ),
            _Legend(
              icon: Icons.notifications_active_outlined,
              color: cs.error,
              text: phrase('attention', 'Staff attention', 'طلب انتباه مسجّل'),
            ),
          ],
        ),
        if (_failed)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(label('failed'), style: TextStyle(color: cs.error)),
          ),
        if (_saving)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: LinearProgressIndicator(),
          ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) {
            final scale = math.max(
              1.0,
              MediaQuery.textScalerOf(context).scale(20) / 20,
            );
            // Furniture has its own footprint; larger text grows the entire room,
            // never flips physical coordinates in an RTL interface.
            final tileWidth = 208.0 + (scale - 1) * 96;
            final furnitureHeight = 166.0 + (scale - 1) * 64;
            final tileHeight =
                furnitureHeight +
                (widget.statusDetails == null ? 70 : 186) * scale;
            const margin = 32.0;
            final width = math.max(
              tileWidth * 4 + 96 + margin * 2,
              constraints.maxWidth,
            );
            final rows = math.max(1, (widget.tables.length / 4).ceil());
            final height =
                rows * tileHeight + (rows - 1) * 48 + margin * 2 + 96;
            final dx = width - tileWidth - margin * 2;
            final dy = height - tileHeight - margin * 2;
            return Directionality(
              textDirection: TextDirection.ltr,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: width,
                  height: height,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(24),
                    child: CustomPaint(
                      painter: _RoomFloorPainter(cs, _editing),
                      child: Stack(
                        children: [
                          for (
                            var index = 0;
                            index < widget.tables.length;
                            index++
                          )
                            () {
                              final name = widget.tables[index];
                              final position =
                                  ((_editing
                                              ? _draft
                                              : widget.positions)[name] ??
                                          RestaurantFloorPlan.defaultPosition(
                                            index,
                                            widget.tables.length,
                                          ))
                                      .clamped();
                              final attention = widget.attentionTables.contains(
                                name,
                              );
                              final ready = widget.readyTables.contains(name);
                              final busy = widget.busyTables.contains(name);
                              final accent =
                                  attention
                                      ? cs.error
                                      : ready
                                      ? cs.tertiary
                                      : busy
                                      ? cs.primary
                                      : cs.outline;
                              final tint =
                                  attention
                                      ? cs.errorContainer
                                      : ready
                                      ? cs.tertiaryContainer
                                      : busy
                                      ? cs.primaryContainer
                                      : cs.surfaceContainerLow;
                              final ink =
                                  attention
                                      ? cs.onErrorContainer
                                      : ready
                                      ? cs.onTertiaryContainer
                                      : busy
                                      ? cs.onPrimaryContainer
                                      : cs.onSurface;
                              final icon =
                                  attention
                                      ? Icons.notifications_active_outlined
                                      : ready
                                      ? Icons.restaurant_rounded
                                      : busy
                                      ? Icons.receipt_long_outlined
                                      : Icons.circle_outlined;
                              return Positioned(
                                left: margin + position.x * dx,
                                top: margin + position.y * dy,
                                width: tileWidth,
                                height: tileHeight,
                                child: Draggable<String>(
                                  key: ValueKey('floor-table-$name'),
                                  data: name,
                                  maxSimultaneousDrags:
                                      _editing && !_saving && widget.canEdit
                                          ? 1
                                          : 0,
                                  hitTestBehavior: HitTestBehavior.opaque,
                                  // The table itself stays in place and follows saved normalized
                                  // coordinates; a hidden drag avatar wins over canvas scrolling.
                                  feedback: const SizedBox.shrink(),
                                  onDragUpdate: (event) {
                                    if (!_editing ||
                                        _saving ||
                                        !widget.canEdit) {
                                      return;
                                    }
                                    setState(() {
                                      final current = _draft[name] ?? position;
                                      _draft[name] =
                                          TablePosition(
                                            current.x + event.delta.dx / dx,
                                            dy == 0
                                                ? current.y
                                                : current.y +
                                                    event.delta.dy / dy,
                                          ).clamped();
                                    });
                                  },
                                  child: Directionality(
                                    textDirection: contentDirection,
                                    child: Column(
                                      children: [
                                        SizedBox(
                                          height: furnitureHeight,
                                          child: Stack(
                                            alignment: Alignment.center,
                                            children: [
                                              // Decorative chair silhouettes do not represent a capacity
                                              // or seating assignment. They are excluded from semantics.
                                              Positioned.fill(
                                                child: ExcludeSemantics(
                                                  child: IgnorePointer(
                                                    child: CustomPaint(
                                                      painter: _ChairsPainter(
                                                        cs,
                                                        accent,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              Positioned(
                                                left: 33,
                                                right: 33,
                                                top: 25,
                                                bottom: 25,
                                                child: DecoratedBox(
                                                  decoration: BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          27,
                                                        ),
                                                    boxShadow: [
                                                      BoxShadow(
                                                        color: cs.shadow
                                                            .withValues(
                                                              alpha: .12,
                                                            ),
                                                        blurRadius: 12,
                                                        offset: const Offset(
                                                          0,
                                                          7,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  child: Material(
                                                    color: tint,
                                                    shape: RoundedRectangleBorder(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            27,
                                                          ),
                                                      side: BorderSide(
                                                        color: accent
                                                            .withValues(
                                                              alpha: .75,
                                                            ),
                                                        width: 1.5,
                                                      ),
                                                    ),
                                                    clipBehavior:
                                                        Clip.antiAlias,
                                                    child: InkWell(
                                                      onTap:
                                                          _editing
                                                              ? null
                                                              : () => widget
                                                                  .onOpen(name),
                                                      child: Semantics(
                                                        button: !_editing,
                                                        label:
                                                            '${label('table')} $name, ${widget.tableDetails(name)}, ${widget.statusDetails?.call(name) ?? ''}',
                                                        child: Padding(
                                                          padding:
                                                              const EdgeInsets.all(
                                                                10,
                                                              ),
                                                          child: Column(
                                                            mainAxisAlignment:
                                                                MainAxisAlignment
                                                                    .center,
                                                            children: [
                                                              Icon(
                                                                _editing
                                                                    ? Icons
                                                                        .open_with_rounded
                                                                    : icon,
                                                                color: accent,
                                                                size: 20,
                                                              ),
                                                              const SizedBox(
                                                                height: 6,
                                                              ),
                                                              Tooltip(
                                                                message:
                                                                    '${label('table')} $name',
                                                                child: Text(
                                                                  name,
                                                                  maxLines: 2,
                                                                  overflow:
                                                                      TextOverflow
                                                                          .ellipsis,
                                                                  textAlign:
                                                                      TextAlign
                                                                          .center,
                                                                  style: TextStyle(
                                                                    fontSize:
                                                                        22,
                                                                    height:
                                                                        1.05,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w800,
                                                                    color: ink,
                                                                  ),
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          widget.tableDetails(name),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.center,
                                          style: Theme.of(
                                            context,
                                          ).textTheme.labelLarge?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        if (widget.statusDetails != null) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            widget.statusDetails!(name),
                                            maxLines: 3,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.center,
                                            style: Theme.of(
                                              context,
                                            ).textTheme.labelMedium?.copyWith(
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                          if (!_editing &&
                                              widget.onStatus != null)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                top: 6,
                                              ),
                                              child: TextButton.icon(
                                                onPressed:
                                                    () =>
                                                        widget.onStatus!(name),
                                                icon: const Icon(
                                                  Icons.tune_rounded,
                                                  size: 16,
                                                ),
                                                style: TextButton.styleFrom(
                                                  minimumSize: const Size(
                                                    48,
                                                    44,
                                                  ),
                                                  backgroundColor: cs.surface
                                                      .withValues(alpha: .85),
                                                ),
                                                label: Text(label('status')),
                                              ),
                                            ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        Text(
          phrase(
            'decorativeSeating',
            'Chair shapes are decorative, not seat counts.',
            'أشكال الكراسي للعرض فقط ولا تمثل عدد المقاعد.',
          ),
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.icon, required this.color, required this.text});
  final IconData icon;
  final Color color;
  final String text;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 16, color: color),
      const SizedBox(width: 6),
      Flexible(
        child: Text(text, style: Theme.of(context).textTheme.labelMedium),
      ),
    ],
  );
}

class _RoomFloorPainter extends CustomPainter {
  const _RoomFloorPainter(this.colors, this.editing);
  final ColorScheme colors;
  final bool editing;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = colors.surfaceContainerLowest,
    );
    final line =
        Paint()
          ..color = colors.outlineVariant.withValues(alpha: editing ? .55 : .23)
          ..strokeWidth = .7;
    // Quiet architectural grid, not implied measurements or room boundaries.
    for (double y = 0; y < size.height; y += 40) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
      for (double x = (y ~/ 40).isEven ? 0 : 40; x < size.width; x += 80) {
        canvas.drawLine(
          Offset(x, y),
          Offset(x, math.min(y + 40, size.height)),
          line,
        );
      }
    }
    final border =
        Paint()
          ..color = colors.outlineVariant
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(4),
        const Radius.circular(22),
      ),
      border,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(12),
        const Radius.circular(16),
      ),
      Paint()
        ..color = colors.outlineVariant.withValues(alpha: .4)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _RoomFloorPainter old) =>
      old.colors != colors || old.editing != editing;
}

class _ChairsPainter extends CustomPainter {
  const _ChairsPainter(this.colors, this.accent);
  final ColorScheme colors;
  final Color accent;
  @override
  void paint(Canvas canvas, Size size) {
    final fill =
        Paint()
          ..color = Color.alphaBlend(
            accent.withValues(alpha: .09),
            colors.surfaceContainerHigh,
          );
    final edge =
        Paint()
          ..color = colors.outline.withValues(alpha: .45)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1;
    final chairs = [
      Rect.fromCenter(
        center: Offset(size.width / 2, 14),
        width: 46,
        height: 22,
      ),
      Rect.fromCenter(
        center: Offset(size.width / 2, size.height - 14),
        width: 46,
        height: 22,
      ),
      Rect.fromCenter(
        center: Offset(20, size.height / 2),
        width: 22,
        height: 44,
      ),
      Rect.fromCenter(
        center: Offset(size.width - 20, size.height / 2),
        width: 22,
        height: 44,
      ),
    ];
    for (final rect in chairs) {
      final shape = RRect.fromRectAndRadius(rect, const Radius.circular(8));
      canvas.drawShadow(
        Path()..addRRect(shape),
        colors.shadow.withValues(alpha: .12),
        3,
        true,
      );
      canvas.drawRRect(shape, fill);
      canvas.drawRRect(shape, edge);
    }
  }

  @override
  bool shouldRepaint(covariant _ChairsPainter old) =>
      old.colors != colors || old.accent != accent;
}
