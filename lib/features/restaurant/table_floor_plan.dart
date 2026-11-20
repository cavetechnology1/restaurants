import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_plan.dart';
import 'package:cave_restaurants/core/services/restaurant_floor_service.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart'
    show expandTableRange;

import 'table_layout_dialog.dart';
import 'table_visit_dialog.dart';

typedef SaveFloorConfiguration =
    Future<void> Function(
      List<String> tables,
      Map<String, TablePosition> positions,
      List<String> expectedTables,
      Map<String, TablePosition> expectedPositions,
    );

/// Offline floor editor. Financial operations stay in the existing till.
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
    this.interactive = false,
    this.onSaveConfiguration,
    this.visits = const {},
    this.onVisit,
    this.visitsKnown = true,
    this.editorSession,
  });
  final Object? editorSession;
  final bool canEdit, interactive, visitsKnown;
  final Set<String> attentionTables, readyTables, busyTables;
  final String Function(String)? statusDetails;
  final ValueChanged<String>? onStatus, onVisit;
  final List<String> tables;
  final Map<String, TablePosition> positions;
  final Map<String, TableVisit> visits;
  final Future<void> Function(Map<String, TablePosition>) onSave;
  final SaveFloorConfiguration? onSaveConfiguration;
  final ValueChanged<String> onOpen;
  final String Function(String) tableDetails;
  final Map<String, String> labels;
  @override
  State<TableFloorPlan> createState() => _TableFloorPlanState();
}

class _TableFloorPlanState extends State<TableFloorPlan> {
  bool _editing = false, _saving = false, _failed = false;
  Map<String, TablePosition> _draft = {}, _basePositions = {};
  List<String> _draftTables = [], _baseTables = [];
  String _zone = '';
  final _camera = TransformationController();
  Size? _roomSize, _viewSize;
  String label(String key) => widget.labels[key] ?? key;
  String phrase(String key, String en, String ar) =>
      widget.labels[key] ??
      (Directionality.of(context) == TextDirection.rtl ? ar : en);
  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  void _edit() {
    if (!widget.canEdit) return;
    setState(() {
      _basePositions = Map.of(widget.positions);
      _baseTables = List.of(widget.tables);
      _draft = Map.of(widget.positions);
      _draftTables = List.of(widget.tables);
      for (var i = 0; i < widget.tables.length; i++) {
        _draft.putIfAbsent(
          widget.tables[i],
          () => RestaurantFloorPlan.defaultPosition(i, widget.tables.length),
        );
      }
      _editing = true;
      _failed = false;
      _zone = '';
    });
  }

