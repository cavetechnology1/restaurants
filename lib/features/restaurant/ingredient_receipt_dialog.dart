import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/database/app_database.dart';
import '../../core/providers/providers.dart';
import '../../core/services/ingredient_receipt_service.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

final ingredientReceiptServiceProvider = Provider<IngredientReceiptService>(
  (ref) => IngredientReceiptService(AppDatabase.instance.db),
);

/// Read-only persisted receipt, with an explicit single durable print attempt.
class IngredientReceiptDialog extends ConsumerStatefulWidget {
  const IngredientReceiptDialog({
    super.key,
    required this.requestKey,
    required this.actorSession,
    required this.actorId,
    required this.printReceipt,
  });
  final String requestKey;
  final Object actorSession;
  final int actorId;
  final Future<void> Function(IngredientReceipt receipt) printReceipt;
  @override
  ConsumerState<IngredientReceiptDialog> createState() => _ReceiptState();
}

class _ReceiptState extends ConsumerState<IngredientReceiptDialog> {
  IngredientReceipt? receipt;
  bool busy = false;
  String? error;
  bool get same =>
      identical(widget.actorSession, ref.read(currentUserProvider));
  @override
  void initState() {
    super.initState();
    Future.microtask(load);
  }

  Future<void> load() async {
    if (!mounted || !same) {
      return;
    }
    try {
      final value = await ref
          .read(ingredientReceiptServiceProvider)
          .load(requestKey: widget.requestKey, actorId: widget.actorId);
      if (mounted && same) {
        setState(() => receipt = value);
      }
    } catch (_) {
      if (mounted && same) {
        setState(() => error = 'load');
      }
    }
  }

  Future<void> print() async {
    if (busy || !same || receipt == null || receipt!.printAttempted) {
      return;
    }
    setState(() => busy = true);
    bool reserved = false;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (c) => AlertDialog(
              title: Text(
                ingredientText(
                  c,
                  'Print this receipt once?',
                  'طباعة هذا الإيصال مرة واحدة؟',
                ),
              ),
              content: Text(
                ingredientText(
                  c,
                  'If interrupted, output is uncertain. This viewer will not retry automatically.',
                  'إذا انقطعت العملية فلن تكون النتيجة مؤكدة. لن تعاد الطباعة تلقائياً.',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(ingredientText(c, 'Cancel', 'إلغاء')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(
                    ingredientText(c, 'Print once', 'طباعة مرة واحدة'),
                  ),
                ),
              ],
            ),
      );
      if (confirmed != true || !mounted || !same) {
        return;
      }
      final service = ref.read(ingredientReceiptServiceProvider);
      final original = await service.load(
        requestKey: widget.requestKey,
        actorId: widget.actorId,
      );
      if (!mounted || !same) {
        return;
      }
      await service.reservePrint(
        requestKey: widget.requestKey,
        actorId: widget.actorId,
      );
      reserved = true;
      if (mounted) {
        setState(
          () =>
              receipt = IngredientReceipt(
                original.sale,
                original.items,
                original.tenders,
                true,
              ),
        );
      }
      if (!mounted || !same) {
        return;
      }
      await widget.printReceipt(original);
    } catch (_) {
      if (mounted && same) {
        setState(() => error = reserved ? 'print' : 'load');
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if (same) {
          await load();
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentUserProvider);
    String t(String en, String ar) => ingredientText(context, en, ar);
    final r = same ? receipt : null;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(t('Recorded receipt', 'الإيصال المسجل')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!same)
                Text(
                  t(
                    'Session changed. Close and reopen.',
                    'تغيرت الجلسة. أغلق وافتح مجدداً.',
                  ),
                )
              else if (r == null)
                Text(
                  t(
                    'Loading or unavailable receipt',
                    'جارٍ التحميل أو الإيصال غير متاح',
                  ),
                )
              else ...[
                Text(r.sale.receiptNumber),
                for (final item in r.items)
                  Text(
                    '${item.productName} × ${item.qty} · ${item.lineTotal} ${r.sale.currencyCode}',
                  ),
                Text(
                  '${t('Total', 'المجموع')}: ${r.sale.totalAmount} ${r.sale.currencyCode}',
                ),
                for (final tender in r.tenders)
                  Text(
                    '${tender.kind}: ${tender.amount} ${tender.currencyCode}',
                  ),
                if (r.printAttempted)
                  Text(
                    t(
                      'Printing was attempted. Verify the output; no automatic retry. A deliberate reprint is available in order history.',
                      'تمت محاولة الطباعة. تحقق من النتيجة؛ لن تعاد تلقائياً. إعادة الطباعة اليدوية متاحة في سجل الطلبات.',
                    ),
                  ),
              ],
              if (error != null && same)
                Text(
                  t(
                    error == 'print'
                        ? 'Unable to confirm output. Review before any manual reprint.'
                        : 'Receipt unavailable. No new print was started.',
                    error == 'print'
                        ? 'تعذر تأكيد النتيجة. راجع قبل إعادة الطباعة يدوياً.'
                        : 'الإيصال غير متاح. لم تبدأ طباعة جديدة.',
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(t('Close', 'إغلاق')),
          ),
          if (r != null && !r.printAttempted)
            FilledButton(
              onPressed: busy ? null : print,
              child: Text(t('Print receipt', 'طباعة الإيصال')),
            ),
        ],
      ),
    );
  }
}
