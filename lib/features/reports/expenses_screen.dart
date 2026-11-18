import 'package:cave_restaurants/core/utils/saved_calendar_date.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/utils/expenses.dart';
import 'package:cave_restaurants/core/utils/recorded_expenses.dart';
import 'package:cave_restaurants/core/utils/saved_money.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

final recordedExpensesServiceProvider = Provider((_) => ExpenseService());

String _expenseText(LocalExpense e, AppLocalizations t) {
  final code = e.currencyCode;
  if (code == null || code.trim().isEmpty) {
    return '${e.amount} · ${t.tr('recordedExpenseCurrencyUnknown')}';
  }
  final precision = SavedMoneyPrecision(e.currencyDecimalPlaces, [e.amount]);
  return '$code ${precision.formatNumber(e.amount)}${precision.usable ? '' : ' · ${t.tr('recordedExpensePrecisionUnknown')}'}';
}

String _expenseDateText(LocalExpense e, AppLocalizations t) => t
    .tr('recordedExpenseDate')
    .replaceAll('{value}', e.recordedDate ?? e.date.toIso8601String());

/// Local expenses retain their own recorded units. Current settings are used
/// only to capture the explicitly displayed unit of a new expense form.
class ExpensesScreen extends ConsumerStatefulWidget {
  const ExpensesScreen({super.key});
  @override
  ConsumerState<ExpensesScreen> createState() => _ExpensesScreenState();
}

const _periods = ['month', 'lastMonth', '30d', 'year'];

class _ExpensesScreenState extends ConsumerState<ExpensesScreen> {
  late final ExpenseService _service;
  late final ProviderSubscription<UserSession?> _session;
  String _period = 'month';
  List<LocalExpense>? _expenses;
  RecordedExpenseDates? _dates;
  ShopBranch? _thisBranch;
  bool _cloudLinked = false, _failed = false, _editing = false;
  String? _operationError;
  int _generation = 0, _sessionGeneration = 0;
  final _deleting = <int>{};
  @override
  void initState() {
    super.initState();
    _service = ref.read(recordedExpensesServiceProvider);
    _session = ref.listenManual(currentUserProvider, (before, after) {
      if (!identical(before, after)) {
        _sessionGeneration++;
        _generation++;
        _load();
      }
    });
    _start();
  }

  @override
  void dispose() {
    _generation++;
    _session.close();
    super.dispose();
  }

  bool _current(int generation) => mounted && generation == _generation;
  Future<void> _start() async {
    final generation = ++_generation;
    final cloud = ref.read(cloudSyncServiceProvider);
    setState(() {
      _failed = false;
      _expenses = null;
      _dates = null;
    });
    try {
      final branch = await ThisBranch.load();
      if (!_current(generation)) return;
      await _service.copyDueRecurring();
      if (!_current(generation)) return;
      _thisBranch = branch;
      final linked = await cloud.isSyncEnabled();
      if (!_current(generation)) return;
      _cloudLinked = linked;
      if (linked) {
        await cloud.syncExpensesFromCloud();
        if (!_current(generation)) return;
        await cloud.pushAllLocalExpenseEdits();
        if (!_current(generation)) return;
      }
      await _load();
    } catch (_) {
      if (_current(generation)) {
        setState(() {
          _failed = true;
          _expenses = null;
          _dates = null;
        });
      }
    }
  }

  SavedDateRange _range() {
    final captured = DateTime.now();
    final today = SavedCalendarDate.fromDateTime(captured);
    final month = SavedCalendarDate(today.year, today.month, 1);
    final priorEnd = month.shiftDays(-1);
    return switch (_period) {
      'today' => SavedDateRange(start: today, end: today),
      '7d' => SavedDateRange(start: today.shiftDays(-6), end: today),
      '30d' => SavedDateRange(start: today.shiftDays(-29), end: today),
      'lastMonth' => SavedDateRange(
        start: SavedCalendarDate(priorEnd.year, priorEnd.month, 1),
        end: priorEnd,
      ),
      'year' => SavedDateRange(
        start: SavedCalendarDate(today.year, 1, 1),
        end: today,
      ),
      'month' => SavedDateRange(start: month, end: today),
      _ => SavedDateRange(start: month, end: today),
    };
  }

