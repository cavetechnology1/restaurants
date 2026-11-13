import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/pending_order_review.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_sync_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language review displays locally and hides when owner signs out',
      (tester) async {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(currentUserProvider.notifier).state = const UserSession(
          id: 1,
          username: 'owner',
          displayName: 'Owner',
          role: 'owner',
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: Locale(language),
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: supportedLocales,
              home: const Scaffold(
                body: PendingOrderReviewDialog(
                  localOwnerId: 1,
                  review: PendingOrderReview(
                    hasMore: false,
                    orders: [
                      PendingOrderReviewItem(
                        receipt: 'receipt-123',
                        createdAt: '2026-01-01',
                        currency: 'USD',
                        due: 5,
                        identity: 'missing',
                        hasConflict: false,
                        cloudOrderReference: 'server-order-123',
                        hasRefreshHold: true,
                        requiresManualReview: true,
                        payments: [
                          PendingPaymentReview(
                            reference: 'payment-456',
                            amount: 2,
                            method: 'cash',
                            paidAt: '2026-01-01',
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('receipt-123'), findsOneWidget);
        expect(find.textContaining('payment-456'), findsOneWidget);
        expect(find.textContaining('server-order-123'), findsOneWidget);
        expect(
          find.text(
            language == 'ar'
                ? 'تجب المراجعة اليدوية. لا يمكن للمزامنة وحدها إزالة هذا التعليق.'
                : 'Manual review is required. Syncing alone cannot clear this hold.',
          ),
          findsOneWidget,
        );
        expect(find.byType(FilledButton), findsNothing);
        container.read(currentUserProvider.notifier).state = null;
        await tester.pumpAndSettle();
        expect(find.text('receipt-123'), findsNothing);
        expect(find.textContaining('payment-456'), findsNothing);
        expect(find.textContaining('server-order-123'), findsNothing);
      },
    );
  }
}
