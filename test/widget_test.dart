// The first-run owner-setup card in isolation (fake auth service, no
// database): validation happens in the form, and a valid submit reaches the
// service and hands the resulting session back.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/features/auth/first_run_setup_card.dart';

class _FakeAuth extends AuthService {
  Map<String, String>? received;

  @override
  Future<UserSession> completeFirstRunSetup({
    required String displayName,
    required String username,
    required String password,
    String? shopName,
    String signInMode = 'password',
    String? pin,
  }) async {
    received = {
      'name': displayName,
      'shop': shopName ?? '',
      'user': username,
      'pass': password,
    };
    return UserSession(
      id: 1,
      username: username,
      displayName: displayName,
      role: 'owner',
    );
  }
}

Widget _host(_FakeAuth auth, void Function(UserSession) onDone) {
  return ProviderScope(
    overrides: [
      localStorageHealthProvider.overrideWith((_) => Stream.value(null)),
      authServiceProvider.overrideWithValue(auth),
      ownerRecoveryKeyProvider.overrideWith((_) async => 'CAVE-TEST-KEY1-ABCD'),
    ],
    child: MaterialApp(
      localizationsDelegates: const [AppLocalizations.delegate],
      supportedLocales: supportedLocales,
      home: Scaffold(
        body: Center(
          child: SingleChildScrollView(
            child: FirstRunSetupCard(onDone: onDone),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('shows setup copy and never a factory password', (tester) async {
    await tester.pumpWidget(_host(_FakeAuth(), (_) {}));
    await tester.pumpAndSettle();

    expect(find.text('Welcome to Cave Restaurants'), findsOneWidget);
    expect(find.text('Create your local account'), findsOneWidget);
    expect(find.textContaining('P@'), findsNothing);
    expect(find.textContaining('Default:'), findsNothing);
  });

  testWidgets('blocks a mismatched password and does not call the service', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1100));
    final auth = _FakeAuth();
    await tester.pumpWidget(_host(auth, (_) {}));
    await tester.pumpAndSettle();

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Rita');
    await tester.enterText(fields.at(1), 'Rita Market');
    await tester.enterText(fields.at(2), 'correct-horse-1');
    await tester.enterText(fields.at(3), 'different-horse-2');
    await tester.tap(find.text('Create your local account'));
    await tester.pumpAndSettle();

    expect(find.text('Passwords do not match.'), findsOneWidget);
    expect(auth.received, isNull);
  });

  testWidgets(
    'valid submit calls the service, shows the recovery key, then finishes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1100));
      final auth = _FakeAuth();
      UserSession? done;
      await tester.pumpWidget(_host(auth, (s) => done = s));
      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'Rita Khoury');
      await tester.enterText(fields.at(1), 'Rita Market');
      await tester.enterText(fields.at(2), 'correct-horse-1');
      await tester.enterText(fields.at(3), 'correct-horse-1');
      await tester.tap(find.text('Create your local account'));
      // The button spinner animates forever behind the dialog, so no settle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(auth.received, {
        'name': 'Rita Khoury',
        'shop': 'Rita Market',
        'user': 'local-owner',
        'pass': 'correct-horse-1',
      });
      expect(find.text('CAVE-TEST-KEY1-ABCD'), findsOneWidget);
      expect(done, isNull); // not until the recovery key is acknowledged

      await tester.tap(find.text('I saved it'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(done?.username, 'local-owner');
    },
  );
}
