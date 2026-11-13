import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/utils/expenses.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Expenses: rent, salaries, bills and the rest, so Profit can show what's
/// left after them. Kept on this computer (works offline) and synced with
/// the web and phone apps when the shop is linked. Owner and managers.
class ExpensesScreen extends ConsumerStatefulWidget {
  const ExpensesScreen({super.key});

  @override
  ConsumerState<ExpensesScreen> createState() => _ExpensesScreenState();
}

const _periods = ['month', 'lastMonth', '30d', 'year'];

class _ExpensesScreenState extends ConsumerState<ExpensesScreen> {
  final _service = ExpenseService();
  String _period = 'month';
  List<LocalExpense>? _expenses;
  ShopBranch? _thisBranch;
  bool _cloudLinked = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    _thisBranch = await ThisBranch.load();
    await _service.copyDueRecurring();
    await _load();
    // Bring in the ones added on the web or phone, then send ours.
    final cloud = ref.read(cloudSyncServiceProvider);
    _cloudLinked = await cloud.isSyncEnabled();
    if (_cloudLinked) {
      await cloud.syncExpensesFromCloud();
      await cloud.pushAllLocalExpenseEdits();
      await _load();
    }
  }

  (DateTime, DateTime) _range() {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    return switch (_period) {
      'lastMonth' => (
        DateTime(now.year, now.month - 1),
        DateTime(now.year, now.month),
      ),
      '30d' => (DateTime(now.year, now.month, now.day - 29), tomorrow),
      'year' => (DateTime(now.year), tomorrow),
      _ => (DateTime(now.year, now.month), tomorrow),
    };
  }

  Future<void> _load() async {
    final (from, to) = _range();
    final list = await _service.list(from: from, to: to);
    if (mounted) setState(() => _expenses = list);
  }

  /// Sends changes right away when linked (the background sync retries).
  void _pushSoon() {
    if (!_cloudLinked) return;
    ref
        .read(cloudSyncServiceProvider)
        .pushAllLocalExpenseEdits()
        .then((_) => _load());
  }

  String _branchName(AppLocalizations t, String? id) {
    if (id == null || id.isEmpty) return t.tr('expensesWholeShop');
    final b = _thisBranch;
    if (b != null && b.id == id) {
      return b.localizedName(arabic: t.locale.languageCode == 'ar');
    }
    return t.tr('expensesOtherBranch');
  }

  Future<void> _edit([LocalExpense? e]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _ExpenseDialog(expense: e, thisBranch: _thisBranch),
    );
    if (saved == true) {
      await _load();
      _pushSoon();
    }
  }

  Future<void> _delete(LocalExpense e) async {
    final t = AppLocalizations.of(context);
    final money = ref.read(moneyFormatterProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (c) => AlertDialog(
            content: Text(
              t
                  .tr('expensesDeleteConfirm')
                  .replaceAll('{category}', t.tr('expensesCat_${e.category}'))
                  .replaceAll('{amount}', money(e.amount)),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(c).colorScheme.error,
                ),
                onPressed: () => Navigator.pop(c, true),
                child: Text(t.tr('delete')),
              ),
            ],
          ),
    );
    if (ok != true) return;
    await _service.delete(e.id, cloudLinked: _cloudLinked);
    await _load();
    _pushSoon();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final money = ref.watch(moneyFormatterProvider);
    final theme = Theme.of(context);
    final list = _expenses;
    final summary =
        list == null ? null : sumExpenses([for (final e in list) e.line]);
    final dateFormat = MaterialLocalizations.of(context);

    return AppShell(
      currentRoute: Routes.expenses,
      body:
          list == null || summary == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.tr('expensesTitle'),
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(t.tr('expensesSubtitle')),
                          ],
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: () => _edit(),
                        icon: const Icon(Icons.add),
                        label: Text(t.tr('expensesAdd')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final p in _periods)
                        ChoiceChip(
                          label: Text(t.tr('profitPeriod_$p')),
                          selected: _period == p,
                          onSelected: (_) {
                            setState(() => _period = p);
                            _load();
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(t.tr('expensesTotal')),
                          const SizedBox(height: 4),
                          Text(
                            money(summary.total),
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (summary.byCategory.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final c in summary.byCategory)
                                  Chip(
                                    label: Text(
                                      '${t.tr('expensesCat_${c.key}')}: '
                                      '${money(c.value)}',
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (list.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(40),
                      child: CaveEmptyState(icon: Icons.inbox_outlined, title: t.tr('expensesEmpty')),
                    )
                  else
                    Card(
                      child: Column(
                        children: [
                          for (final e in list) ...[
                            ListTile(
                              leading: CircleAvatar(
                                child: Icon(_icon(e.category), size: 20),
                              ),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      t.tr('expensesCat_${e.category}'),
                                    ),
                                  ),
                                  if (e.recurring || e.recurringOf != null)
                                    Padding(
                                      padding: const EdgeInsetsDirectional.only(
                                        start: 6,
                                      ),
                                      child: Tooltip(
                                        message: t.tr(
                                          e.recurring
                                              ? 'expensesRepeats'
                                              : 'expensesRepeatCopy',
                                        ),
                                        child: Icon(
                                          Icons.repeat,
                                          size: 16,
                                          color:
                                              e.recurring
                                                  ? theme.colorScheme.primary
                                                  : theme.disabledColor,
                                        ),
                                      ),
                                    ),
                                  if (_cloudLinked && e.syncStatus != 'synced')
                                    Padding(
                                      padding: const EdgeInsetsDirectional.only(
                                        start: 6,
                                      ),
                                      child: Tooltip(
                                        message: t.tr('expensesNotSynced'),
                                        child: Icon(
                                          Icons.cloud_off,
                                          size: 16,
                                          color: theme.disabledColor,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              subtitle: Text(
                                [
                                  dateFormat.formatMediumDate(e.date),
                                  if (e.note.isNotEmpty) e.note,
                                  if (_thisBranch != null)
                                    _branchName(t, e.branchId),
                                ].join(' · '),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    money(e.amount),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  IconButton(
                                    tooltip: t.tr('edit'),
                                    icon: const Icon(Icons.edit_outlined),
                                    onPressed: () => _edit(e),
                                  ),
                                  IconButton(
                                    tooltip: t.tr('delete'),
                                    icon: Icon(
                                      Icons.delete_outline,
                                      color: theme.colorScheme.error,
                                    ),
                                    onPressed: () => _delete(e),
                                  ),
                                ],
                              ),
                            ),
                            if (e != list.last) const Divider(height: 1),
                          ],
                        ],
                      ),
                    ),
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

class _ExpenseDialog extends StatefulWidget {
  const _ExpenseDialog({required this.expense, required this.thisBranch});

  final LocalExpense? expense;
  final ShopBranch? thisBranch;

  @override
  State<_ExpenseDialog> createState() => _ExpenseDialogState();
}

class _ExpenseDialogState extends State<_ExpenseDialog> {
  late final _amount = TextEditingController(
    text: _amountText(widget.expense?.amount),
  );
  late final _note = TextEditingController(text: widget.expense?.note ?? '');
  late String _category = widget.expense?.category ?? 'rent';
  late DateTime _date = widget.expense?.date ?? DateTime.now();
  late String _branchId = widget.expense?.branchId ?? '';
  late bool _recurring = widget.expense?.recurring ?? false;
  String? _error;

  static String _amountText(double? v) {
    if (v == null) return '';
    return v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v';
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final t = AppLocalizations.of(context);
    final amount = double.tryParse(_amount.text.trim().replaceAll(',', '.'));
    if (amount == null || amount <= 0) {
      setState(() => _error = t.tr('expensesAmountInvalid'));
      return;
    }
    await ExpenseService().save(
      id: widget.expense?.id,
      date: _date,
      category: _category,
      amount: amount,
      note: _note.text,
      branchId: _branchId,
      recurring: _recurring,
    );
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    const border = OutlineInputBorder();
    final branch = widget.thisBranch;
    return AlertDialog(
      title: Text(
        t.tr(widget.expense == null ? 'expensesAdd' : 'expensesEdit'),
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _amount,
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
                  errorText: _error,
                  border: border,
                ),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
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
                onChanged: (v) => setState(() => _category = v ?? _category),
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _date,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now().add(const Duration(days: 366)),
                  );
                  if (picked != null) setState(() => _date = picked);
                },
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: t.tr('expensesDate'),
                    border: border,
                    suffixIcon: const Icon(Icons.calendar_today, size: 18),
                  ),
                  child: Text(
                    MaterialLocalizations.of(context).formatMediumDate(_date),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _note,
                decoration: InputDecoration(
                  labelText: t.tr('expensesNote'),
                  hintText: t.tr('expensesNoteHint'),
                  border: border,
                ),
              ),
              if (branch != null) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue:
                      _branchId.isEmpty || _branchId == branch.id
                          ? _branchId
                          : '',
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
                  ],
                  onChanged: (v) => setState(() => _branchId = v ?? ''),
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _recurring,
                title: Text(t.tr('expensesRecurring')),
                subtitle: Text(t.tr('expensesRecurringHelp')),
                onChanged: (v) => setState(() => _recurring = v),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(t.tr('cancel')),
        ),
        FilledButton(onPressed: _save, child: Text(t.tr('save'))),
      ],
    );
  }
}