  Future<void> _load() async {
    if (!mounted) return;
    final generation = ++_generation, range = _range();
    setState(() {
      _expenses = null;
      _dates = null;
      _failed = false;
    });
    try {
      final list = await _service.listRecordedDates(range);
      if (_current(generation)) {
        setState(() {
          _expenses = list.expenses;
          _dates = list;
        });
      }
    } catch (_) {
      if (_current(generation)) {
        setState(() {
          _failed = true;
          _expenses = null;
          _dates = null;
        });
      }
    }
  }

  Future<void> _pushSoon() async {
    if (!mounted || !_cloudLinked) return;
    final cloud = ref.read(cloudSyncServiceProvider);
    try {
      await cloud.pushAllLocalExpenseEdits();
      if (mounted) await _load();
    } catch (_) {
      if (mounted) {
        setState(() => _operationError = 'recordedExpenseSyncFailed');
      }
    }
  }

  String _branchName(AppLocalizations t, String? id) {
    if (id == null || id.isEmpty) return t.tr('expensesWholeShop');
    final branch = _thisBranch;
    return branch != null && branch.id == id
        ? branch.localizedName(arabic: t.locale.languageCode == 'ar')
        : t.tr('expensesOtherBranch');
  }

  Future<void> _edit([LocalExpense? expense]) async {
    if (!mounted || _editing) return;
    setState(() => _editing = true);
    bool? saved;
    try {
      saved = await showDialog<bool>(
        context: context,
        builder:
            (_) => _ExpenseDialog(
              expense: expense,
              thisBranch: _thisBranch,
              service: _service,
            ),
      );
    } finally {
      if (mounted) setState(() => _editing = false);
    }
    if (!mounted) return;
    // Also refresh after cancellation: a previously started durable save may
    // have completed after its dialog was dismissed. Dismissal is not rollback.
    await _load();
    if (mounted && saved == true) await _pushSoon();
  }

