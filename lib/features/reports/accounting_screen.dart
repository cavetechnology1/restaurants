import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/utils/accounting.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/responsive_page_header.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

final accountingExpenseServiceProvider = Provider((_) => ExpenseService());

/// Tax & exports, as on the web and the phone: this till's VAT month by
/// month (when the shop is registered) and its sales, items and expenses
/// as CSV files for the accountant (Excel reads them, Arabic included).
class AccountingScreen extends ConsumerStatefulWidget {
  const AccountingScreen({super.key});

  @override
  ConsumerState<AccountingScreen> createState() => _AccountingScreenState();
}

class _AccountingScreenState extends ConsumerState<AccountingScreen> {
  static const _registeredKey = 'vat_registered';
  static const _rateKey = 'vat_rate';
  String _period = 'month';
  bool _registered = false;
  double _rate = 11;
  final _rateCtrl = TextEditingController(text: '11');
  List<({DateTime date, dynamic order})>? _orders;
  List<LocalExpense> _expenses = const [];
  // A report and its exports belong to one period/session generation. Never
  // publish a completion from a superseded request, including picker results.
  int _generation = 0;
  bool _settingsReady = false;
  bool _failed = false;
  bool _exporting = false;
  // Captured from the loaded range, not recomputed after asynchronous work.
  String _stamp = 'all';
  late final ProviderSubscription<UserSession?> _sessionSubscription;

  bool _current(int generation) => mounted && generation == _generation;
  bool get _ready => _orders != null && _settingsReady && !_failed;

  @override
  void initState() {
    super.initState();
    _sessionSubscription = ref.listenManual(currentUserProvider, (_, next) {
      _settingsReady = false;
      if (next == null) {
        _generation++;
        setState(() {
          _orders = null;
          _expenses = const [];
          _failed = true;
        });
      } else {
        _load();
      }
    });
    _load();
  }

  @override
  void dispose() {
    _generation++;
    _sessionSubscription.close();
    _rateCtrl.dispose();
    super.dispose();
  }

  (DateTime?, DateTime?) _range() {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    return switch (_period) {
      'month' => (DateTime(now.year, now.month), tomorrow),
      'lastMonth' => (
        DateTime(now.year, now.month - 1),
        DateTime(now.year, now.month),
      ),
      '30d' => (DateTime(now.year, now.month, now.day - 29), tomorrow),
      'year' => (DateTime(now.year), tomorrow),
      _ => (null, null),
    };
  }

  Future<void> _saveSettings() async {
    final prefs = ref.read(preferencesServiceProvider);
    await prefs.setString(_registeredKey, '$_registered');
    await prefs.setString(_rateKey, '$_rate');
  }

  Future<void> _load() async {
    if (ref.read(currentUserProvider) == null) return;
    final generation = ++_generation;
    final (from, to) = _range();
    final service = ref.read(orderServiceProvider);
    final expensesService = ref.read(accountingExpenseServiceProvider);
    final prefs = ref.read(preferencesServiceProvider);
    setState(() {
      _orders = null;
      _expenses = const [];
      _failed = false;
    });
    try {
      if (!_settingsReady) {
        final reg = await prefs.getString(_registeredKey);
        final rate =
            double.tryParse(await prefs.getString(_rateKey) ?? '') ?? 11;
        if (!_current(generation)) return;
        _registered = reg == 'true';
        _rate = rate;
        _rateCtrl.text =
            rate == rate.roundToDouble() ? '${rate.toInt()}' : '$rate';
      }
      final orders = await service.listOrders(
        from: from,
        to: to,
        financialEntries: true,
      );
      if (!_current(generation)) return;
      final expenses = await expensesService.list(from: from, to: to);
      if (!_current(generation)) return;
      setState(() {
        _settingsReady = true;
        _stamp = from == null ? 'all' : isoDay(from);
        _orders = [
          for (final o in orders)
            (
              date: DateTime.tryParse(o.createdAt)?.toLocal() ?? DateTime.now(),
              order: o,
            ),
        ];
        _expenses = expenses;
      });
    } catch (_) {
      if (!_current(generation)) return;
      setState(() => _failed = true);
    }
  }

