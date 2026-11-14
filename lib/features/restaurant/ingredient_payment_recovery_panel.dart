import 'package:flutter/material.dart';
import 'ingredient_checkout_adapter.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

/// Deliberate review of a durable journal. Never opens a new cash collection.
class IngredientPaymentRecoveryPanel extends StatefulWidget {
  const IngredientPaymentRecoveryPanel({
    super.key,
    required this.payment,
    required this.busy,
    required this.onNoCash,
    required this.onRecordReceived,
    required this.onRetry,
    required this.onReview,
    this.onViewReceipt,
  });
  final IngredientPaymentRecovery payment;
  final bool busy;
  final Future<void> Function(String reason) onNoCash;
  final Future<void> Function(double received, double change) onRecordReceived;
  final Future<void> Function() onRetry, onReview;
  final Future<void> Function()? onViewReceipt;
  @override
  State<IngredientPaymentRecoveryPanel> createState() =>
      _IngredientPaymentRecoveryPanelState();
}

class _IngredientPaymentRecoveryPanelState
    extends State<IngredientPaymentRecoveryPanel> {
  bool _working = false;
  IngredientPaymentRecovery get payment => widget.payment;
  bool get busy => widget.busy || _working;
  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => _working = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ingredientText(
                context,
                'Invalid or changed payment details. Keep blocked and review.',
                'تفاصيل الدفع غير صالحة أو تغيرت. أبقِ الحظر وراجعها.',
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _noCash(BuildContext context) => _run(() async {
    final key = payment.entry.requestKey;
    final values = await showDialog<List<String>>(
      context: context,
      builder: (_) => const _PaymentDeclarationDialog(record: false),
    );
    if (values == null || !mounted || payment.entry.requestKey != key) return;
    await widget.onNoCash(values.single);
  });
  Future<void> _record(BuildContext context) => _run(() async {
    final key = payment.entry.requestKey;
    final values = await showDialog<List<String>>(
      context: context,
      builder:
          (_) => _PaymentDeclarationDialog(
            record: true,
            currency: payment.summary.currencyCode,
            places: payment.basis.decimalPlaces,
          ),
    );
    if (values == null || !mounted || payment.entry.requestKey != key) return;
    await widget.onRecordReceived(
      double.parse(values[0]),
      double.parse(values[1]),
    );
  });
  @override
  Widget build(BuildContext context) {
    String t(String en, String ar) => ingredientText(context, en, ar);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Durable payment review', 'مراجعة الدفع المحفوظة'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text('${payment.summary.amount} ${payment.summary.currencyCode}'),
            Text(payment.summary.itemsSummary),
            if (payment.summary.tableNumber != null)
              Text('${t('Table', 'الطاولة')} ${payment.summary.tableNumber}'),
            if (payment.awaitingTender) ...[
              Text(
                t(
                  'Cash outcome is unknown. Do not collect again.',
                  'نتيجة النقد غير معروفة. لا تحصّل المبلغ مجدداً.',
                ),
              ),
              TextButton(
                onPressed: busy ? null : () => _noCash(context),
                child: Text(
                  t('Declare no cash collected', 'تأكيد عدم استلام نقد'),
                ),
              ),
              TextButton(
                onPressed: busy ? null : () => _record(context),
                child: Text(
                  t(
                    'Record cash already received',
                    'تسجيل نقد تم استلامه سابقاً',
                  ),
                ),
              ),
            ] else if (payment.receipt == null) ...[
              Text(
                t(
                  'Recorded tender is frozen. Retry the original sale without collecting again.',
                  'الدفع المسجل ثابت. أعد محاولة البيع الأصلي دون تحصيل مجدد.',
                ),
              ),
              FilledButton(
                onPressed: busy ? null : () => _run(widget.onRetry),
                child: Text(
                  t('Retry recorded checkout', 'إعادة محاولة الدفع المسجل'),
                ),
              ),
            ] else ...[
              Text(
                '${t('Receipt', 'الإيصال')}: ${payment.receipt!.receiptNumber}',
              ),
              Text(
                t(
                  'Sale is already recorded. Review the receipt and cart before continuing.',
                  'البيع مسجل بالفعل. راجع الإيصال والسلة قبل المتابعة.',
                ),
              ),
              if (widget.onViewReceipt != null)
                OutlinedButton(
                  onPressed: busy ? null : () => _run(widget.onViewReceipt!),
                  child: Text(
                    t(
                      'View / print recorded receipt',
                      'عرض / طباعة الإيصال المسجل',
                    ),
                  ),
                ),
              FilledButton(
                onPressed: busy ? null : () => _run(widget.onReview),
                child: Text(
                  t('Review recorded receipt', 'مراجعة الإيصال المسجل'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PaymentDeclarationDialog extends StatefulWidget {
  const _PaymentDeclarationDialog({
    required this.record,
    this.currency = '',
    this.places = 2,
  });
  final bool record;
  final String currency;
  final int places;
  @override
  State<_PaymentDeclarationDialog> createState() =>
      _PaymentDeclarationDialogState();
}

class _PaymentDeclarationDialogState extends State<_PaymentDeclarationDialog> {
  final first = TextEditingController(),
      second = TextEditingController(text: '0');
  String? error;
  @override
  void dispose() {
    first.dispose();
    second.dispose();
    super.dispose();
  }

  void _confirm() {
    final a = first.text.trim(), b = second.text.trim();
    if (widget.record) {
      final pattern = RegExp(
        widget.places == 0
            ? r'^\d+$'
            : '^\\d+(?:\\.\\d{1,${widget.places}})?\$',
      );
      if (!pattern.hasMatch(a) ||
          !pattern.hasMatch(b) ||
          double.tryParse(a)?.isFinite != true ||
          double.tryParse(b)?.isFinite != true) {
        setState(
          () =>
              error = ingredientText(
                context,
                'Enter exact nonnegative amounts',
                'أدخل مبالغ دقيقة غير سالبة',
              ),
        );
        return;
      }
      Navigator.pop(context, [a, b]);
    } else {
      if (a.isEmpty || a.length > 200) {
        setState(
          () =>
              error = ingredientText(
                context,
                'Reason is required',
                'السبب مطلوب',
              ),
        );
        return;
      }
      Navigator.pop(context, [a]);
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String en, String ar) => ingredientText(context, en, ar);
    return AlertDialog(
      title: Text(
        widget.record
            ? t('Record cash already received', 'تسجيل نقد تم استلامه سابقاً')
            : t('Declare no cash collected', 'تأكيد عدم استلام نقد'),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.record
                  ? t(
                    'Do not collect again. Enter cash already received and change already handed back, in the original base currency only. Confirm only after checking physical cash. Other currencies remain blocked for manual review.',
                    'لا تحصّل مجدداً. أدخل النقد المستلم والباقي المعاد فعلياً بالعملة الأساسية الأصلية فقط. أكد بعد مراجعة النقد الفعلي. العملات الأخرى تبقى محظورة للمراجعة اليدوية.',
                  )
                  : t(
                    'Confirm only if no cash was collected for this request. Closing a dialog is not proof. No refund will be issued.',
                    'أكد فقط إن لم يتم استلام نقد لهذا الطلب. إغلاق النافذة ليس دليلاً. لن يتم تنفيذ استرداد.',
                  ),
            ),
            if (widget.record) Text(widget.currency),
            TextField(
              controller: first,
              maxLength: widget.record ? null : 200,
              keyboardType:
                  widget.record
                      ? const TextInputType.numberWithOptions(decimal: true)
                      : TextInputType.text,
              decoration: InputDecoration(
                labelText:
                    widget.record
                        ? t('Cash already received', 'النقد المستلم سابقاً')
                        : t('Reason', 'السبب'),
              ),
            ),
            if (widget.record)
              TextField(
                controller: second,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: t(
                    'Change already returned',
                    'الباقي المعاد سابقاً',
                  ),
                ),
              ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('Keep blocked', 'إبقاء الحظر')),
        ),
        TextButton(
          onPressed: _confirm,
          child: Text(
            widget.record
                ? t('Record verified cash', 'تسجيل النقد المتحقق منه')
                : t('Confirm no cash collected', 'تأكيد عدم استلام نقد'),
          ),
        ),
      ],
    );
  }
}
