import 'dart:convert';
import 'cloud_native_profile.dart';
import 'cloud_paid_lease_v3.dart';

/// Pure public source configuration, usable by plain-Dart build-intent tools.
/// It never imports Flutter, platform/channel adapters, custody or authority.
/// Validation is not device qualification or a paid employee grant.
class CloudPaidConfiguration {
  CloudPaidConfiguration._(this.profile, this.trust);
  static const requested = bool.fromEnvironment(
    'CAVE_NATIVE_PAID_DELIVERY_ENABLED',
  );
  static const manifest = String.fromEnvironment(
    'CAVE_NATIVE_PAID_TRUST_MANIFEST',
  );
  static const acceptanceDigest = String.fromEnvironment(
    'CAVE_RESTAURANTS_PAID_DELIVERY_ACCEPTANCE_SHA256',
  );
  static const purpose = String.fromEnvironment(
    'CAVE_RESTAURANTS_BUILD_PURPOSE',
    defaultValue: 'development',
  );
  static const cloudAcceptanceDigest = String.fromEnvironment(
    'CAVE_RESTAURANTS_CLOUD_ACCEPTANCE_SHA256',
  );
  final CloudNativeProfile profile;
  final CloudPaidTrust trust;
  static CloudPaidConfiguration? validatePublic({CloudNativeProfile? profile}) {
    // Preserve the closed/default path before even parsing dormant public data.
    if (!requested) return null;
    final selected = profile ?? CloudNativeProfile.compiled;
    if (const bool.fromEnvironment('CAVE_ISOLATED_BETA') ||
        purpose != 'cloud-customer' ||
        !const bool.fromEnvironment('CAVE_NATIVE_CLOUD_SETUP_ENABLED') ||
        selected.mode != CloudNativeMode.qualifiedRelease ||
        !CloudNativeProfile.validDigest(acceptanceDigest) ||
        !CloudNativeProfile.validDigest(cloudAcceptanceDigest) ||
        manifest.isEmpty ||
        utf8.encode(manifest).length > 16384) {
      throw const FormatException(
        'Paid delivery requires qualified public Cloud configuration',
      );
    }
    final trust = CloudPaidTrust.parse(jsonDecode(manifest));
    if (selected.targetBinding != trust.targetBinding) paidContractError();
    return CloudPaidConfiguration._(selected, trust);
  }
}
