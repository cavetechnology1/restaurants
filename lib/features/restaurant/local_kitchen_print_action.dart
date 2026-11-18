import '../../core/services/isolated_beta_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../core/auth/permissions.dart';
import '../../core/models/entities.dart';
import '../../core/providers/providers.dart';
import '../../core/services/local_kitchen_ticket.dart';
import '../../core/services/local_print_queue.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;
import 'local_print_hardware_screen.dart';
import 'local_print_review_screen.dart';

/// Main-process only. Loading status never discovers devices or emits output.
class LocalKitchenPrintAction extends ConsumerStatefulWidget {
  const LocalKitchenPrintAction({super.key, required this.ticket});
  final LocalKitchenTicket ticket;
  @override
  ConsumerState<LocalKitchenPrintAction> createState() =>
      _LocalKitchenPrintActionState();
}

class _LocalKitchenPrintActionState
    extends ConsumerState<LocalKitchenPrintAction> {
  UserSession? _owner;
  KitchenPrintStatus? _status;
  bool _busy = false;
  String? _error;
  int _generation = 0;
  BuildContext? _dialog;
  String t(String en, String ar) => ingredientText(context, en, ar);
  bool _allowed(UserSession? a) =>
      a != null && roleCan(a.role, Permission.sell);
  bool _same(UserSession a, int generation) =>
      mounted &&
      generation == _generation &&
      identical(a, ref.read(currentUserProvider));
  LocalPrintQueue _queue(UserSession a, int generation, Set<String> catalog) =>
      ref.read(localPrintQueueFactoryProvider)(
        () => _same(a, generation),
        catalog,
      );
  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  @override
  void didUpdateWidget(covariant LocalKitchenPrintAction old) {
    super.didUpdateWidget(old);
    if (old.ticket.ticketId != widget.ticket.ticketId ||
        old.ticket.statusVersion != widget.ticket.statusVersion) {
      _generation++;
      _status = null;
      Future.microtask(_load);
    }
  }

  @override
  void dispose() {
    final dialog = _dialog;
    if (dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.mounted) {
          final route = ModalRoute.of(dialog);
          if (route != null && route.isActive) {
            Navigator.of(dialog).removeRoute(route);
          }
        }
      });
    }
    super.dispose();
  }

  Future<void> _load() async {
    final a = ref.read(currentUserProvider);
    if (!mounted || !_allowed(a) || _busy) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _owner = a;
      _status = null;
      _error = null;
    });
    try {
      final status = await _queue(
        a!,
        generation,
        const {},
      ).kitchenStatus(actorId: a.id, ticketId: widget.ticket.ticketId);
      if (_same(a, generation)) setState(() => _status = status);
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(
          () =>
              _error = t(
                'Print status unavailable. Refresh before acting.',
                'حالة الطباعة غير متاحة. حدّث قبل المتابعة.',
              ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _print() async {
    final a = ref.read(currentUserProvider), status = _status;
    if (_busy ||
        !_allowed(a) ||
        !identical(a, _owner) ||
        status?.disposition != KitchenPrintDisposition.queued) {
      return;
    }
    if (IsolatedBetaRuntime.enabled) {
      setState(
        () =>
            _error = t(
              'No printer submission was attempted. This ticket remains queued.',
              'لم تُحاول أي عملية إرسال للطابعة. هذه التذكرة ما زالت في الانتظار.',
            ),
      );
      return;
    }
    final generation = _generation, ticketId = widget.ticket.ticketId;
    setState(() => _busy = true);
    try {
      var confirmed = false;
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) {
          _dialog = context;
          return Consumer(
            builder: (context, ref, _) {
              final valid =
                  mounted &&
                  identical(a, ref.watch(currentUserProvider)) &&
                  generation == _generation;
              return AlertDialog(
                title: Text(
                  ingredientText(
                    context,
                    'Print kitchen ticket?',
                    'طباعة تذكرة المطبخ؟',
                  ),
                ),
                content: Text(
                  valid
                      ? '${status!.destination}\n${ingredientText(context, 'This is the frozen OS printer queue. Submission does not prove paper. No automatic retry or alternate printer will be used.', 'هذه قائمة الطابعة المحفوظة في النظام. الإرسال لا يؤكد خروج الورق. لا إعادة تلقائية ولا طابعة بديلة.')}'
                      : ingredientText(
                        context,
                        'Session changed. Close this dialog.',
                        'تغيرت الجلسة. أغلق الحوار.',
                      ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(ingredientText(context, 'Cancel', 'إلغاء')),
                  ),
                  FilledButton(
                    key: const Key('kitchen-print-confirm'),
                    onPressed:
                        valid
                            ? () {
                              if (confirmed) return;
                              confirmed = true;
                              Navigator.pop(context, true);
                            }
                            : null,
                    child: Text(
                      ingredientText(
                        context,
                        'Confirm first print attempt',
                        'تأكيد محاولة الطباعة الأولى',
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      );
      _dialog = null;
      if (ok != true || !_same(a!, generation)) return;
      final current = await _queue(
        a,
        generation,
        const {},
      ).kitchenStatus(actorId: a.id, ticketId: ticketId);
      if (!_same(a, generation) ||
          current.disposition != KitchenPrintDisposition.queued ||
          current.jobId != status!.jobId ||
          current.destination != status.destination) {
        throw StateError('Kitchen print state changed');
      }
      final adapter = ref.read(localPrintHardwareFactoryProvider)(
        () => _same(a, generation),
      );
      final devices =
          await adapter.catalog(); // Explicit confirmed action only.
      if (!_same(a, generation)) return;
      await _queue(
        a,
        generation,
        devices.map((d) => d.id).toSet(),
      ).initialKitchenAttempt(
        actorId: a.id,
        ticketId: ticketId,
        attemptId: const Uuid().v4(),
        output: adapter.submit,
      );
    } catch (_) {
      if (_same(a!, generation)) {
        _error = t(
          'Print not confirmed. Review the original attempt before any repeat.',
          'لم تتأكد الطباعة. راجع المحاولة الأصلية قبل أي إعادة.',
        );
      }
    } finally {
      _dialog = null;
      if (mounted) setState(() => _busy = false);
    }
    if (_same(a, generation)) {
      final error = _error;
      await _load();
      if (mounted && error != null) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<UserSession?>(currentUserProvider, (old, next) {
      if (!identical(old, next)) {
        _generation++;
        _owner = null;
        _status = null;
        _error = null;
        Future.microtask(_load);
      }
    });
    final a = ref.watch(currentUserProvider);
    if (!_allowed(a)) return const SizedBox.shrink();
    final status = identical(a, _owner) ? _status : null;
    final text = switch (status?.disposition) {
      KitchenPrintDisposition.boardOnly => t(
        'Chef screen only; no printer was assigned to this ticket.',
        'شاشة المطبخ فقط؛ لم تعيّن طابعة لهذه التذكرة.',
      ),
      KitchenPrintDisposition.canceled => t(
        'Canceled ticket; printing blocked.',
        'تذكرة ملغاة؛ الطباعة محظورة.',
      ),
      KitchenPrintDisposition.queued => t(
        'Kitchen print queued; not attempted.',
        'طباعة المطبخ في الانتظار؛ لم تُحاول.',
      ),
      KitchenPrintDisposition.attemptedUnknown => t(
        'Output unknown. Ask a manager to review before reprinting.',
        'نتيجة مجهولة. اطلب من المدير المراجعة قبل إعادة الطباعة.',
      ),
      KitchenPrintDisposition.submitted => t(
        'Submitted; paper not confirmed. Reprints require manager review.',
        'أرسلت؛ خروج الورق غير مؤكد. تتطلب الإعادة مراجعة المدير.',
      ),
      _ => t('Print status requires refresh.', 'تحتاج حالة الطباعة إلى تحديث.'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text),
        if (IsolatedBetaRuntime.enabled &&
            status?.disposition == KitchenPrintDisposition.queued)
          Text(
            t(
              'Isolated Beta: this kitchen action cannot submit to a printer. The ticket remains queued.',
              'بيتا معزولة: لا يمكن لهذا الإجراء إرسال مهمة إلى طابعة. تبقى التذكرة في الانتظار.',
            ),
          ),
        if (_error != null) Text(_error!),
        Wrap(
          spacing: 8,
          children: [
            if (status?.disposition == KitchenPrintDisposition.queued)
              OutlinedButton(
                key: ValueKey('kitchen-print-${widget.ticket.ticketId}'),
                onPressed: _busy ? null : _print,
                child: Text(
                  IsolatedBetaRuntime.enabled
                      ? t(
                        'Explain beta print restriction',
                        'توضيح قيد الطباعة في بيتا',
                      )
                      : t('Print kitchen ticket', 'طباعة تذكرة المطبخ'),
                ),
              ),
            TextButton(
              key: ValueKey('kitchen-print-refresh-${widget.ticket.ticketId}'),
              onPressed: _busy ? null : _load,
              child: Text(t('Refresh print status', 'تحديث حالة الطباعة')),
            ),
          ],
        ),
      ],
    );
  }
}
