import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/entities.dart';
import '../../core/models/offered_payment_snapshot.dart';
import '../../core/providers/providers.dart';
import '../../core/utils/currency_utils.dart';
import '../../core/utils/money.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

class ObservedPaymentRows {
  const ObservedPaymentRows(this.rows, this.paid);
  final List<OrderTenderEntity> rows;
  final double paid;
}

class _ObservedRow {
  _ObservedRow(this.kind, this.currency);
  final String kind;
  String currency;
  final amount = TextEditingController();
}

/// Records an operator's observations only. No collection/provider/print call.
class OfferedPaymentRecoveryDialog extends ConsumerStatefulWidget {
  const OfferedPaymentRecoveryDialog({
    super.key,
    required this.offer,
    required this.actor,
    required this.requestKey,
    required this.currentRequest,
  });
  final OfferedPaymentSnapshot offer;
  final UserSession actor;
  final String requestKey;
  final ValueListenable<String> currentRequest;
  @override
  ConsumerState<OfferedPaymentRecoveryDialog> createState() =>
      _OfferedPaymentRecoveryDialogState();
}

class _OfferedPaymentRecoveryDialogState
    extends ConsumerState<OfferedPaymentRecoveryDialog> {
  late final rows = <_ObservedRow>[
    _ObservedRow('tender', widget.offer.displayCurrency),
  ];
  String? error;
  bool submitted = false;
  bool get valid =>
      identical(widget.actor, ref.read(currentUserProvider)) &&
      widget.currentRequest.value == widget.requestKey;
  String t(String en, String ar) => ingredientText(context, en, ar);
  @override
  void dispose() {
    for (final r in rows) {
      r.amount.dispose();
    }
    super.dispose();
  }

  void submit() {
    if (submitted || !valid) return;
    try {
      final result = <OrderTenderEntity>[];
      for (final r in rows) {
        final c = widget.offer.currencies.singleWhere(
          (c) => c.code == r.currency,
        );
        final value = r.amount.text.trim();
        final pattern = RegExp(
          c.decimalPlaces == 0
              ? r'^\d+$'
              : '^\\d+(?:\\.\\d{1,${c.decimalPlaces}})?\$',
        );
        final amount = double.tryParse(value);
        if (!pattern.hasMatch(value) ||
            amount == null ||
            !amount.isFinite ||
            amount < 0) {
          throw ArgumentError('Invalid observed amount');
        }
        final precision = MoneyPrecision(c.decimalPlaces);
        if (precision.value(precision.units(amount)) != amount) {
          throw ArgumentError('Invalid observed precision');
        }
        final base = convertAmountStrict(
          amount: amount,
          fromCode: r.currency,
          toCode: widget.offer.baseCurrency,
          currencies: widget.offer.currencies,
        );
        result.add(
          OrderTenderEntity(
            id: 0,
            orderId: 0,
            kind: r.kind,
            currencyCode: r.currency,
            amount: amount,
            amountInBase: base,
          ),
        );
      }
      final paid = widget.offer.settlementPaid(result);
      if (!valid) return;
      submitted = true;
      Navigator.pop(
        context,
        ObservedPaymentRows(List.unmodifiable(result), paid),
      );
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              error = t(
                'Amounts do not match the original offer. Verify currencies, received amounts and change. Keep blocked if uncertain.',
                'المبالغ لا تطابق العرض الأصلي. تحقق من العملات والمبالغ المستلمة والباقي. أبقِ الحظر عند الشك.',
              ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentUserProvider);
    return ValueListenableBuilder<String>(
      valueListenable: widget.currentRequest,
      builder: (context, _, __) {
        if (!valid) {
          return AlertDialog(
            content: Text(
              t(
                'Session or request changed. Close and review again.',
                'تغيرت الجلسة أو العملية. أغلق وراجع مجدداً.',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(t('Close', 'إغلاق')),
              ),
            ],
          );
        }
        final offer = widget.offer;
        final cash = offer.method == 'cash';
        return AlertDialog(
          title: Text(
            t(
              'Record original payment observations',
              'تسجيل ملاحظات الدفع الأصلي',
            ),
          ),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t(
                      'Do not collect again. Enter only money already received and change already returned. The original currencies and rates below are frozen; this never charges, refunds or retries a provider.',
                      'لا تحصّل مجدداً. أدخل فقط المال المستلم والباقي المعاد فعلياً. العملات والأسعار أدناه أصلية وثابتة؛ لا ينفذ هذا الإجراء خصماً أو استرداداً أو إعادة محاولة.',
                    ),
                  ),
                  Text(
                    '${offer.method}: ${offer.totalBase.toStringAsFixed(offer.base.decimalPlaces)} ${offer.baseCurrency} / ${offer.offeredTotal.toStringAsFixed(offer.currencies.singleWhere((c) => c.code == offer.displayCurrency).decimalPlaces)} ${offer.displayCurrency}',
                  ),
                  for (final c in offer.currencies)
                    Text('${c.code}: ${c.rateToBase} (${c.decimalPlaces})'),
                  if (offer.whishPhone != null)
                    Text(
                      t(
                        'Original Whish recipient: ${offer.whishPhone}',
                        'مستلم ويش الأصلي: ${offer.whishPhone}',
                      ),
                    ),
                  if (offer.whishQrBase64 != null)
                    Text(
                      t(
                        'Original recipient QR is preserved. Verify the original transfer; no new payment QR is presented.',
                        'رمز المستلم الأصلي محفوظ. تحقق من التحويل الأصلي؛ لا يعرض رمز دفع جديد.',
                      ),
                    ),
                  for (var i = 0; i < rows.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            rows[i].kind == 'change'
                                ? t(
                                  'Change already returned',
                                  'الباقي المعاد فعلياً',
                                )
                                : t(
                                  'Money already received',
                                  'المال المستلم فعلياً',
                                ),
                          ),
                          if (cash)
                            DropdownButtonFormField<String>(
                              key: ValueKey('observed-currency-$i'),
                              initialValue: rows[i].currency,
                              items: [
                                for (final c in offer.currencies)
                                  DropdownMenuItem(
                                    value: c.code,
                                    child: Text(c.code),
                                  ),
                              ],
                              onChanged: (v) {
                                if (v != null && valid) {
                                  setState(() => rows[i].currency = v);
                                }
                              },
                            )
                          else
                            Text(rows[i].currency),
                          TextField(
                            key: ValueKey('observed-amount-$i'),
                            controller: rows[i].amount,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              labelText: t(
                                'Observed amount',
                                'المبلغ المتحقق منه',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (cash)
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          key: const Key('add-observed-tender'),
                          onPressed:
                              rows.length >= 32
                                  ? null
                                  : () => setState(
                                    () => rows.add(
                                      _ObservedRow(
                                        'tender',
                                        offer.displayCurrency,
                                      ),
                                    ),
                                  ),
                          child: Text(
                            t('Add received row', 'إضافة مبلغ مستلم'),
                          ),
                        ),
                        TextButton(
                          key: const Key('add-observed-change'),
                          onPressed:
                              rows.length >= 32
                                  ? null
                                  : () => setState(
                                    () => rows.add(
                                      _ObservedRow(
                                        'change',
                                        offer.displayCurrency,
                                      ),
                                    ),
                                  ),
                          child: Text(
                            t('Add returned change row', 'إضافة باقي معاد'),
                          ),
                        ),
                      ],
                    ),
                  if (error != null)
                    Text(
                      error!,
                      key: const Key('observed-payment-error'),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(t('Keep blocked', 'إبقاء الحظر')),
            ),
            FilledButton(
              key: const Key('confirm-observed-payment'),
              onPressed: submitted ? null : submit,
              child: Text(
                t(
                  'Record verified observations',
                  'تسجيل الملاحظات المتحقق منها',
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
