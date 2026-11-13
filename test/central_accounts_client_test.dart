import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';

class _Vault implements CredentialVault {
  final values = <String, String>{};
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  CaveAccountsClient client(
    _Vault vault, {
    String project = 'demo-restaurants-unconfigured',
  }) => CaveAccountsClient(
    accountsOrigin: Uri.parse('http://127.0.0.1:1'),
    productExchange: Uri.parse(
      'http://127.0.0.1:1/api/auth/cave/native-exchange',
    ),
    clientId: 'cave-restaurants-desktop',
    productProjectId: project,
    firebaseApiKey: 'synthetic',
    vault: vault,
    localOnly: true,
  );
  test('default review build leaves central cloud activation off', () {
    expect(CloudSyncService.useCentralAccounts, isFalse);
  });
  test('restored sessions stay in their original Firebase project', () async {
    final vault = _Vault();
    final c = client(vault);
    c.dispose();
    final session = CloudSession(
      productUid: 'original',
      idToken: 'synthetic-id',
      refreshToken: 'synthetic-refresh',
      projectId: 'demo-cave-ai',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
    vault.values['cave.accounts.session.demo-restaurants-unconfigured'] = jsonEncode(
      session.toJson(),
    );
    final scoped = client(vault);
    await expectLater(scoped.restore(), throwsA(isA<CaveAuthException>()));
    scoped.dispose();
  });
  test(
    'a wrong callback state is refused before any network or vault change',
    () async {
      final vault = _Vault();
      final c = client(vault);
      await expectLater(
        c.completeNative(
          code: 'c' * 43,
          state: 'wrong',
          expectedState: 'expected',
          verifier: 'v' * 43,
          redirectUri: Uri.parse('http://127.0.0.1:12345/cave/callback'),
        ),
        throwsA(isA<CaveAuthException>()),
      );
      expect(vault.values, isEmpty);
      c.dispose();
    },
  );
  test(
    'cancelled mobile launch cannot complete or replace a local session',
    () async {
      final vault = _Vault();
      final c = client(vault);
      await c.cancelSignIn();
      final launch = NativeLaunch(
        generation: 0,
        state: 's',
        verifier: 'v' * 43,
        redirectUri: Uri.parse('https://pos.example.test/callback'),
        authorizeUri: Uri.parse('https://accounts.example.test/authorize'),
        expiresAt: DateTime.now().add(const Duration(minutes: 5)),
      );
      await expectLater(
        c.completeMobile(
          launch,
          Uri.parse('https://pos.example.test/callback?state=s&code=c'),
        ),
        throwsA(isA<CaveAuthException>()),
      );
      expect(vault.values, isEmpty);
      c.dispose();
    },
  );
  test(
    'offline product logout deletes its vault entry while retaining other project credentials',
    () async {
      final vault = _Vault();
      final c = client(vault);
      final session = CloudSession(
        productUid: 'original',
        idToken: 'synthetic-id',
        refreshToken: 'synthetic-refresh',
        projectId: 'demo-restaurants-unconfigured',
        expiresAt: DateTime.now(),
      );
      vault.values['cave.accounts.session.demo-restaurants-unconfigured'] = jsonEncode(
        session.toJson(),
      );
      vault.values['cave.accounts.session.demo-cave-ai'] = 'other-project';
      await c.signOut();
      expect(await c.restore(), isNull);
      expect(
        vault.values['cave.accounts.session.demo-cave-ai'],
        'other-project',
      );
      c.dispose();
    },
  );
}
