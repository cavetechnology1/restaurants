import 'dart:async';
// Settings > Cloud Sync with every provider overridden (no database): each
// state the owner can be in shows the right plain-language card.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_sync_page.dart';

class _SlowSync extends CloudSyncService {
  final done = Completer<CloudSyncResult>();
  int calls = 0;
  @override
  Future<CloudSyncResult> fullSync({
    void Function(int current, int total, String stepName)? onStepProgress,
  }) {
    calls++;
    onStepProgress?.call(0, 0, 'syncInProgress');
    return done.future;
  }
}

LicensePayload _license() => LicensePayload(
  licenseId: 'l1',
  planId: 'p1',
  planName: 'Pro',
  tier: 'pro',
  limits: const {},
  expiresAt: DateTime(2027, 1, 31),
  issuedAt: DateTime(2026, 1, 31),
);

Widget _host({
  String? email,
  String? shopId,
  String? shopName,
  bool posSync = true,
  bool syncOn = true,
  bool online = true,
  int pending = 0,
  LicensePayload? license,
  CloudSyncService? cloud,
  CloudSyncStatus status = const CloudSyncStatus(),
}) {
  return ProviderScope(
    overrides: [
      if (cloud != null) cloudSyncServiceProvider.overrideWithValue(cloud),
      cloudSyncLinkedEmailProvider.overrideWith((_) async => email),
      cloudSyncLinkedShopIdProvider.overrideWith((_) async => shopId),
      cloudSyncLinkedShopNameProvider.overrideWith((_) async => shopName),
      cloudSyncPosSyncEnabledProvider.overrideWith((_) async => posSync),
      cloudSyncEnabledProvider.overrideWith((_) async => syncOn),
      cloudSyncPendingCountProvider.overrideWith((_) async => pending),
      cloudSyncSyncStatusProvider.overrideWith((_) async => status),
      isOnlineProvider.overrideWith((_) => Stream.value(online)),
      posLicenseProvider.overrideWith((_) async => license),
    ],
    child: const MaterialApp(
      localizationsDelegates: [AppLocalizations.delegate],
      supportedLocales: supportedLocales,
      home: Scaffold(body: CloudSyncPage(showSettings: false)),
    ),
  );
}

void main() {
  setUp(() => TestWidgetsFlutterBinding.ensureInitialized());

  testWidgets('Sync now immediately spins and disables repeated clicks', (
    tester,
  ) async {
    final cloud = _SlowSync();
    await tester.pumpWidget(
      _host(email: 'owner@example.com', shopId: 's1', cloud: cloud),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sync now'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(cloud.calls, 1);
    cloud.done.complete(
      const CloudSyncResult(
        success: false,
        pendingCount: 2,
        failures: {'products': 'MISSING_CURRENCY:LBP'},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Sync incomplete'), findsOneWidget);
    expect(find.textContaining('LBP'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('a failed download stays visible with zero pending uploads', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        email: 'owner@example.com',
        shopId: 's1',
        status: CloudSyncStatus(
          lastFullSync: DateTime(2026),
          failures: const {'products': 'MISSING_CURRENCY:LBP'},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Sync incomplete'), findsOneWidget);
    expect(find.textContaining('LBP'), findsOneWidget);
    expect(find.text('Sync now'), findsOneWidget);
    expect(find.text('Everything is synced'), findsNothing);
  });
  testWidgets(
    'held financial order is incomplete even with no pending uploads',
    (tester) async {
      await tester.pumpWidget(
        _host(
          email: 'owner@example.com',
          shopId: 's1',
          status: CloudSyncStatus(
            lastFullSync: DateTime(2026),
            hasOrderReview: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sync incomplete'), findsOneWidget);
      expect(find.textContaining('needs review'), findsOneWidget);
      expect(find.text('Everything is synced'), findsNothing);
    },
  );
  testWidgets('signed out: offline mode, a sign-in prompt, no Sync now', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    expect(find.text('Working offline'), findsOneWidget);
    expect(find.text('Sign in first'), findsOneWidget);
    expect(find.text('Sync now'), findsNothing);
  });

  testWidgets('signed in, no license, no shop', (tester) async {
    await tester.pumpWidget(_host(email: 'rita@example.com'));
    await tester.pumpAndSettle();

    expect(find.text('Signed in as rita@example.com'), findsOneWidget);
    expect(find.text('Sign in first'), findsNothing);
    expect(find.text('Sync now'), findsNothing);
  });

  testWidgets('fully connected and synced shows shop, plan and Sync now', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 's1',
        shopName: 'Rita Market',
        license: _license(),
        status: CloudSyncStatus(
          lastFullSync: DateTime.now().subtract(const Duration(minutes: 5)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Everything is synced'), findsOneWidget);
    expect(find.textContaining('Rita Market'), findsWidgets);
    expect(find.textContaining('5 min ago'), findsOneWidget);
    expect(find.text('Sync now'), findsOneWidget);
  });

  testWidgets('offline with waiting changes reassures and hides Sync now', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 's1',
        shopName: 'Rita Market',
        license: _license(),
        online: false,
        pending: 4,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No internet connection'), findsOneWidget);
    expect(find.textContaining('Changes waiting: 4'), findsOneWidget);
    expect(find.text('Sync now'), findsNothing);
  });

  testWidgets('online with waiting changes says how many are uploading', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 's1',
        shopName: 'Rita Market',
        license: _license(),
        pending: 3,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Waiting to upload: 3'), findsOneWidget);
    expect(find.text('Sync now'), findsOneWidget);
  });

  testWidgets('a plan without POS sync is called out', (tester) async {
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 's1',
        shopName: 'Rita Market',
        posSync: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Your plan does not include POS sync'), findsOneWidget);
    expect(find.text('Sync now'), findsNothing);
  });

  testWidgets('sync switched off never claims to be synced', (tester) async {
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 's1',
        shopName: 'Rita Market',
        license: _license(),
        syncOn: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Sync is off'), findsOneWidget);
    expect(find.text('Everything is synced'), findsNothing);
    expect(find.text('Sync now'), findsNothing);
  });

  testWidgets('sync on but never run offers the first sync', (tester) async {
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 's1',
        shopName: 'Rita Market',
        license: _license(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Not synced yet'), findsOneWidget);
    expect(find.text('Everything is synced'), findsNothing);
    expect(find.text('Sync now'), findsOneWidget);
  });
}
