import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'isolated_beta_runtime.dart';

/// Both direct native vault adapters share this exact channel policy.
/// No fallback or probe of canonical service/keys is allowed for beta.
abstract final class NativeSecretNamespace {
  static const options = MacOsOptions(
    accountName:
        IsolatedBetaRuntime.enabled
            ? '${IsolatedBetaRuntime.betaAppId}.vault.v1'
            : AppleOptions.defaultAccountName,
    useDataProtectionKeyChain: false,
  );
  static const storage = FlutterSecureStorage(mOptions: options);

  static String secretKey(String key) {
    IsolatedBetaRuntime.requireReady();
    return IsolatedBetaRuntime.enabled
        ? '${IsolatedBetaRuntime.betaAppId}.secret.v1.$key'
        : 'restaurants_$key';
  }

  static String accountsKey(String key) {
    IsolatedBetaRuntime.requireReady();
    return IsolatedBetaRuntime.enabled
        ? '${IsolatedBetaRuntime.betaAppId}.accounts.v1.$key'
        : 'restaurants_$key';
  }
}
