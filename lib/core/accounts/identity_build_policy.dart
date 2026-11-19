import '../services/cloud_paid_configuration.dart';
import '../services/cloud_native_profile.dart';

/// Optional native Cloud intent only. Preserves the existing non-Cloud product
/// build lanes; no flag or evidence digest authorizes deployment or paid access.
abstract final class IdentityBuildPolicy {
  static const purpose = String.fromEnvironment(
    'CAVE_RESTAURANTS_BUILD_PURPOSE',
    defaultValue: 'development',
  );
  static const cloudCustomer = purpose == 'cloud-customer';
  static const cloudAcceptanceDigest = String.fromEnvironment(
    'CAVE_RESTAURANTS_CLOUD_ACCEPTANCE_SHA256',
  );
  static void verifyEntrypoint() {
    if (CloudPaidConfiguration.requested) {
      CloudPaidConfiguration.validatePublic();
    }
    if ((purpose == 'isolated-beta' ||
            purpose == 'offline-customer' ||
            const bool.fromEnvironment('CAVE_ISOLATED_BETA')) &&
        (CloudPaidConfiguration.requested ||
            CloudPaidConfiguration.manifest != '' ||
            CloudPaidConfiguration.acceptanceDigest != '' ||
            const String.fromEnvironment(
                  'CAVE_POS_PAID_DELIVERY_ACCEPTANCE_SHA256',
                ) !=
                '')) {
      throw UnsupportedError(
        'Isolated/offline Restaurants forbids paid delivery configuration.',
      );
    }

    CloudNativeProfile profile;
    try {
      profile = CloudNativeProfile.compiled;
    } catch (_) {
      throw UnsupportedError(
        'Invalid Restaurants Cloud profile. See docs/cloud-qualified-release.md.',
      );
    }
    if (!_cloudRequirements.satisfied ||
        (cloudCustomer &&
            (!CloudNativeProfile.validDigest(cloudAcceptanceDigest) ||
                profile.mode != CloudNativeMode.qualifiedRelease)) ||
        (!cloudCustomer && profile.mode == CloudNativeMode.qualifiedRelease)) {
      throw UnsupportedError(
        'Invalid Restaurants Cloud build intent. See docs/cloud-qualified-release.md.',
      );
    }
  }
}

const _cloudRequirements = _CloudReleaseRequirements(
  cloud: IdentityBuildPolicy.cloudCustomer,
  offline:
      IdentityBuildPolicy.purpose == 'offline-customer' ||
      IdentityBuildPolicy.purpose == 'isolated-beta' ||
      bool.fromEnvironment('CAVE_ISOLATED_BETA'),
  requested: bool.fromEnvironment('CAVE_NATIVE_CLOUD_SETUP_ENABLED'),
  mode: CloudNativeProfile.compiledMode,
  profile: CloudNativeProfile.compiledJson,
  digest: IdentityBuildPolicy.cloudAcceptanceDigest,
  incompatible:
      bool.fromEnvironment('CAVE_ACCOUNTS_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_CANONICAL_PROFILE_ENABLED') ||
      bool.fromEnvironment('CAVE_RESTAURANTS_CANONICAL_PROFILE_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_LEGACY_SHOPS_ENABLED') ||
      bool.fromEnvironment('CAVE_POS_RESTAURANT_ENABLED') ||
      bool.fromEnvironment('CAVE_ISOLATED_BETA') ||
      bool.fromEnvironment('CAVE_POS_QA') ||
      bool.fromEnvironment('CAVE_NATIVE_INGREDIENT_RESTART_QA') ||
      bool.fromEnvironment('CAVE_QA_INGREDIENT_ACTIVATION'),
  foreignCloudDigest: String.fromEnvironment(
    'CAVE_POS_CLOUD_ACCEPTANCE_SHA256',
  ),
  otherDigests:
      String.fromEnvironment('CAVE_POS_RELEASE_ACCEPTANCE_SHA256') != '' ||
      String.fromEnvironment('CAVE_POS_OFFLINE_ACCEPTANCE_SHA256') != '' ||
      String.fromEnvironment('CAVE_RESTAURANTS_RELEASE_ACCEPTANCE_SHA256') !=
          '' ||
      String.fromEnvironment('CAVE_RESTAURANTS_OFFLINE_ACCEPTANCE_SHA256') !=
          '',
);

class _CloudReleaseRequirements {
  const _CloudReleaseRequirements({
    required bool cloud,
    required bool offline,
    required bool requested,
    required String mode,
    required String profile,
    required String digest,
    required bool incompatible,
    required bool otherDigests,
    required String foreignCloudDigest,
  }) : assert(
         !cloud ||
             (requested &&
                 mode == 'qualified-release' &&
                 profile.length > 0 &&
                 digest.length == 64 &&
                 !incompatible &&
                 !otherDigests &&
                 foreignCloudDigest == ''),
         'Restaurants Cloud customer intent needs its own profile/evidence and forbids beta, legacy and QA flags.',
       ),
       assert(
         cloud || digest == '',
         'Restaurants Cloud evidence belongs only to its Cloud customer purpose.',
       ),
       assert(
         foreignCloudDigest == '',
         'POS Cloud evidence cannot qualify Restaurants.',
       ),
       assert(
         !offline || (!requested && mode == 'disabled' && profile == ''),
         'Isolated/offline Restaurants never activates Cloud.',
       ),
       satisfied =
           (cloud
               ? requested &&
                   mode == 'qualified-release' &&
                   profile.length > 0 &&
                   digest.length == 64 &&
                   !incompatible &&
                   !otherDigests
               : digest == '') &&
           foreignCloudDigest == '' &&
           (!offline || (!requested && mode == 'disabled' && profile == ''));
  final bool satisfied;
}
