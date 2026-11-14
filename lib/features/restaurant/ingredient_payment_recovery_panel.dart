import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/entities.dart';
import '../../core/providers/providers.dart';
import 'offered_payment_recovery_dialog.dart';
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
    this.onRecordTenderRows,
  });
  final IngredientPaymentRecovery payment;
  final bool busy;
  final Future<void> Function(String reason) onNoCash;
  final Future<void> Function(double received, double change) onRecordReceived;
  final Future<void> Function() onRetry, onReview;
  final Future<void> Function()? onViewReceipt;
  final Future<void> Function(List<OrderTenderEntity>, double)?
  onRecordTenderRows;
  @override
  State<IngredientPaymentRecoveryPanel> createState() =>
      _IngredientPaymentRecoveryPanelState();
}

class _IngredientPaymentRecoveryPanelState
    extends State<IngredientPaymentRecoveryPanel> {
  bool _working = false;
  bool _offerDialogOpen = false;
  bool _requestDisposed = false;
  void _disposeRequest() {
    if (!_requestDisposed) {
      _requestDisposed = true;
      _request.dispose();
    }
  }

  late final _request = ValueNotifier<String>(widget.payment.entry.requestKey);
  @override
  void didUpdateWidget(covariant IngredientPaymentRecoveryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _request.value = widget.payment.entry.requestKey;
  }

  @override
  void dispose() {
    // The dialog belongs to the navigator and can outlive this panel.
    // Redact after removal completes, never notify listeners during disposal.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_requestDisposed) _request.value = '';
      if (!_offerDialogOpen) _disposeRequest();
    });
    super.dispose();
  }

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
      builder:
          (_) => _PaymentDeclarationDialog(
            record: false,
            method: payment.basis.paymentMethod,
          ),
    );
    if (values == null || !mounted || payment.entry.requestKey != key) return;
    await widget.onNoCash(values.single);
  });
  Future<void> _record(BuildContext context) => _run(() async {
    final key = payment.entry.requestKey;
    if (payment.basis.paymentMethod == 'due') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(
                ingredientText(
                  ctx,
                  'Confirm unpaid credit sale',
                  'تأكيد بيع آجل غير مدفوع',
                ),
              ),
              content: Text(
                ingredientText(
                  ctx,
                  'No payment is recorded. Retry creates only the original customer receivable.',
                  'لن يسجل دفع. إعادة المحاولة تنشئ الدين الأصلي فقط.',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(ingredientText(ctx, 'Cancel', 'إلغاء')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(ingredientText(ctx, 'Confirm', 'تأكيد')),
                ),
              ],
            ),
      );
      if (confirmed == true && mounted && payment.entry.requestKey == key) {
        await widget.onRecordReceived(0, 0);
      }
      return;
    }
    final offer = payment.basis.offeredPayment;
    if (offer != null) {
      if (widget.onRecordTenderRows == null) {
        throw StateError('SNAPSHOT_RECOVERY_UNAVAILABLE');
      }
      final container = ProviderScope.containerOf(context, listen: false);
      final actor = container.read(currentUserProvider);
      if (actor == null || actor.id != payment.entry.actorId) {
        throw StateError('PAYMENT_ACTOR_CHANGED');
      }
      _offerDialogOpen = true;
      ObservedPaymentRows? observed;
      try {
        observed = await showDialog<ObservedPaymentRows>(
          context: context,
          builder:
              (_) => OfferedPaymentRecoveryDialog(
                offer: offer,
                actor: actor,
                requestKey: key,
                currentRequest: _request,
              ),
        );
      } finally {
        _offerDialogOpen = false;
        if (!mounted) _disposeRequest();
      }
      if (observed == null ||
          !mounted ||
          payment.entry.requestKey != key ||
          !identical(actor, container.read(currentUserProvider))) {
        return;
      }
      await widget.onRecordTenderRows!(observed.rows, observed.paid);
      return;
    }
    final values = await showDialog<List<String>>(
      context: context,
      builder:
          (_) => _PaymentDeclarationDialog(
            record: true,
            method: payment.basis.paymentMethod,
            currency: payment.summary.currencyCode,
            places: payment.basis.decimalPlaces,
            expectedAmount: payment.summary.amount,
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
                  payment.basis.paymentMethod == 'due'
                      ? 'Unpaid credit sale is unresolved. No money was requested.'
                      : payment.basis.paymentMethod == 'whish'
                      ? 'Whish outcome is unknown. Check the original transfer; do not ask for payment again.'
                      : payment.basis.paymentMethod == 'card'
                      ? 'Card outcome is unknown. Check the terminal; do not charge again.'
                      : 'Cash outcome is unknown. Do not collect again.',
                  payment.basis.paymentMethod == 'due'
                      ? 'البيع الآجل لم يحسم. لم يطلب تحصيل مبلغ.'
                      : payment.basis.paymentMethod == 'whish'
                      ? 'نتيجة ويش غير معروفة. راجع التحويل الأصلي ولا تطلب الدفع مجدداً.'
                      : payment.basis.paymentMethod == 'card'
                      ? 'نتيجة البطاقة غير معروفة. راجع الجهاز ولا تخصم مجدداً.'
                      : 'نتيجة النقد غير معروفة. لا تحصّل المبلغ مجدداً.',
                ),
              ),
              TextButton(
                onPressed: busy ? null : () => _noCash(context),
                child: Text(
                  t(
                    payment.basis.paymentMethod == 'due'
                        ? 'Cancel unrecorded credit sale'
                        : payment.basis.paymentMethod == 'whish'
                        ? 'Declare no Whish payment received'
                        : payment.basis.paymentMethod == 'card'
                        ? 'Declare no card payment received'
                        : 'Declare no cash collected',
                    'تأكيد عدم تسجيل الدفع أو الدين',
                  ),
                ),
              ),
              TextButton(
                onPressed: busy ? null : () => _record(context),
                child: Text(
                  t(
                    payment.basis.paymentMethod == 'due'
                        ? 'Confirm original unpaid credit sale'
                        : payment.basis.paymentMethod == 'whish'
                        ? 'Record Whish payment already confirmed'
                        : payment.basis.paymentMethod == 'card'
                        ? 'Record card payment already confirmed'
                        : 'Record cash already received',
                    'تأكيد نتيجة العملية الأصلية',
                  ),
                ),
              ),
            ] else if (payment.receipt == null) ...[
              Text(
                t(
                  payment.basis.paymentMethod == 'due'
                      ? 'The unpaid credit request is frozen. Retry the original sale without collecting money.'
                      : 'Recorded tender is frozen. Retry the original sale without collecting again.',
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
              if (payment.basis.paymentMethod != 'cash') ...[
                Text(
                  '${t('Recorded paid', 'المبلغ المدفوع المسجل')}: ${payment.receipt!.paidAmount.toStringAsFixed(payment.basis.decimalPlaces)} ${payment.summary.currencyCode}',
                ),
                Text(
                  '${t('Remaining due', 'الدين المتبقي')}: ${payment.receipt!.dueAmount.toStringAsFixed(payment.basis.decimalPlaces)} ${payment.summary.currencyCode}',
                ),
                if (payment.receipt!.paidAmount > payment.receipt!.totalAmount)
                  Text(
                    t(
                      'Recorded amount exceeds the sale total. Review manually; no refund or change is issued.',
                      'المبلغ المسجل يتجاوز الإجمالي. راجع يدوياً؛ لن ينفذ استرداد أو إعادة باقي.',
                    ),
                  ),
              ],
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
    this.method = 'cash',
    this.currency = '',
    this.places = 2,
    this.expectedAmount,
  });
  final bool record;
  final String method;
  final String currency;
  final int places;
  final String? expectedAmount;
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
      if (widget.method == 'whish' &&
          (double.tryParse(a) != double.tryParse(widget.expectedAmount ?? '') ||
              double.tryParse(b) != 0)) {
        setState(
          () =>
              error = ingredientText(
                context,
                'Only the full original Whish amount can be recorded. Keep blocked if uncertain.',
                'يمكن تسجيل مبلغ ويش الأصلي كاملاً فقط. أبقِ الحظر عند الشك.',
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
            ? t(
              widget.method == 'whish'
                  ? 'Record Whish payment already confirmed'
                  : widget.method == 'card'
                  ? 'Record card payment already confirmed'
                  : 'Record cash already received',
              'تسجيل دفع تم تأكيده سابقاً',
            )
            : t(
              widget.method == 'due'
                  ? 'Cancel unrecorded credit sale'
                  : widget.method == 'whish'
                  ? 'Declare no Whish payment received'
                  : widget.method == 'card'
                  ? 'Declare no card payment received'
                  : 'Declare no cash collected',
              'تأكيد عدم تسجيل العملية',
            ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.record
                  ? t(
                    widget.method == 'whish'
                        ? 'Verify the original transfer in the Whish app. Record only the full original amount already received. This never requests, charges, or retries a transfer.'
                        : widget.method == 'card'
                        ? 'Check the original terminal transaction before confirming. This records an observed card payment only; it never charges or retries the terminal.'
                        : 'Do not collect again. Enter cash already received and change already handed back, in the original base currency only. Confirm only after checking physical cash. Other currencies remain blocked for manual review.',
                    widget.method == 'whish'
                        ? 'تحقق من التحويل الأصلي في تطبيق ويش. سجل المبلغ الأصلي الكامل المستلم فقط. لا يطلب هذا الإجراء تحويلاً ولا ينفذه أو يعيده.'
                        : widget.method == 'card'
                        ? 'راجع العملية الأصلية على جهاز البطاقة قبل التأكيد. يسجل هذا المبلغ المؤكد فقط ولا ينفذ خصماً أو إعادة محاولة على الجهاز.'
                        : 'لا تحصّل مجدداً. أدخل النقد المستلم والباقي المعاد فعلياً بالعملة الأساسية الأصلية فقط. أكد بعد مراجعة النقد الفعلي. العملات الأخرى تبقى محظورة للمراجعة اليدوية.',
                  )
                  : t(
                    widget.method == 'due'
                        ? 'Cancel only this unrecorded credit sale. No money or refund is involved.'
                        : widget.method == 'whish'
                        ? 'Confirm only after verifying no Whish transfer was received. Closing a dialog is not proof. No refund is issued.'
                        : widget.method == 'card'
                        ? 'Confirm only after verifying no card payment was received. Canceling a dialog is not proof. No refund is issued.'
                        : 'Confirm only if no cash was collected for this request. Closing a dialog is not proof. No refund will be issued.',
                    widget.method == 'due'
                        ? 'ألغِ هذا البيع الآجل غير المسجل فقط. لا يوجد تحصيل أو استرداد مالي.'
                        : widget.method == 'whish'
                        ? 'أكد بعد التحقق من عدم استلام تحويل ويش. إغلاق النافذة ليس دليلاً ولن ينفذ استرداد.'
                        : widget.method == 'card'
                        ? 'أكد بعد التحقق من عدم استلام دفعة البطاقة. إغلاق النافذة ليس دليلاً ولن ينفذ استرداد.'
                        : 'أكد فقط إن لم يتم استلام نقد لهذا الطلب. إغلاق النافذة ليس دليلاً. لن يتم تنفيذ استرداد.',
                  ),
            ),
            if (widget.record) Text(widget.currency),
            if (widget.record && widget.method == 'whish')
              Text('${widget.expectedAmount} ${widget.currency}'),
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
                        ? t(
                          widget.method == 'whish'
                              ? 'Full Whish amount already confirmed'
                              : widget.method == 'card'
                              ? 'Card amount already confirmed'
                              : 'Cash already received',
                          'المبلغ المؤكد سابقاً',
                        )
                        : t('Reason', 'السبب'),
              ),
            ),
            if (widget.record && widget.method == 'cash')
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
                ? t(
                  widget.method == 'whish'
                      ? 'Record verified Whish amount'
                      : widget.method == 'card'
                      ? 'Record verified card amount'
                      : 'Record verified cash',
                  widget.method == 'whish'
                      ? 'تسجيل مبلغ ويش المتحقق منه'
                      : widget.method == 'card'
                      ? 'تسجيل مبلغ البطاقة المتحقق منه'
                      : 'تسجيل النقد المتحقق منه',
                )
                : t(
                  widget.method == 'due'
                      ? 'Confirm cancellation of credit sale'
                      : widget.method == 'whish'
                      ? 'Confirm no Whish payment received'
                      : widget.method == 'card'
                      ? 'Confirm no card payment received'
                      : 'Confirm no cash collected',
                  widget.method == 'due'
                      ? 'تأكيد إلغاء البيع الآجل'
                      : widget.method == 'whish'
                      ? 'تأكيد عدم استلام دفعة ويش'
                      : widget.method == 'card'
                      ? 'تأكيد عدم استلام دفعة بطاقة'
                      : 'تأكيد عدم استلام نقد',
                ),
          ),
        ),
      ],
    );
  }
}
