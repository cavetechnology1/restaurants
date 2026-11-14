import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../core/database/app_database.dart';
import '../../core/models/entities.dart';
import '../../core/providers/providers.dart';
import '../../core/services/local_print_queue.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

// Deliberately empty/unavailable in production: no hardware discovery, output,
// public route or legacy printer preference integration.
final localPrintCatalogProvider = Provider<Set<String>>((ref) => const {});
final localPrintLabelsProvider = Provider<Map<String, String>>(
  (ref) => const {},
);
final localPrintOutputProvider = Provider<LocalPrintOutput?>((ref) => null);
final localPrintQueueFactoryProvider =
    Provider<LocalPrintQueue Function(bool Function(), Set<String>)>(
      (ref) =>
          (authorize, catalog) => LocalPrintQueue(
            AppDatabase.instance.db,
            authorize: authorize,
            destinations: catalog,
          ),
    );

class LocalPrintReviewScreen extends ConsumerStatefulWidget {
  const LocalPrintReviewScreen({super.key});
  @override
  ConsumerState<LocalPrintReviewScreen> createState() =>
      _LocalPrintReviewScreenState();
}

class _LocalPrintReviewScreenState
    extends ConsumerState<LocalPrintReviewScreen> {
  UserSession? _owner;
  Map<LocalPrintRole, String> _routes = {};
  List<Map<String, Object?>> _rows = [];
  int _offset = 0, _generation = 0, _selectionGeneration = 0;
  BuildContext? _dialogContext;
  @override
  void dispose() {
    final dialog = _dialogContext;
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

  bool _busy = false;
  String? _error;
  String t(String en, String ar) => ingredientText(context, en, ar);
  bool _allowed(UserSession? a) =>
      a != null && ['owner', 'manager'].contains(a.role);
  LocalPrintQueue _queue(UserSession a) =>
      ref.read(localPrintQueueFactoryProvider)(
        () => mounted && identical(ref.read(currentUserProvider), a),
        ref.read(localPrintCatalogProvider),
      );
  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  Future<void> _load({int? offset}) async {
    final a = ref.read(currentUserProvider);
    if (!mounted || !_allowed(a) || _busy) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _error = null;
      _owner = a;
      _rows = [];
    });
    try {
      final q = _queue(a!);
      final routes = await q.latestRoutes(actorId: a.id);
      final page = await q.review(
        actorId: a.id,
        limit: 26,
        offset: offset ?? _offset,
      );
      if (!mounted ||
          generation != _generation ||
          !identical(a, ref.read(currentUserProvider))) {
        return;
      }
      setState(() {
        _routes = routes;
        _rows = page;
        _offset = offset ?? _offset;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = t(
            'Unable to load print review. Actions are blocked.',
            'تعذر تحميل مراجعة الطباعة. الإجراءات محظورة.',
          );
          _rows = [];
        });
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _save(LocalPrintRole role, String? destination) async {
    final a = ref.read(currentUserProvider);
    if (_busy || !_allowed(a)) return;
    setState(() => _busy = true);
    try {
      var confirmed = false;
      final ok = await showDialog<bool>(
        context: context,
        builder:
            (context) => Consumer(
              builder: (context, ref, _) {
                _dialogContext = context;
                final valid =
                    mounted && identical(a, ref.watch(currentUserProvider));
                return AlertDialog(
                  title: Text(t('Save printer route?', 'حفظ مسار الطابعة؟')),
                  content: Text(
                    valid
                        ? '${role.name}: ${destination ?? t('Board only for future tickets', 'الشاشة فقط للتذاكر القادمة')}\n${t('Only future queued jobs use this route. Existing jobs keep their destination.', 'يستخدم هذا المسار للمهام الجديدة فقط. تبقى وجهة المهام الحالية كما هي.')}'
                        : t(
                          'Session changed. Close this dialog.',
                          'تغيرت الجلسة. أغلق الحوار.',
                        ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(t('Cancel', 'إلغاء')),
                    ),
                    FilledButton(
                      key: const Key('print-route-confirm'),
                      onPressed:
                          valid
                              ? () {
                                if (confirmed) return;
                                confirmed = true;
                                Navigator.pop(context, true);
                              }
                              : null,
                      child: Text(t('Save', 'حفظ')),
                    ),
                  ],
                );
              },
            ),
      );
      if (ok != true ||
          !mounted ||
          !identical(a, ref.read(currentUserProvider))) {
        return;
      }
      if (destination == null) {
        await _queue(a!).clearDestination(actorId: a.id, role: role);
      } else {
        await _queue(a!).selectDestination(
          actorId: a.id,
          role: role,
          destination: destination,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = t(
                'Route was not saved. Refresh to review.',
                'لم يحفظ المسار. حدّث للمراجعة.',
              ),
        );
      }
    } finally {
      _dialogContext = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _selectionGeneration++;
        });
      }
    }
    if (mounted &&
        _error == null &&
        identical(a, ref.read(currentUserProvider))) {
      await _load();
    }
  }

  Future<void> _attempt(Map<String, Object?> row) async {
    final a = ref.read(currentUserProvider),
        output = ref.read(localPrintOutputProvider);
    if (_busy || !_allowed(a) || output == null) return;
    setState(() => _busy = true);
    final prior = row['attempt_id'] as String?;
    try {
      final reason = await showDialog<String>(
        context: context,
        builder: (context) {
          _dialogContext = context;
          return _PrintConfirmation(actor: a!, row: row);
        },
      );
      if (reason == null ||
          !mounted ||
          !identical(a, ref.read(currentUserProvider)) ||
          !identical(output, ref.read(localPrintOutputProvider))) {
        return;
      }
      await _queue(a!).attempt(
        actorId: a.id,
        jobId: row['job_id'] as String,
        attemptId: const Uuid().v4(),
        priorAttempt: prior,
        reason: reason,
        acknowledgePossibleDuplicate: prior != null,
        output: (envelope) async {
          if (!mounted ||
              !identical(a, ref.read(currentUserProvider)) ||
              !identical(output, ref.read(localPrintOutputProvider))) {
            throw StateError('Print output adapter or session changed');
          }
          await output(envelope);
        },
      );
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = t(
                'Output may have occurred. Do not repeat automatically. Refresh and review the original attempt.',
                'ربما تمت الطباعة. لا تكرر تلقائياً. حدّث وراجع المحاولة الأصلية.',
              ),
        );
      }
      return;
    } finally {
      _dialogContext = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _selectionGeneration++;
        });
      }
    }
    if (mounted &&
        _error == null &&
        identical(a, ref.read(currentUserProvider))) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = ref.watch(currentUserProvider),
        catalog = ref.watch(localPrintCatalogProvider),
        output = ref.watch(localPrintOutputProvider);
    if (!_allowed(a)) {
      return Center(
        child: Text(t('Owner or manager required.', 'يلزم المالك أو المدير.')),
      );
    }
    final visible = identical(a, _owner);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          t('Local printer review', 'مراجعة الطباعة المحلية'),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text(
          output == null
              ? t(
                'Hardware adapter unavailable. This screen does not discover or print to devices.',
                'موصل الطباعة غير متاح. لا تكتشف هذه الشاشة أجهزة ولا تطبع عليها.',
              )
              : t(
                'Explicit output only. Submitted does not confirm paper.',
                'طباعة صريحة فقط. الإرسال لا يؤكد خروج الورق.',
              ),
        ),
        Text(
          t(
            'Separate cashier and kitchen routes. No automatic fallback or retry.',
            'مسارات منفصلة للكاشير والمطبخ. لا تبديل ولا إعادة محاولة تلقائية.',
          ),
        ),
        if (catalog.isEmpty)
          Text(
            t(
              'No local printer catalog supplied.',
              'لم يتم توفير قائمة طابعات محلية.',
            ),
          ),
        for (final role in LocalPrintRole.values)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: DropdownButtonFormField<String>(
              key: ValueKey(
                'print-route-${role.name}-$_selectionGeneration-${visible ? _routes[role] : null}',
              ),
              isExpanded: true,
              initialValue:
                  visible && catalog.contains(_routes[role])
                      ? _routes[role]
                      : null,
              decoration: InputDecoration(
                labelText:
                    role == LocalPrintRole.cashier
                        ? t('Cashier printer', 'طابعة الكاشير')
                        : t('Kitchen printer', 'طابعة المطبخ'),
              ),
              items: [
                for (final id in catalog.toList()..sort())
                  DropdownMenuItem(
                    value: id,
                    child: Text(
                      ref.watch(localPrintLabelsProvider).containsKey(id)
                          ? '${ref.watch(localPrintLabelsProvider)[id]} ($id)'
                          : id,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged:
                  _busy || _error != null || !visible
                      ? null
                      : (value) {
                        if (value != null) _save(role, value);
                      },
            ),
          ),
        TextButton(
          key: const Key('print-kitchen-disable'),
          onPressed:
              _busy ||
                      _error != null ||
                      !visible ||
                      !_routes.containsKey(LocalPrintRole.kitchen)
                  ? null
                  : () => _save(LocalPrintRole.kitchen, null),
          child: Text(
            t(
              'Use board only for future kitchen tickets',
              'استخدام الشاشة فقط لتذاكر المطبخ القادمة',
            ),
          ),
        ),
        if (visible && !_routes.containsKey(LocalPrintRole.kitchen))
          Text(
            t(
              'Future kitchen tickets: board only. Previously queued jobs keep their original printer.',
              'تذاكر المطبخ القادمة: الشاشة فقط. تحتفظ المهام السابقة بطابعتها الأصلية.',
            ),
          ),
        if (_error != null) Text(_error!, key: const Key('print-review-error')),
        if (_busy) const LinearProgressIndicator(),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              key: const Key('print-review-refresh'),
              onPressed: _busy ? null : () => _load(offset: 0),
              child: Text(t('Refresh', 'تحديث')),
            ),
            TextButton(
              key: const Key('print-review-previous'),
              onPressed:
                  _busy || !visible || _offset == 0
                      ? null
                      : () =>
                          _load(offset: (_offset - 25).clamp(0, 2147483647)),
              child: Text(t('Previous', 'السابق')),
            ),
            TextButton(
              key: const Key('print-review-next'),
              onPressed:
                  _busy || !visible || _rows.length <= 25
                      ? null
                      : () => _load(offset: _offset + 25),
              child: Text(t('Next', 'التالي')),
            ),
          ],
        ),
        if (!visible)
          Text(
            t(
              'Session changed. Refresh to load authorized data.',
              'تغيرت الجلسة. حدّث لتحميل البيانات المصرح بها.',
            ),
          ),
        if (visible)
          for (final row in _rows.take(25))
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${row['job_id']} · ${row['role']}'),
                    Text('${row['destination']}'),
                    Text(
                      row['status'] == 'queued'
                          ? t(
                            'Queued; not attempted',
                            'في الانتظار؛ لم تحاول الطباعة',
                          )
                          : row['status'] == 'unknown'
                          ? t(
                            'Unknown output; may already be printed',
                            'نتيجة مجهولة؛ ربما تمت الطباعة',
                          )
                          : t(
                            'Submitted; paper not confirmed',
                            'أرسل؛ خروج الورق غير مؤكد',
                          ),
                    ),
                    FilledButton(
                      key: ValueKey(
                        'print-job-${row['job_id']}-${row['attempt_id']}',
                      ),
                      onPressed:
                          _busy || _error != null || output == null
                              ? null
                              : () => _attempt(row),
                      child: Text(
                        row['attempt_id'] == null
                            ? t('Review attempt', 'مراجعة المحاولة')
                            : t('Review reprint', 'مراجعة إعادة الطباعة'),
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

class _PrintConfirmation extends ConsumerStatefulWidget {
  const _PrintConfirmation({required this.actor, required this.row});
  final UserSession actor;
  final Map<String, Object?> row;
  @override
  ConsumerState<_PrintConfirmation> createState() => _PrintConfirmationState();
}

class _PrintConfirmationState extends ConsumerState<_PrintConfirmation> {
  final _reason = TextEditingController();
  bool _ack = false, _confirmed = false;
  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final valid = identical(widget.actor, ref.watch(currentUserProvider));
    final retry = widget.row['attempt_id'] != null;
    String t(String en, String ar) => ingredientText(context, en, ar);
    return AlertDialog(
      title: Text(t('Review output attempt', 'مراجعة محاولة الطباعة')),
      content: SingleChildScrollView(
        child:
            valid
                ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${widget.row['job_id']}\n${widget.row['destination']}\n${widget.row['payload']}',
                    ),
                    Text(
                      t(
                        'Physical output cannot be guaranteed. A repeat may print a duplicate.',
                        'لا يمكن ضمان خروج الورق. قد تؤدي الإعادة إلى نسخة مكررة.',
                      ),
                    ),
                    if (retry) ...[
                      TextField(
                        key: const Key('print-reprint-reason'),
                        controller: _reason,
                        maxLength: 1000,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: t('Review reason', 'سبب المراجعة'),
                        ),
                      ),
                      CheckboxListTile(
                        key: const Key('print-reprint-ack'),
                        contentPadding: EdgeInsets.zero,
                        value: _ack,
                        onChanged: (v) => setState(() => _ack = v ?? false),
                        title: Text(
                          t(
                            'I accept possible duplicate output.',
                            'أقبل احتمال طباعة نسخة مكررة.',
                          ),
                        ),
                      ),
                    ],
                  ],
                )
                : Text(
                  t(
                    'Session changed. Close this dialog.',
                    'تغيرت الجلسة. أغلق الحوار.',
                  ),
                ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('Cancel', 'إلغاء')),
        ),
        FilledButton(
          key: const Key('print-attempt-confirm'),
          onPressed:
              valid &&
                      !_confirmed &&
                      (!retry || (_ack && _reason.text.trim().isNotEmpty))
                  ? () {
                    if (_confirmed) return;
                    setState(() => _confirmed = true);
                    Navigator.pop(context, _reason.text.trim());
                  }
                  : null,
          child: Text(t('Confirm explicit attempt', 'تأكيد المحاولة الصريحة')),
        ),
      ],
    );
  }
}
