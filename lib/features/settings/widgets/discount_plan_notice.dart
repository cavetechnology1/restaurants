import 'package:flutter/material.dart';

/// Explain an offer's scope while leaving regular-price checkout available.
class DiscountPlanNotice extends StatelessWidget {
  const DiscountPlanNotice({super.key, required this.language, required this.onContinue, this.planName, this.onChoosePlan});
  final String language;
  final String? planName;
  final VoidCallback onContinue;
  final VoidCallback? onChoosePlan;

  @override
  Widget build(BuildContext context) {
    final ar = language == 'ar';
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: colors.primaryContainer, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [Icon(Icons.info_outline, color: colors.onPrimaryContainer), const SizedBox(width: 8), Expanded(child: Text(
          ar ? 'هذا العرض مخصّص لخطة أخرى' : 'This offer is for a different plan',
          style: TextStyle(color: colors.onPrimaryContainer, fontWeight: FontWeight.w600),
        ))]),
        const SizedBox(height: 8),
        Text(planName == null
          ? (ar ? 'هذا الكود مخصّص لاشتراكات خطط محددة. يمكنك متابعة شراء الإضافات بالسعر العادي.' : 'This code applies to selected subscription plans. You can continue with these add-ons at the regular price.')
          : (ar ? 'لا يشمل هذا الكود $planName. اختر خطة أخرى أو تابع بالسعر العادي.' : 'This code isn’t available for $planName. Choose another plan or continue at the regular price.'),
          style: TextStyle(color: colors.onPrimaryContainer)),
        Wrap(spacing: 8, children: [
          if (onChoosePlan != null) TextButton(onPressed: onChoosePlan, child: Text(ar ? 'اختر خطة أخرى' : 'Choose another plan')),
          TextButton(onPressed: onContinue, child: Text(ar ? 'تابع دون كود' : 'Continue without code')),
        ]),
      ]),
    );
  }
}
