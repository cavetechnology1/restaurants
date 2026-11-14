import 'dart:async';
import 'local_kitchen_recovery_panel.dart';
import 'local_kitchen_print_action.dart';
import '../../core/models/entities.dart';
import '../customer_display/customer_display_service.dart' show MonitorInfo;
import 'kitchen_window/kitchen_window_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../core/database/app_database.dart';
import '../../core/providers/providers.dart';
import '../../core/services/local_kitchen_ticket.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

final localKitchenTicketStoreProvider = Provider<LocalKitchenTicketStore>(
  (ref) => LocalKitchenTicketStore(AppDatabase.instance.db),
);

final kitchenWindowLauncherProvider = Provider<KitchenWindowLauncher>(
  (ref) => KitchenWindowService.instance,
);

/// Main-process local board. No cloud, printer, payment or stock calls.
/// The shell/router owns navigation; a future second window must use a
/// main-process command bridge rather than opening another database itself.
class LocalKitchenBoardScreen extends ConsumerStatefulWidget {
  const LocalKitchenBoardScreen({super.key});
  @override
  ConsumerState<LocalKitchenBoardScreen> createState() =>
      _LocalKitchenBoardScreenState();
}

class _LocalKitchenBoardScreenState
    extends ConsumerState<LocalKitchenBoardScreen> {
  Timer? _timer;
  List<LocalKitchenTicket>? _tickets;
  Object? _owner;
  int _generation = 0;
  bool _loading = false;
  String? _busy, _error;
  String t(String en, String ar) => ingredientText(context, en, ar);
  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (mounted &&
          TickerMode.valuesOf(context).enabled &&
          !_loading &&
          _busy == null) {
        _load();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _generation++;
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    final actor = ref.read(currentUserProvider);
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data =
          actor == null
              ? <LocalKitchenTicket>[]
              : await ref
                  .read(localKitchenTicketStoreProvider)
                  .list(
                    actorId: actor.id,
                    activeOnly: true,
                    limit: 201,
                    authorize:
                        () =>
                            mounted &&
                            identical(actor, ref.read(currentUserProvider)),
                  );
      if (!mounted ||
          generation != _generation ||
          !identical(actor, ref.read(currentUserProvider))) {
        return;
      }
      setState(() {
        _tickets = data;
        _owner = actor;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _tickets = null;
          _error = t(
            'Local kitchen could not be loaded. Refresh before acting.',
            'تعذر تحميل المطبخ المحلي. حدّث قبل تنفيذ أي إجراء.',
          );
        });
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _advance(LocalKitchenTicket ticket, String status) async {
    if (_busy != null) return;
    final actor = ref.read(currentUserProvider);
    if (actor == null || !identical(actor, _owner)) return;
    String reason = 'Operator marked $status';
    if (status == 'cancelled') {
      setState(() => _busy = ticket.ticketId);
      String? answer;
      try {
        answer = await showDialog<String>(
          context: context,
          builder: (_) => _KitchenCancellation(actor: actor),
        );
      } finally {
        if (mounted) setState(() => _busy = null);
      }
      if (answer == null ||
          !mounted ||
          !identical(actor, ref.read(currentUserProvider))) {
        return;
      }
      reason = answer;
    }
    if (!mounted || !identical(actor, ref.read(currentUserProvider))) return;
    setState(() {
      _busy = ticket.ticketId;
      _error = null;
    });
    try {
      await ref
          .read(localKitchenTicketStoreProvider)
          .transition(
            operationId: const Uuid().v4(),
            actorId: actor.id,
            ticketId: ticket.ticketId,
            expectedVersion: ticket.statusVersion,
            status: status,
            reason: reason,
            authorize:
                () =>
                    mounted && identical(actor, ref.read(currentUserProvider)),
          );
    } catch (_) {
      if (mounted && identical(actor, ref.read(currentUserProvider))) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Status not confirmed. Refresh and review; do not assume it changed.',
                'لم تتأكد الحالة. حدّث وراجع؛ لا تفترض أنها تغيرت.',
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = null);
        await _load();
      }
    }
  }

  bool _launching = false;
  Future<void> _openKitchenWindow() async {
    if (_launching) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final actor = container.read(currentUserProvider);
    if (actor == null) return;
    final launcher = container.read(kitchenWindowLauncherProvider);
    if (!launcher.supported) return;
    UserSession? currentUser() {
      try {
        return container.read(currentUserProvider);
      } catch (_) {
        return null;
      }
    }

    setState(() => _launching = true);
    try {
      final displays = await launcher.monitors();
      if (!mounted || !identical(actor, currentUser())) return;
      final selection = await showDialog<String>(
        context: context,
        builder: (_) => _KitchenWindowChoice(actor: actor, displays: displays),
      );
      if (selection == null || !mounted || !identical(actor, currentUser())) {
        return;
      }
      await launcher.open(
        store: container.read(localKitchenTicketStoreProvider),
        actor: actor,
        currentUser: currentUser,
        monitorId: selection.isEmpty ? null : selection,
        language:
            Localizations.localeOf(context).languageCode == 'ar' ? 'ar' : 'en',
      );
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = t(
                'Kitchen window could not open. No staff permissions were changed.',
                'تعذر فتح نافذة المطبخ. لم تتغير صلاحيات الموظفين.',
              ),
        );
      }
    } finally {
      if (mounted) setState(() => _launching = false);
    }
  }

  String _quantity(int micros) {
    final remainder = micros % 1000000;
    return remainder == 0
        ? '${micros ~/ 1000000}'
        : '${micros ~/ 1000000}.${remainder.toString().padLeft(6, '0').replaceFirst(RegExp(r'0+$'), '')}';
  }

  String _label(String status) => switch (status) {
    'queued' => t('Queued', 'بانتظار التحضير'),
    'preparing' => t('Preparing', 'قيد التحضير'),
    'ready' => t('Ready', 'جاهز'),
    'served' => t('Served', 'تم التقديم'),
    _ => t('Cancelled', 'ملغى'),
  };
  @override
  Widget build(BuildContext context) {
    final actor = ref.watch(currentUserProvider);
    final current = identical(actor, _owner);
    final data = current ? _tickets : null;
    final canAdvance =
        actor != null && ['owner', 'manager', 'kitchen'].contains(actor.role);
    final canCancel =
        actor != null && ['owner', 'manager'].contains(actor.role);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .4,
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        t('Local kitchen', 'المطبخ المحلي'),
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      Chip(
                        avatar: const Icon(Icons.computer, size: 18),
                        label: Text(
                          t(
                            'This computer · offline',
                            'هذا الجهاز · دون إنترنت',
                          ),
                        ),
                      ),
                      if (actor != null &&
                          ref.watch(kitchenWindowLauncherProvider).supported)
                        OutlinedButton.icon(
                          key: const Key('local-kitchen-open-window'),
                          onPressed: _launching ? null : _openKitchenWindow,
                          icon: const Icon(Icons.open_in_new),
                          label: Text(
                            t('Open chef window', 'فتح نافذة الطاهي'),
                          ),
                        ),
                      IconButton(
                        key: const Key('local-kitchen-refresh'),
                        tooltip: t('Refresh', 'تحديث'),
                        onPressed: _busy != null ? null : _load,
                        icon: const Icon(Icons.refresh),
                      ),
                    ],
                  ),
                  Text(
                    t(
                      'Only explicitly sent tickets appear here. Payment does not cancel a meal; cancellation never refunds or restores stock.',
                      'تظهر هنا الطلبات المرسلة صراحةً فقط. الدفع لا يلغي الوجبة؛ والإلغاء لا يعيد المال أو المخزون.',
                    ),
                  ),
                  const LocalKitchenRecoveryPanel(),
                  const SizedBox(height: 12),
                  if (_error != null)
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if (data != null && data.length > 200)
                    Text(
                      t(
                        'Showing the oldest 200 active tickets. More remain; refresh as tickets are served.',
                        'تُعرض أقدم ٢٠٠ طلب نشط. توجد طلبات إضافية؛ حدّث عند تقديم الطلبات.',
                      ),
                    ),
                  if (actor == null)
                    Text(
                      t(
                        'Sign in locally to view the kitchen.',
                        'سجّل الدخول محلياً لعرض المطبخ.',
                      ),
                    ),
                  if (actor != null && data == null && _error == null)
                    const LinearProgressIndicator(),
                  if (data != null && data.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        t(
                          'No active local tickets. Send dishes from a table when the local dispatch workflow is configured.',
                          'لا توجد طلبات محلية نشطة. أرسل الأطباق من الطاولة بعد إعداد مسار الإرسال المحلي.',
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (data != null && data.isNotEmpty)
            Expanded(
              child: ListView.builder(
                itemCount: data.length > 200 ? 200 : data.length,
                itemBuilder: (context, index) {
                  final ticket = data[index];
                  final next = switch (ticket.status) {
                    'queued' => 'preparing',
                    'preparing' => 'ready',
                    'ready' => 'served',
                    _ => null,
                  };
                  return Card(
                    key: ValueKey('kitchen-ticket-${ticket.ticketId}'),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${ticket.tableLabel} · ${_label(ticket.status)}',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          Text('${ticket.createdAt} · #${ticket.revision}'),
                          const SizedBox(height: 8),
                          for (final line in ticket.lines)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${_quantity(line.quantityMicros)} × ${line.name}',
                                    style:
                                        Theme.of(context).textTheme.titleMedium,
                                  ),
                                  if (line.note.isNotEmpty) Text(line.note),
                                ],
                              ),
                            ),
                          if (ticket.note.isNotEmpty) Text(ticket.note),
                          LocalKitchenPrintAction(key: ValueKey('print-action-${ticket.ticketId}'), ticket: ticket),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              if (canAdvance && next != null)
                                FilledButton(
                                  key: ValueKey(
                                    'kitchen-advance-${ticket.ticketId}',
                                  ),
                                  onPressed:
                                      _busy != null || _loading
                                          ? null
                                          : () => _advance(ticket, next),
                                  child: Text(_label(next)),
                                ),
                              if (canCancel)
                                TextButton(
                                  key: ValueKey(
                                    'kitchen-cancel-${ticket.ticketId}',
                                  ),
                                  onPressed:
                                      _busy != null || _loading
                                          ? null
                                          : () => _advance(ticket, 'cancelled'),
                                  child: Text(
                                    t('Cancel with reason', 'إلغاء مع السبب'),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _KitchenCancellation extends ConsumerStatefulWidget {
  const _KitchenCancellation({required this.actor});
  final Object actor;
  @override
  ConsumerState<_KitchenCancellation> createState() =>
      _KitchenCancellationState();
}

class _KitchenCancellationState extends ConsumerState<_KitchenCancellation> {
  final _reason = TextEditingController();
  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = identical(widget.actor, ref.watch(currentUserProvider));
    String t(String en, String ar) => ingredientText(context, en, ar);
    return AlertDialog(
      title: Text(t('Cancel kitchen ticket', 'إلغاء طلب المطبخ')),
      content:
          current
              ? SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      t(
                        'Record what happened. This does not refund, restock or infer whether food was prepared.',
                        'سجّل ما حدث. لا يعيد هذا المال أو المخزون ولا يفترض ما إذا كان الطعام قد حُضّر.',
                      ),
                    ),
                    TextField(
                      key: const Key('kitchen-cancel-reason'),
                      controller: _reason,
                      maxLength: 2000,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: t('Reason', 'السبب'),
                      ),
                    ),
                  ],
                ),
              )
              : Text(
                t(
                  'Session changed. Close and review again.',
                  'تغيرت الجلسة. أغلق وراجع مجدداً.',
                ),
              ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('Close', 'إغلاق')),
        ),
        if (current)
          FilledButton(
            key: const Key('kitchen-confirm-cancel'),
            onPressed:
                _reason.text.trim().isEmpty
                    ? null
                    : () => Navigator.pop(context, _reason.text.trim()),
            child: Text(t('Record cancellation', 'تسجيل الإلغاء')),
          ),
      ],
    );
  }
}

