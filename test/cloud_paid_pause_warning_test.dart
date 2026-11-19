import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_installation_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_workspace_access.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_workspace_card.dart';

class _Broker implements CloudAccountsBroker {
  int revocations = 0;
  @override
  Future<CloudAccountsGrant> connect() async => CloudAccountsGrant(
    token: 'fictional-account-token',
    issuer: 'https://accounts.cave.technology',
    audience: 'https://cloud.cave.technology',
    clientId: 'cave-restaurants-native',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
  @override
  Future<void> revoke(CloudAccountsGrant grant) async {
    revocations++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Broker broker;
  late CloudWorkspaceAccess access;
  late Future<void> Function() pause;
  var pauseCalls = 0, bindPrepares = 0;
  setUp(() {
    broker = _Broker();
    pauseCalls = 0;
    bindPrepares = 0;
    pause = () async {};
    access = CloudWorkspaceAccess(
      product: 'restaurants',
      broker: broker,
      pausePaidAuthority: () {
        pauseCalls++;
        return pause();
      },
      prepareIntent: (organization) async {
        bindPrepares++;
        return CloudInstallationIntent(
          binding: CloudProductBinding(
            subscription: 'sub',
            organization: organization,
            product: 'restaurants',
            instance: 'installation',
          ),
          key: 'bind-one',
        );
      },
      httpClient: MockClient((r) async {
        final command = jsonDecode(r.body) as Map;
        expect(command['action'], 'workspace.organizations');
        return http.Response(
          jsonEncode({
            'availability': 'indexed',
            'coverage': 'known_memberships_only',
            'organizations': [
              {
                'organization': 'org',
                'name': 'Fictional organization',
                'role': 'owner',
              },
            ],
            'revision': 1,
            'next': null,
          }),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
          },
        );
      }),
    );
  });
  tearDown(() => access.dispose());
  Future<void> until(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 200 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(ready(), isTrue);
    expect(tester.takeException(), isNull);
  }

  Future<void> mount(WidgetTester tester, String language) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloudWorkspaceCard(access: access, cancelOnDispose: false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapConnection(WidgetTester tester) async {
    final button = find.byKey(const Key('workspace-connect'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await until(
      tester,
      () => tester.widget<OutlinedButton>(button).onPressed != null,
    );
  }

  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language confirmed Accounts sign-out still shows independent unconfirmed native pause warning',
      (tester) async {
        await mount(tester, language);
        await tapConnection(tester);
        expect(access.connected, isTrue);
        pause =
            () async =>
                throw StateError('Fictional native pause persistence failure');
        await tapConnection(tester);
        expect(broker.revocations, 1);
        expect(access.connected, isFalse);
        expect(access.paidPausePersistenceFailed, isTrue);
        expect(
          find.byKey(const Key('workspace-paid-pause-warning')),
          findsOneWidget,
        );
        expect(
          find.text(
            language == 'ar'
                ? 'تم قطع الاتصال محلياً؛ لم يتم تأكيد الإلغاء عن بُعد.'
                : 'Disconnected locally; remote revocation is unconfirmed.',
          ),
          findsNothing,
        );
        expect(
          find.text(
            language == 'ar' ? 'ربط حسابات كهف' : 'Connect Cave Accounts',
          ),
          findsOneWidget,
        );
        expect(bindPrepares, 0);
        final warning =
            tester
                .widget<Text>(
                  find.byKey(const Key('workspace-paid-pause-warning')),
                )
                .data!;
        expect(
          warning,
          contains(language == 'ar' ? 'بعد إعادة التشغيل' : 'after restart'),
        );
        expect(
          warning,
          contains(language == 'ar' ? 'العمل المجاني' : 'free offline work'),
        );
      },
    );
    testWidgets(
      '$language asynchronous cancelled pause failure and confirmed clearing update without UI polling',
      (tester) async {
        await tester.runAsync(access.connect);
        await mount(tester, language);
        final delayed = Completer<void>();
        pause = () => delayed.future;
        access.cancelConnect();
        await tester.pump();
        expect(
          find.byKey(const Key('workspace-paid-pause-warning')),
          findsNothing,
        );
        delayed.completeError(
          StateError('Fictional late native persistence failure'),
        );
        await until(
          tester,
          () =>
              find
                  .byKey(const Key('workspace-paid-pause-warning'))
                  .evaluate()
                  .isNotEmpty,
        );
        expect(access.connected, isFalse);
        final before = pauseCalls;
        await tester.pump(const Duration(milliseconds: 100));
        expect(pauseCalls, before);
        pause = () async {};
        await tester.runAsync(access.connect);
        await until(
          tester,
          () =>
              find
                  .byKey(const Key('workspace-paid-pause-warning'))
                  .evaluate()
                  .isEmpty,
        );
        expect(access.paidPausePersistenceFailed, isFalse);
        expect(bindPrepares, 0);
      },
    );
  }
}