  Future<void> _save() async {
    if (_saving || !widget.canEdit) return;
    setState(() => _saving = true);
    try {
      if (widget.onSaveConfiguration != null) {
        await widget.onSaveConfiguration!(
          List.of(_draftTables),
          Map.of(_draft),
          List.of(_baseTables),
          Map.of(_basePositions),
        );
      } else {
        await widget.onSave(Map.of(_draft));
      }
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
    if ((!widget.canEdit ||
            !identical(widget.editorSession, oldWidget.editorSession)) &&
        _editing) {
      _editing = false;
      _draft = {};
      _failed = false;
    }
  }

  Future<void> _addTables() async {
    final controller = TextEditingController();
    String? error;
    final names = await showDialog<List<String>>(
      context: context,
      builder:
          (dialogContext) => StatefulBuilder(
            builder:
                (context, rebuild) => AlertDialog(
                  title: Text(
                    phrase('addTables', 'Add tables', 'إضافة طاولات'),
                  ),
                  content: SizedBox(
                    width: 360,
                    child: TextField(
                      controller: controller,
                      autofocus: true,
                      maxLength: 80,
                      decoration: InputDecoration(
                        labelText: phrase(
                          'tableName',
                          'Name or range (e.g. 1–12)',
                          'اسم أو نطاق (مثلاً 1–12)',
                        ),
                        errorText: error,
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(label('cancel')),
                    ),
                    FilledButton(
                      onPressed: () {
                        final values = expandTableRange(controller.text);
                        if (values.isEmpty ||
                            values.any(
                              (n) =>
                                  n.length > 80 ||
                                  n.contains('\u0000') ||
                                  _draftTables.contains(n),
                            ) ||
                            values.length + _draftTables.length > 200) {
                          rebuild(
                            () =>
                                error = phrase(
                                  'invalidTables',
                                  'Use unique names; up to 200 tables.',
                                  'استخدم أسماء فريدة؛ حتى ٢٠٠ طاولة.',
                                ),
                          );
                          return;
                        }
                        Navigator.pop(context, values);
                      },
                      child: Text(phrase('add', 'Add', 'إضافة')),
                    ),
                  ],
                ),
          ),
    );
    // Dialog disposal can finish after its route animation.
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    if (!mounted || !widget.canEdit || !_editing || _saving || names == null) {
      return;
    }
    setState(() {
      _draftTables.addAll(names);
      for (final name in names) {
        _draft[name] = RestaurantFloorPlan.defaultPosition(
          _draftTables.indexOf(name),
          _draftTables.length,
        );
      }
    });
  }

  Future<void> _properties(String name, TablePosition position) async {
    final next = await showTableLayoutDialog(
      context,
      table: name,
      position: position,
      canArchive:
          widget.visitsKnown &&
          !widget.busyTables.contains(name) &&
          (widget.visits[name]?.kind ?? TableVisitKind.available) ==
              TableVisitKind.available,
    );
    if (mounted && widget.canEdit && _editing && !_saving && next != null) {
      setState(() => _draft[name] = next);
    }
  }

  void _fit({bool initial = false}) {
    final room = _roomSize, view = _viewSize;
    if (room == null || view == null) return;
    // Keep narrow displays readable initially; Fit room is an explicit overview.
    if (initial && view.width < 700) {
      _camera.value = Matrix4.identity();
      return;
    }
    final scale = math
        .min(1.0, math.min(view.width / room.width, view.height / room.height))
        .clamp(.15, 2.5);
    _camera.value =
        Matrix4.identity()
          ..setTranslationRaw(
            (view.width - room.width * scale) / 2,
            (view.height - room.height * scale) / 2,
            0,
          )
          ..multiply(Matrix4.diagonal3Values(scale, scale, 1));
  }

  void _zoom(double factor) {
    final view = _viewSize;
    if (view == null) return;
    final old = _camera.value.getMaxScaleOnAxis();
    final next = (old * factor).clamp(.15, 2.5);
    final center = Offset(view.width / 2, view.height / 2);
    final scene = _camera.toScene(center);
    _camera.value =
        Matrix4.identity()
          ..setTranslationRaw(
            center.dx - scene.dx * next,
            center.dy - scene.dy * next,
            0,
          )
          ..multiply(Matrix4.diagonal3Values(next, next, 1));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final direction = Directionality.of(context);
    final positions = _editing ? _draft : widget.positions;
    final tables = _editing ? _draftTables : widget.tables;
    final zones =
        {
            for (final p in positions.values)
              if (p.zone.isNotEmpty) p.zone,
          }.toList()
          ..sort();
    if (_zone.isNotEmpty && !zones.contains(_zone)) _zone = '';
    final visible =
        tables
            .where(
              (n) =>
                  (_editing ||
                      !(positions[n]?.archived ?? false) ||
                      widget.busyTables.contains(n)) &&
                  (_zone.isEmpty || (positions[n]?.zone ?? '') == _zone),
            )
            .toList();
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
                icon: const Icon(Icons.edit_outlined),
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
              if (widget.onSaveConfiguration != null)
                OutlinedButton.icon(
                  onPressed: _saving ? null : _addTables,
                  icon: const Icon(Icons.add_rounded),
                  label: Text(
                    phrase('addTables', 'Add tables', 'إضافة طاولات'),
                  ),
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
            if (widget.onVisit != null) ...[
              _Legend(
                icon: Icons.event_seat_outlined,
                color: cs.secondary,
                text: phrase('reserved', 'Reserved', 'محجوزة'),
              ),
              _Legend(
                icon: Icons.groups_outlined,
                color: cs.primary,
                text: phrase('seated', 'Guests seated', 'ضيوف جالسون'),
              ),
              _Legend(
                icon: Icons.cleaning_services_outlined,
                color: cs.tertiary,
                text: phrase('cleaning', 'Needs cleaning', 'تحتاج تنظيفاً'),
              ),
            ],
          ],
        ),
        if (widget.interactive)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IconButton(
                  tooltip: phrase('zoomOut', 'Zoom out', 'تصغير'),
                  onPressed: () => _zoom(1 / 1.2),
                  icon: const Icon(Icons.remove),
                ),
                IconButton(
                  tooltip: phrase('zoomIn', 'Zoom in', 'تكبير'),
                  onPressed: () => _zoom(1.2),
                  icon: const Icon(Icons.add),
                ),
                OutlinedButton.icon(
                  onPressed: _fit,
                  icon: const Icon(Icons.fit_screen_outlined),
                  label: Text(phrase('fit', 'Fit room', 'احتواء الصالة')),
                ),
                ValueListenableBuilder<Matrix4>(
                  valueListenable: _camera,
                  builder:
                      (_, matrix, child) => Text(
                        '${(matrix.getMaxScaleOnAxis() * 100).round()}%',
                      ),
                ),
                if (zones.isNotEmpty)
                  DropdownButton<String>(
                    value: _zone,
                    onChanged: (value) => setState(() => _zone = value!),
                    items: [
                      DropdownMenuItem(
                        value: '',
                        child: Text(
                          phrase('allZones', 'All rooms', 'كل الغرف'),
                        ),
                      ),
                      for (final zone in zones)
                        DropdownMenuItem(value: zone, child: Text(zone)),
                    ],
                  ),
              ],
            ),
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
            final tileWidth = 208.0 + (scale - 1) * 96;
            final furnitureHeight = 166.0 + (scale - 1) * 64;
            final tileHeight =
                furnitureHeight +
                (widget.statusDetails == null ? 70 : 186) * scale +
                (widget.onVisit == null ? 0 : 64 * scale) +
                (positions.values.any(
                      (p) => p.zone.isNotEmpty || p.seats > 0 || p.archived,
                    )
                    ? 48 * scale
                    : 0) +
                (_editing && widget.onSaveConfiguration != null
                    ? 62 * scale
                    : 0);
            const margin = 32.0;
            final width = math.max(
              tileWidth * 4 + 96 + margin * 2,
              constraints.maxWidth,
            );
            final rows = math.max(1, (tables.length / 4).ceil());
            final height =
                rows * tileHeight + (rows - 1) * 48 + margin * 2 + 96;
            final dx = width - tileWidth - margin * 2,
                dy = height - tileHeight - margin * 2;
            final room = SizedBox(
              width: width,
              height: height,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: CustomPaint(
                  painter: _RoomFloorPainter(cs, _editing),
                  child: Stack(
                    children: [
                      for (final name in visible)
                        () {
                          final position =
                              (positions[name] ??
                                      RestaurantFloorPlan.defaultPosition(
                                        tables.indexOf(name),
                                        tables.length,
                                      ))
                                  .clamped();
                          final attention = widget.attentionTables.contains(
                                name,
                              ),
                              ready = widget.readyTables.contains(name),
                              busy = widget.busyTables.contains(name);
                          final visit =
                              widget.visits[name] ?? const TableVisit();
                          final accent =
                              attention
                                  ? cs.error
                                  : ready
                                  ? cs.tertiary
                                  : busy
                                  ? cs.primary
                                  : switch (visit.kind) {
                                    TableVisitKind.reserved => cs.secondary,
                                    TableVisitKind.seated => cs.primary,
                                    TableVisitKind.cleaning => cs.tertiary,
                                    TableVisitKind.available => cs.outline,
                                  };
                          final tint =
                              attention
                                  ? cs.errorContainer
                                  : ready
                                  ? cs.tertiaryContainer
                                  : busy
                                  ? cs.primaryContainer
                                  : switch (visit.kind) {
                                    TableVisitKind.reserved =>
                                      cs.secondaryContainer,
                                    TableVisitKind.seated =>
                                      cs.primaryContainer,
                                    TableVisitKind.cleaning =>
                                      cs.tertiaryContainer,
                                    TableVisitKind.available =>
                                      cs.surfaceContainerLow,
                                  };
                          final icon =
                              attention
                                  ? Icons.notifications_active_outlined
                                  : ready
                                  ? Icons.restaurant_rounded
                                  : busy
                                  ? Icons.receipt_long_outlined
                                  : visitIcon(visit.kind);
                          final ar = direction == TextDirection.rtl;
                          final metadata = [
                            if (position.zone.isNotEmpty) position.zone,
                            if (position.seats > 0)
                              ar
                                  ? '${position.seats} مقاعد'
                                  : '${position.seats} seats',
                            if (position.archived) ar ? 'مؤرشفة' : 'Archived',
                          ].join(' · ');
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
                              feedback: const SizedBox.shrink(),
                              onDragUpdate: (event) {
                                if (!_editing || _saving || !widget.canEdit) {
                                  return;
                                }
                                final zoom =
                                    widget.interactive
                                        ? _camera.value.getMaxScaleOnAxis()
                                        : 1;
                                setState(
                                  () =>
                                      _draft[name] =
                                          (_draft[name] ?? position)
                                              .copyWith(
                                                x:
                                                    (_draft[name] ?? position)
                                                        .x +
                                                    event.delta.dx / dx / zoom,
                                                y:
                                                    dy == 0
                                                        ? position.y
                                                        : (_draft[name] ??
                                                                    position)
                                                                .y +
                                                            event.delta.dy /
                                                                dy /
                                                                zoom,
                                              )
                                              .clamped(),
                                );
                              },
                              child: Directionality(
                                textDirection: direction,
                                child: Column(
                                  children: [
                                    SizedBox(
                                      height: furnitureHeight,
                                      child: Transform.scale(
                                        scale: position.size,
                                        child: Stack(
                                          alignment: Alignment.center,
                                          children: [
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
                                              left:
                                                  position.shape == 'rectangle'
                                                      ? 33
                                                      : 48,
                                              right:
                                                  position.shape == 'rectangle'
                                                      ? 33
                                                      : 48,
                                              top: 25,
                                              bottom: 25,
                                              child: Material(
                                                color:
                                                    position.archived
                                                        ? cs.surfaceContainerHighest
                                                        : tint,
                                                shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                        position.shape ==
                                                                'round'
                                                            ? 100
                                                            : position.shape ==
                                                                'square'
                                                            ? 12
                                                            : 27,
                                                      ),
                                                  side: BorderSide(
                                                    color: accent.withValues(
                                                      alpha: .75,
                                                    ),
                                                    width: 1.5,
                                                  ),
                                                ),
                                                clipBehavior: Clip.antiAlias,
                                                child: InkWell(
                                                  onTap:
                                                      _editing
                                                          ? null
                                                          : () => widget.onOpen(
                                                            name,
                                                          ),
                                                  child: Semantics(
                                                    button: !_editing,
                                                    label:
                                                        '${label('table')} $name, ${widget.tableDetails(name)}, ${widget.statusDetails?.call(name) ?? ''}${metadata.isEmpty ? '' : ', $metadata'}',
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
                                                                fontSize: 22,
                                                                height: 1.05,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w800,
                                                                color:
                                                                    cs.onSurface,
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
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    if (metadata.isNotEmpty)
                                      Text(
                                        metadata,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.center,
                                        style:
                                            Theme.of(
                                              context,
                                            ).textTheme.labelMedium,
                                      ),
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
                                    if (!widget.visitsKnown)
                                      Text(
                                        phrase(
                                          'unknownAvailability',
                                          'Availability unknown',
                                          'إتاحة الطاولة غير معروفة',
                                        ),
                                        style: TextStyle(color: cs.error),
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
                                      if (!_editing && widget.onStatus != null)
                                        TextButton.icon(
                                          onPressed:
                                              () => widget.onStatus!(name),
                                          icon: const Icon(
                                            Icons.tune_rounded,
                                            size: 16,
                                          ),
                                          style: TextButton.styleFrom(
                                            minimumSize: const Size(48, 44),
                                            backgroundColor: cs.surface
                                                .withValues(alpha: .85),
                                          ),
                                          label: Text(label('status')),
                                        ),
                                    ],
                                    if (!_editing &&
                                        widget.onVisit != null &&
                                        !position.archived)
                                      TextButton.icon(
                                        key: ValueKey('floor-visit-$name'),
                                        onPressed: () => widget.onVisit!(name),
                                        icon: Icon(
                                          visitIcon(visit.kind),
                                          size: 16,
                                        ),
                                        label: Text(
                                          '${visitLabel(visit.kind, ar)}${visit.partySize > 0 ? ' · ${visit.partySize}' : ''}',
                                        ),
                                      ),
                                    if (_editing &&
                                        widget.onSaveConfiguration != null)
                                      OutlinedButton.icon(
                                        key: ValueKey('floor-properties-$name'),
                                        onPressed:
                                            _saving
                                                ? null
                                                : () =>
                                                    _properties(name, position),
                                        icon: const Icon(
                                          Icons.settings_outlined,
                                          size: 16,
                                        ),
                                        label: Text(
                                          phrase(
                                            'properties',
                                            'Table settings',
                                            'إعدادات الطاولة',
                                          ),
                                        ),
                                      ),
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
            );
            if (!widget.interactive) {
              return Directionality(
                textDirection: TextDirection.ltr,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: room,
                ),
              );
            }
            final roomSize = Size(width, height),
                viewSize = Size(constraints.maxWidth, math.min(height, 640));
            if (_roomSize != roomSize || _viewSize != viewSize) {
              _roomSize = roomSize;
              _viewSize = viewSize;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _fit(initial: true);
              });
            }
            return Directionality(
              textDirection: TextDirection.ltr,
              child: SizedBox(
                height: viewSize.height,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: InteractiveViewer(
                    key: const ValueKey('floor-camera'),
                    transformationController: _camera,
                    constrained: false,
                    minScale: .15,
                    maxScale: 2.5,
                    boundaryMargin: const EdgeInsets.all(80),
                    panEnabled: true,
                    scaleEnabled: !_editing,
                    trackpadScrollCausesScale: true,
                    child: room,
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
