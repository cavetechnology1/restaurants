import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_workspace_access.dart';
import 'package:cave_restaurants/core/services/cloud_paid_authority.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

class _Broker implements CloudAccountsBroker {
  int connects = 0, revokes = 0;
  bool failRevoke = false;
  @override
  Future<CloudAccountsGrant> connect() async {
    connects++;
    return CloudAccountsGrant(
      token: 'fictional-account-grant',
      issuer: 'https://accounts.cave.technology',
      audience: 'https://cloud.cave.technology',
      clientId: 'cave-restaurants-native',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
  }

  @override
  Future<void> revoke(CloudAccountsGrant grant) async {
    revokes++;
    if (failRevoke) throw StateError('fictional remote revocation unconfirmed');
  }
}

void main() {
  late Fixture f;
  late _Broker broker;
  late CloudWorkspaceAccess access;
  setUp(() async {
    f = Fixture();
    await f.init();
    expect(await f.accept(await f.delivery()), isTrue);
    f.store.failPause = true;
    broker = _Broker();
    access = CloudWorkspaceAccess(
      product: 'restaurants',
      broker: broker,
      pausePaidAuthority: f.authority.pause,
      prepareIntent: (_) async => throw StateError('no installation mutation'),
      httpClient: MockClient((_) async => throw StateError('no Cloud request')),
    );
  });
  tearDown(() => access.dispose());
  test(
    'native pause failure never strands Accounts signOut or silently claims durable pause',
    () async {
      expect(await access.connect(), isTrue);
      expect(access.connected, isTrue);
      expect(access.paidPausePersistenceFailed, isTrue);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect((await f.authority.inspect()).state, CloudPaidAccessState.paused);
      expect(await access.disconnect(), isTrue);
      expect(broker.revokes, 1);
      expect(access.connected, isFalse);
      expect(access.paidPausePersistenceFailed, isTrue);
      access.clear();
      expect(access.paidPausePersistenceFailed, isTrue);
      expect(
        f.store.selected,
        isNotNull,
        reason:
            'fixture proves native durable pause really failed; do not relabel it',
      );
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
    },
  );
  test(
    'remote revoke failure stays unconfirmed even when native pause also fails',
    () async {
      await access.connect();
      broker.failRevoke = true;
      expect(await access.disconnect(), isFalse);
      expect(access.connected, isFalse);
      expect(broker.revokes, 1);
      expect(access.paidPausePersistenceFailed, isTrue);
    },
  );
  test(
    'reconnect permits authenticated review while locally paused; only confirmed pause clears warning',
    () async {
      await access.connect();
      await access.disconnect();
      expect(await access.connect(), isTrue);
      expect(broker.connects, 2);
      expect(access.paidPausePersistenceFailed, isTrue);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      f.store.failPause = false;
      expect(await access.disconnect(), isTrue);
      expect(access.paidPausePersistenceFailed, isFalse);
      expect(f.store.selected, isNull);
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
    },
  );
  test(
    'unawaited cancel reports pause durability without polling and later confirmation clears it',
    () async {
      final changes = <bool>[],
          sub = access.paidPausePersistenceChanges.listen(changes.add);
      addTearDown(sub.cancel);
      f.store.failPause = false;
      await access.connect();
      f.store.failPause = true;
      access.cancelConnect();
      await Future<void>.delayed(Duration.zero);
      expect(access.connected, isFalse);
      expect(access.paidPausePersistenceFailed, isTrue);
      expect(changes, [true]);
      f.store.failPause = false;
      await access.connect();
      await Future<void>.delayed(Duration.zero);
      expect(access.paidPausePersistenceFailed, isFalse);
      expect(changes, [true, false]);
    },
  );
}
