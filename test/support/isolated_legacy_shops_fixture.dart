import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/native_secret_namespace.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Explicit archived-protocol composition. Real credential/revision/admission
/// rules execute; each suite must install its own zone MockClient server.
class IsolatedLegacyShopsProtocol extends LegacyShopsProtocol {
  IsolatedLegacyShopsProtocol({
    super.accountsClient,
    super.centralAccounts,
    super.canonicalProfiles,
    super.canonicalProfileClient,
    super.secretStore,
  }) : super(
         authority: const StoredLegacyShopsAuthority(),
         transport: InjectedLegacyShopsTransport(
           clientFactory: () => http.Client(),
           route: (uri) => uri,
           verifyClock: () async {},
         ),
       );
}

void seedLegacySecrets(Map<String, String> values) =>
    FlutterSecureStorage.setMockInitialValues({
      for (final entry in values.entries)
        NativeSecretNamespace.secretKey(entry.key): entry.value,
    });
