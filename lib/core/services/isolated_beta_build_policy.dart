import '../accounts/identity_build_policy.dart';
import 'cloud_native_profile.dart';

/// Beta intent only: non-beta Restaurants builds keep their existing behavior.
/// This is not native acceptance, distribution approval or a paid entitlement.
abstract final class IsolatedBetaBuildPolicy {
  static const purpose = String.fromEnvironment(
    'CAVE_RESTAURANTS_BUILD_PURPOSE',
    defaultValue: 'development',
  );

  static void verifyEntrypoint() {
    IdentityBuildPolicy.verifyEntrypoint();
    if (!_isolatedBetaRequirements.satisfied) {
      throw UnsupportedError('Invalid isolated Restaurants beta build intent.');
    }
  }
}

// Candidate intent only. Actual distribution requires independent acceptance of
// the exact built bytes; no pre-build native acceptance digest is fabricated.
const _isolatedBetaRequirements = _IsolatedBetaRequirements(
  isRelease: bool.fromEnvironment('dart.vm.product'),
  beta: bool.fromEnvironment('CAVE_ISOLATED_BETA'),
  purpose: IsolatedBetaBuildPolicy.purpose,
  incompatibleFlags:
      bool.fromEnvironment('CAVE_ACCOUNTS_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_CANONICAL_PROFILE_ENABLED') ||
      bool.fromEnvironment('CAVE_RESTAURANTS_CANONICAL_PROFILE_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_LEGACY_SHOPS_ENABLED') ||
      bool.fromEnvironment('CAVE_NATIVE_CLOUD_SETUP_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_RESTAURANT_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_QA') ||
      bool.fromEnvironment('CAVE_NATIVE_INGREDIENT_RESTART_QA') ||
      bool.fromEnvironment('CAVE_QA_INGREDIENT_ACTIVATION') ||
      CloudNativeProfile.compiledMode != 'disabled' ||
      CloudNativeProfile.compiledJson != '' ||
      IdentityBuildPolicy.cloudAcceptanceDigest != '',
  canonicalDigest: String.fromEnvironment('CAVE_POS_RELEASE_ACCEPTANCE_SHA256'),
  offlineDigest: String.fromEnvironment('CAVE_POS_OFFLINE_ACCEPTANCE_SHA256'),
);

class _IsolatedBetaRequirements {
  const _IsolatedBetaRequirements({
    required bool isRelease,
    required bool beta,
    required String purpose,
    required bool incompatibleFlags,
    required String canonicalDigest,
    required String offlineDigest,
  }) : assert(
         purpose != 'isolated-beta' || beta,
         'Isolated-beta intent requires the isolated beta channel.',
       ),
       assert(
         !isRelease || !beta || purpose == 'isolated-beta',
         'Beta release builds require explicit isolated-beta intent.',
       ),
       assert(
         !beta ||
             (!incompatibleFlags &&
                 canonicalDigest == '' &&
                 offlineDigest == ''),
         'Isolated beta forbids online/QA flags and reused customer acceptance digests.',
       ),
       satisfied =
           (purpose != 'isolated-beta' || beta) &&
           (!isRelease || !beta || purpose == 'isolated-beta') &&
           (!beta ||
               (!incompatibleFlags &&
                   canonicalDigest == '' &&
                   offlineDigest == ''));

  final bool satisfied;
}