class _KitchenWindowChoice extends ConsumerStatefulWidget {
  const _KitchenWindowChoice({required this.actor, required this.displays});
  final UserSession actor;
  final List<MonitorInfo> displays;
  @override
  ConsumerState<_KitchenWindowChoice> createState() =>
      _KitchenWindowChoiceState();
}

class _KitchenWindowChoiceState extends ConsumerState<_KitchenWindowChoice> {
  String selected = '';
  @override
  Widget build(BuildContext context) {
    final current = identical(widget.actor, ref.watch(currentUserProvider));
    final en = Localizations.localeOf(context).languageCode != 'ar';
    return AlertDialog(
      title: Text(en ? 'Open local chef window' : 'فتح نافذة الطاهي المحلية'),
      content:
          current
              ? SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      en
                          ? 'Operating as ${widget.actor.displayName} (${widget.actor.role}). No new permissions are granted. Changing the main session locks this window.'
                          : 'العمل باسم ${widget.actor.displayName} (${widget.actor.role}). لا تُمنح صلاحيات جديدة. تغيير الجلسة الرئيسية يقفل النافذة.',
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: selected,
                      isExpanded: true,
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(
                            en
                                ? 'Movable window on this screen'
                                : 'نافذة متحركة على هذه الشاشة',
                          ),
                        ),
                        for (final d in widget.displays)
                          DropdownMenuItem(
                            value: d.id,
                            child: Text(
                              d.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) => setState(() => selected = v ?? ''),
                    ),
                  ],
                ),
              )
              : Text(
                en
                    ? 'Session changed. Close and try again.'
                    : 'تغيرت الجلسة. أغلق وحاول مجدداً.',
              ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(en ? 'Cancel' : 'إلغاء'),
        ),
        FilledButton(
          key: const Key('kitchen-window-confirm'),
          onPressed: current ? () => Navigator.pop(context, selected) : null,
          child: Text(en ? 'Open as this staff member' : 'فتح باسم هذا الموظف'),
        ),
      ],
    );
  }
}
