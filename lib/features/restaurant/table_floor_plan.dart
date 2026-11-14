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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final contentDirection = Directionality.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(label('title'), style: Theme.of(context).textTheme.titleLarge),
            if (!_editing && widget.canEdit)
              OutlinedButton.icon(
                onPressed: _edit,
                icon: const Icon(Icons.edit_location_alt_outlined),
                label: Text(label('edit')),
              )
            else if (_editing && widget.canEdit) ...[
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save_outlined),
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
        Text(label(_editing ? 'hint' : 'openHint')),
        if (_failed)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(label('failed'), style: TextStyle(color: cs.error)),
          ),
        if (_saving) const LinearProgressIndicator(),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            // Keep readable targets on narrow phones; horizontal scrolling retains
            // physical left/right placement even when the interface is RTL.
            final width = math.max(720.0, constraints.maxWidth);
            const tileWidth = 148.0;
            final textScale = math.max(
              1.0,
              MediaQuery.textScalerOf(context).scale(20) / 20,
            );
            final tileHeight =
                (widget.statusDetails == null ? 116.0 : 248.0) * textScale;
            final height = math.max(
              tileHeight + 100.0,
              (widget.tables.length / 4).ceil() * (tileHeight + 29),
            );
            final dx = width - tileWidth - 32;
            final dy = height - tileHeight - 32;
            return Directionality(
              textDirection: TextDirection.ltr,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: width,
                  height: height,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLowest,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: cs.outlineVariant),
                    ),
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
                                ((_editing ? _draft : widget.positions)[name] ??
                                        RestaurantFloorPlan.defaultPosition(
                                          index,
                                          widget.tables.length,
                                        ))
                                    .clamped();
                            final busy = widget.busyTables.contains(name);
                            return Positioned(
                              left: 16 + position.x * dx,
                              top: 16 + position.y * dy,
                              width: tileWidth,
                              height: tileHeight,
                              child: GestureDetector(
                                key: ValueKey('floor-table-$name'),
                                onPanUpdate:
                                    _editing && !_saving
                                        ? (event) => setState(() {
                                          final current =
                                              _draft[name] ?? position;
                                          _draft[name] =
                                              TablePosition(
                                                current.x + event.delta.dx / dx,
                                                current.y + event.delta.dy / dy,
                                              ).clamped();
                                        })
                                        : null,
                                child: Directionality(
                                  textDirection: contentDirection,
                                  child: Material(
                                    color:
                                        widget.attentionTables.contains(name)
                                            ? cs.errorContainer
                                            : widget.readyTables.contains(name)
                                            ? cs.tertiaryContainer
                                            : busy
                                            ? cs.primaryContainer
                                            : cs.surfaceContainerHigh,
                                    borderRadius: BorderRadius.circular(18),
                                    child: InkWell(
                                      onTap:
                                          _editing
                                              ? null
                                              : () => widget.onOpen(name),
                                      borderRadius: BorderRadius.circular(18),
                                      child: Semantics(
                                        button: !_editing,
                                        label:
                                            '${label('table')} $name, ${widget.tableDetails(name)}, ${widget.statusDetails?.call(name) ?? ''}',
                                        child: Padding(
                                          padding: const EdgeInsets.all(12),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Icon(
                                                    _editing
                                                        ? Icons.drag_indicator
                                                        : Icons
                                                            .table_restaurant_outlined,
                                                    size: 20,
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Expanded(
                                                    child: Text(
                                                      name,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: const TextStyle(
                                                        fontWeight:
                                                            FontWeight.w800,
                                                        fontSize: 20,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              if (widget.statusDetails !=
                                                  null) ...[
                                                const SizedBox(height: 6),
                                                Text(
                                                  widget.statusDetails!(name),
                                                  maxLines: 4,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      Theme.of(
                                                        context,
                                                      ).textTheme.labelMedium,
                                                ),
                                                if (!_editing &&
                                                    widget.onStatus != null)
                                                  TextButton(
                                                    onPressed:
                                                        () => widget.onStatus!(
                                                          name,
                                                        ),
                                                    child: Text(
                                                      label('status'),
                                                    ),
                                                  ),
                                              ],
                                              const Spacer(),
                                              Text(
                                                widget.tableDetails(name),
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color:
                                                      busy
                                                          ? cs.onPrimaryContainer
                                                          : cs.onSurface,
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
                            );
                          }(),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