  Future<void> _delete(LocalExpense expense) async {
    if (_deleting.contains(expense.id)) return;
    setState(() {
      _deleting.add(expense.id);
      _operationError = null;
    });
    final session = ref.read(currentUserProvider);
    final sessionGeneration = _sessionGeneration;
    try {
      final t = AppLocalizations.of(context);
      final ok = await showDialog<bool>(
        context: context,
        builder:
            (c) => AlertDialog(
              content: Text(
                t
                    .tr('expensesDeleteConfirm')
                    .replaceAll(
                      '{category}',
                      t.tr('expensesCat_${expense.category}'),
                    )
                    .replaceAll('{amount}', _expenseText(expense, t)),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(t.tr('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(t.tr('delete')),
                ),
              ],
            ),
      );
      if (!mounted ||
          ok != true ||
          !identical(session, ref.read(currentUserProvider)) ||
          sessionGeneration != _sessionGeneration) {
        return;
      }
      final linked = _cloudLinked;
      await _service.delete(expense.id, cloudLinked: linked);
      if (!mounted) return;
      await _load();
      if (mounted) await _pushSoon();
    } catch (_) {
      if (mounted) {
        setState(() => _operationError = 'recordedExpenseDeleteUnconfirmed');
      }
    } finally {
      if (mounted) setState(() => _deleting.remove(expense.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), list = _expenses;
    final summary = list == null ? null : summarizeRecordedExpenses(list);
    return AppShell(
      currentRoute: Routes.expenses,
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                t.tr('expensesTitle'),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              FilledButton.icon(
                key: const ValueKey('expense-add'),
                onPressed: _editing ? null : () => _edit(),
                icon: const Icon(Icons.add),
                label: Text(t.tr('expensesAdd')),
              ),
              IconButton(
                key: const ValueKey('expense-refresh'),
                onPressed: _load,
                tooltip: t.tr('retry'),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          Text(t.tr('recordedAmountsNotice')),
          if ((_dates?.unassignedDateCount ?? 0) > 0)
            Text(
              t.tr('recordedPartialDateTotals'),
              key: const ValueKey('expenses-date-warning'),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in _periods)
                ChoiceChip(
                  key: ValueKey('expenses-period-$p'),
                  label: Text(t.tr('profitPeriod_$p')),
                  selected: p == _period,
                  onSelected: (_) {
                    setState(() => _period = p);
                    _load();
                  },
                ),
            ],
          ),
          if (_operationError != null)
            Text(
              t.tr(_operationError!),
              key: const ValueKey('expense-operation-error'),
            ),
          if (_failed) ...[
            Text(
              t.tr('recordedSummaryLoadFailed'),
              key: const ValueKey('expenses-error'),
            ),
            TextButton(onPressed: _start, child: Text(t.tr('retry'))),
          ] else if (list == null || summary == null)
            const Center(
              child: CircularProgressIndicator(
                key: ValueKey('expenses-loading'),
              ),
            )
          else ...[
            Text(
              t.tr('recordedEntries').replaceAll('{count}', '${summary.count}'),
              key: const ValueKey('expenses-count'),
            ),
            if (summary.unknownCount > 0)
              Text(
                t
                    .tr('recordedExpensesUnknown')
                    .replaceAll('{count}', '${summary.unknownCount}'),
              ),
            for (final group in summary.currencies)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        group.currencyCode.trim().isEmpty
                            ? t.tr('recordedExpenseCurrencyUnknown')
                            : group.currencyCode,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        group.available
                            ? '${group.currencyCode} ${group.amounts['expenses']}'
                            : t
                                .tr('recordedMoneyUnavailable')
                                .replaceAll(
                                  '{count}',
                                  '${group.unavailableCount}',
                                ),
                        key: ValueKey('expense-total-${group.currencyCode}'),
                        textDirection: TextDirection.ltr,
                      ),
                      for (final category in expenseCategories)
                        for (final subtotal
                            in summarizeRecordedExpenses(
                              list.where(
                                (e) =>
                                    e.category == category &&
                                    (e.currencyCode ?? '') ==
                                        group.currencyCode,
                              ),
                            ).currencies)
                          Text(
                            '${t.tr('expensesCat_$category')}: ${subtotal.available ? '${subtotal.currencyCode} ${subtotal.amounts['expenses']}' : t.tr('recordedUnavailable')}',
                          ),
                    ],
                  ),
                ),
              ),
            if (list.isEmpty)
              CaveEmptyState(
                icon: Icons.inbox_outlined,
                title: t.tr('expensesEmpty'),
              ),
            for (final expense in list)
              Card(
                child: ListTile(
                  key: ValueKey('expense-row-${expense.id}'),
                  leading: Icon(_icon(expense.category)),
                  title: Text(t.tr('expensesCat_${expense.category}')),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _expenseText(expense, t),
                        key: ValueKey('expense-amount-${expense.id}'),
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      Text(
                        [
                          _expenseDateText(expense, t),
                          if (expense.note.isNotEmpty) expense.note,
                          _branchName(t, expense.branchId),
                        ].join(' · '),
                      ),
                      if (expense.recurring || expense.recurringOf != null)
                        Text(
                          t.tr(
                            expense.recurring
                                ? 'expensesRepeats'
                                : 'expensesRepeatCopy',
                          ),
                        ),
                      if (_cloudLinked && expense.syncStatus != 'synced')
                        Text(t.tr('expensesNotSynced')),
                    ],
                  ),
                  trailing: Wrap(
                    children: [
                      IconButton(
                        key: ValueKey('expense-edit-${expense.id}'),
                        tooltip: t.tr('edit'),
                        onPressed:
                            _editing || _deleting.contains(expense.id)
                                ? null
                                : () => _edit(expense),
                        icon: const Icon(Icons.edit_outlined),
                      ),
                      IconButton(
                        key: ValueKey('expense-delete-${expense.id}'),
                        tooltip: t.tr('delete'),
                        onPressed:
                            _deleting.contains(expense.id)
                                ? null
                                : () => _delete(expense),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          Text(t.tr('recordedSavedDatesNotice')),
          if (_dates != null) ...[
            Text(
              '${_dates!.range.start.key} – ${_dates!.range.end.key}',
              key: const ValueKey('expenses-saved-range'),
            ),
            Text(
              t
                  .tr('recordedNoZoneSuffix')
                  .replaceAll('{count}', '${_dates!.noZoneSuffixEntryCount}'),
              key: const ValueKey('expenses-date-no-zone'),
            ),
            if (_dates!.unassignedDateCount > 0) ...[
              Text(
                t
                    .tr('recordedUnassignedSavedDates')
                    .replaceAll('{count}', '${_dates!.unassignedDateCount}'),
                key: const ValueKey('expenses-date-unassigned'),
              ),
              Text(
                t.tr('recordedDateSubsetNotice'),
                key: const ValueKey('expenses-date-partial'),
              ),
            ],
          ],
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

IconData _icon(String category) => switch (category) {
  'rent' => Icons.store_outlined,
  'salaries' => Icons.badge_outlined,
  'utilities' => Icons.bolt_outlined,
  'supplies' => Icons.inventory_2_outlined,
  'transport' => Icons.local_shipping_outlined,
  'maintenance' => Icons.build_outlined,
  'marketing' => Icons.campaign_outlined,
  'taxes' => Icons.account_balance_outlined,
  _ => Icons.receipt_long_outlined,
};
typedef _ExpenseIntent =
    ({
      DateTime date,
      String category,
      double amount,
      String note,
      String branchId,
      bool recurring,
      bool dateChanged,
    });

class _ExpenseDialog extends ConsumerStatefulWidget {
  const _ExpenseDialog({
    required this.expense,
    required this.thisBranch,
    required this.service,
  });
  final LocalExpense? expense;
  final ShopBranch? thisBranch;
  final ExpenseService service;
  @override
  ConsumerState<_ExpenseDialog> createState() => _ExpenseDialogState();
}

class _ExpenseDialogState extends ConsumerState<_ExpenseDialog> {
  late final _amount = TextEditingController(
    text: _amountText(widget.expense?.amount),
  );
  late final _note = TextEditingController(text: widget.expense?.note ?? '');
  late String _category = widget.expense?.category ?? 'rent';
  late DateTime _date = widget.expense?.date ?? DateTime.now();
  late String _branchId = widget.expense?.branchId ?? '';
  late bool _recurring = widget.expense?.recurring ?? false;
  bool _dateChanged = false;
  late final String _creationId = ExpenseService.newCloudId();
  late final UserSession? _originalSession;
  late final ProviderSubscription<UserSession?> _session;
  bool _sessionChanged = false,
      _loadingUnit = true,
      _saving = false,
      _blocked = false;
  int _unitGeneration = 0;
  ExpenseUnit? _unit;
  _ExpenseIntent? _intent;
  String? _error;
  bool get _editable =>
      !_saving &&
      !_blocked &&
      !_sessionChanged &&
      _intent == null &&
      !_loadingUnit &&
      (widget.expense != null || _unit != null);
  @override
  void initState() {
    super.initState();
    _originalSession = ref.read(currentUserProvider);
    _session = ref.listenManual(currentUserProvider, (_, next) {
      if (!identical(_originalSession, next) && mounted) {
        setState(() => _sessionChanged = true);
      }
    });
    if (widget.expense == null) {
      _captureUnit();
    } else {
      _loadingUnit = false;
    }
  }

  static String _amountText(double? v) =>
      v == null
          ? ''
          : v.isFinite && v == v.roundToDouble()
          ? v.toStringAsFixed(0)
          : '$v';
  @override
  void dispose() {
    _unitGeneration++;
    _session.close();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _captureUnit() async {
    final generation = ++_unitGeneration;
    setState(() {
      _loadingUnit = true;
      _error = null;
    });
    ExpenseUnit? unit;
    try {
      unit = await widget.service.captureExpenseUnit();
    } catch (_) {
      /* No guessed unit on failure. */
    }
    if (!mounted || generation != _unitGeneration || _sessionChanged) return;
    setState(() {
      _unit = unit;
      _loadingUnit = false;
    });
  }

  DateTime _savedCivilDate() {
    // The written civil prefix is a picker starting point only. The raw saved
    // timestamp remains untouched unless the user actually chooses a date.
    final raw = widget.expense?.recordedDate;
    if (raw != null) {
      final match = RegExp(
        r'^(\d{4})-(\d{2})-(\d{2})(?:T| |$)',
      ).firstMatch(raw);
      if (match != null) {
        final year = int.parse(match[1]!),
            month = int.parse(match[2]!),
            day = int.parse(match[3]!);
        final civil = DateTime(year, month, day);
        if (civil.year == year && civil.month == month && civil.day == day) {
          return civil;
        }
      }
    }
    final date = widget.expense?.date ?? _date;
    return DateTime(date.year, date.month, date.day);
  }

  DateTime _pickerInitial() =>
      _dateChanged
          ? DateTime(_date.year, _date.month, _date.day)
          : _savedCivilDate();
  Future<void> _save() async {
    if (_saving ||
        _blocked ||
        _sessionChanged ||
        _loadingUnit ||
        (widget.expense == null && _unit == null)) {
      return;
    }
    var intent = _intent;
    if (intent == null) {
      final original = widget.expense;
      final unchanged =
          original != null && _amount.text == _amountText(original.amount);
      final amount =
          unchanged
              ? original.amount
              : double.tryParse(_amount.text.trim().replaceAll(',', '.'));
      final places =
          original?.currencyDecimalPlaces ?? _unit?.currencyDecimalPlaces;
      final hasSavedUnit =
          original != null &&
          (original.currencyCode != null ||
              original.currencyDecimalPlaces != null);
      if (amount == null ||
          (!unchanged &&
              (!amount.isFinite ||
                  amount <= 0 ||
                  ((original == null || hasSavedUnit) &&
                      (places == null ||
                          !fitsSavedMoneyPrecision(amount, places)))))) {
        setState(() => _error = 'recordedExpenseAmountInvalid');
        return;
      }
      intent = (
        date: _date,
        category: _category,
        amount: amount,
        note: _note.text,
        branchId: _branchId,
        recurring: _recurring,
        dateChanged: widget.expense == null || _dateChanged,
      );
      _intent = intent;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final captured = intent;
    try {
      await widget.service.save(
        id: widget.expense?.id,
        date: captured.date,
        category: captured.category,
        amount: captured.amount,
        note: captured.note,
        branchId: captured.branchId,
        recurring: captured.recurring,
        dateChanged: captured.dateChanged,
        currencyCode: widget.expense == null ? _unit!.currencyCode : null,
        currencyDecimalPlaces:
            widget.expense == null ? _unit!.currencyDecimalPlaces : null,
        creationId: widget.expense == null ? _creationId : null,
      );
      if (mounted && !_sessionChanged) Navigator.pop(context, true);
    } on ArgumentError {
      if (mounted) {
        setState(() {
          _intent = null;
          _error = 'recordedExpenseAmountInvalid';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _blocked =
              widget.expense != null ||
              (error is StateError && error.message.startsWith('EXPENSE_'));
          _error = 'recordedExpenseSaveUnconfirmed';
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context),
        existing = widget.expense,
        branch = widget.thisBranch;
    const border = OutlineInputBorder();
    return AlertDialog(
      title: Text(t.tr(existing == null ? 'expensesAdd' : 'expensesEdit')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_loadingUnit)
                const Center(
                  child: CircularProgressIndicator(
                    key: ValueKey('expense-unit-loading'),
                  ),
                )
              else if (existing != null)
                Text(
                  _expenseText(existing, t),
                  key: const ValueKey('expense-recorded-unit'),
                )
              else if (_unit != null)
                Text(
                  t
                      .tr('recordedExpenseEntryUnit')
                      .replaceAll('{code}', _unit!.currencyCode)
                      .replaceAll(
                        '{places}',
                        '${_unit!.currencyDecimalPlaces}',
                      ),
                  key: const ValueKey('expense-entry-unit'),
                )
              else ...[
                Text(t.tr('recordedExpenseUnitUnavailable')),
                TextButton(
                  key: const ValueKey('expense-unit-retry'),
                  onPressed: _sessionChanged ? null : _captureUnit,
                  child: Text(t.tr('retry')),
                ),
              ],
              if (_saving) Text(t.tr('recordedExpenseInFlight')),
              if (_sessionChanged) Text(t.tr('recordedExpenseSessionChanged')),
              if (_error != null)
                Text(t.tr(_error!), key: const ValueKey('expense-save-error')),
              if (_intent != null && !_saving && !_blocked)
                Text(t.tr('recordedExpenseRetryFrozen')),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('expense-amount-input'),
                controller: _amount,
                enabled: _editable,
                autofocus: true,
                textDirection: TextDirection.ltr,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                ],
                decoration: InputDecoration(
                  labelText: t.tr('expensesAmount'),
                  border: border,
                ),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _category,
                decoration: InputDecoration(
                  labelText: t.tr('expensesCategory'),
                  border: border,
                ),
                items: [
                  for (final c in expenseCategories)
                    DropdownMenuItem(
                      value: c,
                      child: Text(t.tr('expensesCat_$c')),
                    ),
                ],
                onChanged:
                    _editable
                        ? (v) => setState(() => _category = v ?? _category)
                        : null,
              ),
              const SizedBox(height: 12),
              InkWell(
                key: const ValueKey('expense-date'),
                onTap:
                    !_editable
                        ? null
                        : () async {
                          final initial = _pickerInitial();
                          final lower = DateTime(2020),
                              upper = DateTime.now().add(
                                const Duration(days: 366),
                              );
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: initial,
                            firstDate:
                                initial.isBefore(lower) ? initial : lower,
                            lastDate: initial.isAfter(upper) ? initial : upper,
                          );
                          if (mounted && _editable && picked != null) {
                            setState(() {
                              _date = picked;
                              final original = _savedCivilDate();
                              _dateChanged =
                                  widget.expense == null ||
                                  picked.year != original.year ||
                                  picked.month != original.month ||
                                  picked.day != original.day;
                            });
                          }
                        },
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: t.tr('expensesDate'),
                    border: border,
                    enabled: _editable,
                    suffixIcon: const Icon(Icons.calendar_today, size: 18),
                  ),
                  child: Text(
                    existing != null && !_dateChanged
                        ? _expenseDateText(existing, t)
                        : MaterialLocalizations.of(
                          context,
                        ).formatMediumDate(_date),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('expense-note-input'),
                controller: _note,
                enabled: _editable,
                decoration: InputDecoration(
                  labelText: t.tr('expensesNote'),
                  border: border,
                ),
              ),
              if (branch != null) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _branchId,
                  decoration: InputDecoration(
                    labelText: t.tr('expensesBranch'),
                    border: border,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: '',
                      child: Text(t.tr('expensesWholeShop')),
                    ),
                    DropdownMenuItem(
                      value: branch.id,
                      child: Text(
                        branch.localizedName(
                          arabic: t.locale.languageCode == 'ar',
                        ),
                      ),
                    ),
                    if (_branchId.isNotEmpty && _branchId != branch.id)
                      DropdownMenuItem(
                        value: _branchId,
                        child: Text(t.tr('expensesOtherBranch')),
                      ),
                  ],
                  onChanged:
                      _editable
                          ? (v) => setState(() => _branchId = v ?? '')
                          : null,
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _recurring,
                title: Text(t.tr('expensesRecurring')),
                subtitle: Text(t.tr('expensesRecurringHelp')),
                onChanged:
                    _editable ? (v) => setState(() => _recurring = v) : null,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('expense-cancel'),
          onPressed: () => Navigator.pop(context, false),
          child: Text(t.tr(_saving || _intent != null ? 'close' : 'cancel')),
        ),
        FilledButton(
          key: const ValueKey('expense-save'),
          onPressed:
              _saving ||
                      _blocked ||
                      _sessionChanged ||
                      _loadingUnit ||
                      (existing == null && _unit == null)
                  ? null
                  : _save,
          child: Text(
            t.tr(_intent != null ? 'recordedExpenseRetrySame' : 'save'),
          ),
        ),
      ],
    );
  }
}