  Future<void> _export(Future<void> Function(int, String) action) async {
    if (!_ready || _exporting) return;
    final generation = _generation;
    final stamp = _stamp;
    setState(() => _exporting = true);
    try {
      await action(generation, stamp);
    } catch (_) {
      if (mounted && _current(generation)) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('accountingExportFailed'),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _save(String name, String content, int generation) async {
    if (!_current(generation)) return;
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final path = await FilePicker.platform.saveFile(
      dialogTitle: name,
      fileName: name,
      type: FileType.custom,
      allowedExtensions: const ['csv'],
    );
    if (path == null || !_current(generation)) return;
    final finalPath = path.toLowerCase().endsWith('.csv') ? path : '$path.csv';
    await File(finalPath).writeAsString(content, encoding: utf8);
    if (_current(generation)) {
      CaveToast.showOn(messenger, '${t.tr('accountingSaved')} $finalPath');
    }
  }

  Future<void> _exportSales(int generation, String stamp) async {
    final t = AppLocalizations.of(context);
    final ar = t.isRtl;
    final header =
        ar
            ? [
              'التاريخ',
              'رقم الإيصال',
              'الزبون',
              'طريقة الدفع',
              'المجموع الفرعي',
              'الخصم',
              'الضريبة',
              'المجموع',
              'المدفوع',
              'المتبقي',
              'العملة',
              'الحالة',
              'الضريبة المحفوظة',
              'مصدر الضريبة',
              'النسبة الحالية المستخدمة (%)',
            ]
            : [
              'Date',
              'Receipt',
              'Customer',
              'Payment method',
              'Subtotal',
              'Discount',
              'VAT',
              'Total',
              'Paid',
              'Owed',
              'Currency',
              'Status',
              'Stored VAT',
              'VAT basis',
              'Current fallback rate (%)',
            ];
    final rows = [
      for (final r in [..._orders!]..sort((a, b) => a.date.compareTo(b.date)))
        () {
          final o = r.order;
          final double total = o.totalAmount;
          final places = accountingPlaces(
            o.currencyCode,
            o.currencyDecimalPlaces,
          );
          final double? vat =
              o.status == 'return_credit'
                  ? o.taxAmount
                  : o.status == 'refunded'
                  ? 0
                  : o.taxAmount != 0
                  ? o.taxAmount
                  : _registered
                  ? (places == null
                      ? null
                      : vatIn(total, _rate, decimalPlaces: places))
                  : 0;
          final fallback =
              o.status != 'return_credit' &&
              o.status != 'refunded' &&
              o.taxAmount == 0;
          final basis =
              o.status == 'refunded'
                  ? 'accountingVatRefundExcluded'
                  : !fallback
                  ? 'accountingVatStored'
                  : !_registered
                  ? 'accountingVatOffBasis'
                  : places == null
                  ? 'accountingVatUnavailableBasis'
                  : 'accountingVatInferredBasis';
          return <Object?>[
            isoDay(r.date),
            o.receiptNumber,
            o.customerName ?? '',
            o.paymentMethod,
            csvNum(o.subtotal),
            csvNum(o.discountAmount),
            vat == null ? null : csvNum(vat),
            csvNum(total),
            csvNum(o.paidAmount),
            csvNum(o.dueAmount),
            o.currencyCode,
            o.status,
            csvNum(o.taxAmount),
            t.tr(basis),
            fallback && vat != null ? csvNum(_registered ? _rate : 0) : null,
          ];
        }(),
    ];
    await _save('sales-$stamp.csv', toCsv(header, rows), generation);
  }

  Future<void> _exportItems(int generation, String stamp) async {
    final ar = AppLocalizations.of(context).isRtl;
    final service = ref.read(orderServiceProvider);
    final rows = <List<Object?>>[];
    for (final r in (_orders ?? const [])) {
      if (r.order.status == 'refunded') continue;
      final items = await service.getItems(r.order.id);
      if (!_current(generation)) return;
      for (final it in items) {
        rows.add([
          isoDay(r.date),
          r.order.receiptNumber,
          it.productName,
          csvNum(it.qty),
          csvNum(it.unitPrice),
          csvNum(it.lineTotal),
        ]);
      }
    }
    final header =
        ar
            ? [
              'التاريخ',
              'رقم الإيصال',
              'المنتج',
              'الكمية',
              'سعر الوحدة',
              'المجموع',
            ]
            : ['Date', 'Receipt', 'Product', 'Quantity', 'Unit price', 'Total'];
    await _save('items-$stamp.csv', toCsv(header, rows), generation);
  }

  Future<void> _exportExpenses(int generation, String stamp) async {
    final t = AppLocalizations.of(context);
    final header =
        t.isRtl
            ? ['التاريخ', 'الفئة', 'المبلغ', 'ملاحظة']
            : ['Date', 'Category', 'Amount', 'Note'];
    final rows = [
      for (final e in _expenses)
        <Object?>[
          isoDay(e.date),
          t.tr('expensesCat_${e.category}'),
          csvNum(e.amount),
          e.note,
        ],
    ];
    await _save('expenses-$stamp.csv', toCsv(header, rows), generation);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    String money(VatMonth m, double amount) =>
        '${m.currencyCode} ${csvNum(amount)}';
    final orders = _orders;
    ({List<VatMonth> months, VatMonth total})? summary;
    var incompatible = false;
    try {
      summary =
          orders == null
              ? null
              : vatSummary([
                for (final r in orders)
                  (
                    date: r.date,
                    total: (r.order.totalAmount as double),
                    tax: (r.order.taxAmount as double),
                    status: r.order.status as String,
                    currencyCode: r.order.currencyCode as String?,
                    decimalPlaces: r.order.currencyDecimalPlaces as int?,
                  ),
              ], rate: _registered ? _rate : 0);
    } on StateError {
      incompatible = true;
    }

    return AppShell(
      currentRoute: Routes.accounting,
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          ResponsivePageHeader(title: t.tr('accountingTitle')),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
            child: Text(
              t.tr('accountingSubtitle'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                SizedBox(
                  width: 420,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.tr('accountingVat'),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(t.tr('accountingVatRegistered')),
                            value: _registered,
                            onChanged:
                                !_settingsReady
                                    ? null
                                    : (v) {
                                      setState(() => _registered = v);
                                      _saveSettings();
                                    },
                          ),
                          if (_registered)
                            SizedBox(
                              width: 160,
                              child: TextField(
                                controller: _rateCtrl,
                                enabled: _settingsReady,
                                keyboardType: TextInputType.number,
                                decoration: InputDecoration(
                                  labelText: t.tr('accountingVatRate'),
                                  suffixText: '%',
                                ),
                                onChanged: (v) {
                                  final r = double.tryParse(v);
                                  if (r != null && r >= 0 && r <= 50) {
                                    setState(() => _rate = r);
                                    _saveSettings();
                                  }
                                },
                              ),
                            ),
                          const SizedBox(height: 8),
                          if (_settingsReady)
                            Text(
                              _registered
                                  ? t
                                      .tr('accountingVatHint')
                                      .replaceAll('{rate}', _rateCtrl.text)
                                  : t.tr('accountingVatOff'),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 420,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            t.tr('accountingExports'),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            t.tr('accountingExportsHint'),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.download),
                            label: Text(
                              '${t.tr('accountingExportSales')} (${orders?.length ?? 0})',
                            ),
                            onPressed:
                                !_ready || _exporting
                                    ? null
                                    : () => _export(_exportSales),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.download),
                            label: Text(t.tr('accountingExportItems')),
                            onPressed:
                                !_ready || _exporting
                                    ? null
                                    : () => _export(_exportItems),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.download),
                            label: Text(
                              '${t.tr('accountingExportExpenses')} (${_expenses.length})',
                            ),
                            onPressed:
                                !_ready || _exporting
                                    ? null
                                    : () => _export(_exportExpenses),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            t.tr('accountingSummary'),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        DropdownButton<String>(
                          value: _period,
                          underline: const SizedBox.shrink(),
                          items: [
                            for (final (p, key) in const [
                              ('month', 'profitPeriod_month'),
                              ('lastMonth', 'profitPeriod_lastMonth'),
                              ('30d', 'profitPeriod_30d'),
                              ('year', 'accountingThisYear'),
                            ])
                              DropdownMenuItem(
                                value: p,
                                child: Text(t.tr(key)),
                              ),
                          ],
                          onChanged: (v) {
                            setState(() {
                              _period = v ?? 'month';
                              _orders = null;
                            });
                            _load();
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_failed)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(t.tr('accountingLoadFailed')),
                          TextButton.icon(
                            onPressed: _load,
                            icon: const Icon(Icons.refresh),
                            label: Text(t.tr('retry')),
                          ),
                        ],
                      )
                    else if (incompatible)
                      Text(t.tr('accountingCurrencyWarning'))
                    else if (summary == null)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (summary.months.isEmpty)
                      Text(t.tr('accountingNone'))
                    else ...[
                      if (summary.total.inferredVatOrders > 0)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(t.tr('accountingVatInferenceWarning')),
                        ),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          columns: [
                            DataColumn(label: Text(t.tr('accountingMonth'))),
                            DataColumn(label: Text(t.tr('accountingVatBasis'))),
                            DataColumn(
                              label: Text(t.tr('accountingOrders')),
                              numeric: true,
                            ),
                            DataColumn(
                              label: Text(t.tr('accountingSales')),
                              numeric: true,
                            ),
                            DataColumn(
                              label: Text(t.tr('accountingVatCol')),
                              numeric: true,
                            ),
                            DataColumn(
                              label: Text(t.tr('accountingNet')),
                              numeric: true,
                            ),
                          ],
                          rows: [
                            for (final m in [...summary.months, summary.total])
                              DataRow(
                                cells: [
                                  DataCell(
                                    Text(
                                      m.key == 'total'
                                          ? t.tr('accountingTotal')
                                          : m.key,
                                    ),
                                  ),
                                  DataCell(
                                    Text(
                                      m.inferredVatOrders == 0
                                          ? t.tr('accountingVatStored')
                                          : t
                                              .tr('accountingVatInferredCount')
                                              .replaceAll(
                                                '{count}',
                                                '${m.inferredVatOrders}',
                                              ),
                                    ),
                                  ),
                                  DataCell(Text('${m.orders}')),
                                  DataCell(Text(money(m, m.sales))),
                                  DataCell(Text(money(m, m.vat))),
                                  DataCell(Text(money(m, m.net))),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
