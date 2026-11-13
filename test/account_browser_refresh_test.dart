import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/features/settings/widgets/account_tab.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Cloud extends CloudSyncService {
  final first = Completer<String?>();
  int reads = 0;
  @override
  Future<String?> getLinkedEmail() async =>
      ++reads == 1 ? first.future : 'owner@example.test';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('cave_account_refresh_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });
  testWidgets(
    'browser return queued during an old refresh updates sign-in without a legacy profile',
    (tester) async {
      final cloud = _Cloud();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cloudSyncServiceProvider.overrideWithValue(cloud),
            currentUserProvider.overrideWith(
              (_) => const UserSession(
                id: 1,
                username: 'owner',
                displayName: 'Owner',
                role: 'owner',
              ),
            ),
            isOnlineProvider.overrideWith((_) => Stream.value(false)),
          ],
          child: const MaterialApp(
            localizationsDelegates: [AppLocalizations.delegate],
            supportedLocales: supportedLocales,
            home: Scaffold(body: AccountTab()),
          ),
        ),
      );
      for (var i = 0; i < 10 && cloud.reads == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(cloud.reads, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      cloud.first.complete(null);
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      expect(cloud.reads, greaterThanOrEqualTo(2));
      expect(find.text('owner@example.test'), findsNothing);
      expect(find.text('Cave Account'), findsOneWidget);
      expect(
        find.text('Your personal profile is managed in Cave Accounts.'),
        findsOneWidget,
      );
      expect(cloud.reads, greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
