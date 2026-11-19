import 'dart:async';
import 'cloud_paid_configuration.dart';
import 'package:flutter/foundation.dart';
import 'cloud_native_profile.dart';
import 'cloud_native_runtime.dart';
import 'cloud_paid_authority.dart';
import 'cloud_paid_device_store.dart';
import 'cloud_paid_lease_v3.dart';

/// An additional closed source lane. A profile/provenance digest identifies
/// reviewed public configuration, never an entitlement or deployment approval.
abstract final class CloudPaidBuildPolicy {
  static const requested = CloudPaidConfiguration.requested;
  static const manifest = CloudPaidConfiguration.manifest;
  static const acceptanceDigest = CloudPaidConfiguration.acceptanceDigest;
  static bool allowed({
    required bool requested,
    required bool web,
    required bool macOS,
    required bool isolatedBeta,
    required String purpose,
    required CloudNativeProfile profile,
    required String acceptanceDigest,
  }) =>
      requested &&
      !web &&
      macOS &&
      !isolatedBeta &&
      purpose == 'cloud-customer' &&
      profile.mode == CloudNativeMode.qualifiedRelease &&
      CloudNativeProfile.validDigest(acceptanceDigest);
  static CloudPaidConfiguration? _validated() {
    // Hardware eligibility remains in Flutter composition; pure CLI tools only
    // inspect public configuration. Disabled returns before platform/profile IO.
    if (!requested) return null;
    final profile = CloudNativeSetupPolicy.profile;
    if (!allowed(
          requested: requested,
          web: kIsWeb,
          macOS: defaultTargetPlatform == TargetPlatform.macOS,
          isolatedBeta: const bool.fromEnvironment('CAVE_ISOLATED_BETA'),
          purpose: const String.fromEnvironment(
            'CAVE_RESTAURANTS_BUILD_PURPOSE',
            defaultValue: 'development',
          ),
          profile: profile,
          acceptanceDigest: acceptanceDigest,
        ) ||
        !CloudNativeSetupPolicy.enabled) {
      throw const FormatException(
        'Paid delivery requires a qualified macOS Cloud profile',
      );
    }
    return CloudPaidConfiguration.validatePublic(profile: profile);
  }

  /// Normal Flutter main calls this before binding/locale/SQLite startup. It
  /// validates eligibility without constructing a store or authority instance.
  static void verifyEntrypoint() {
    _validated();
  }

  static CloudPaidRuntime compiled() {
    final configuration = _validated();
    if (configuration == null) return CloudPaidRuntime.disabled();
    return CloudPaidRuntime.configured(
      profile: configuration.profile,
      trust: configuration.trust,
      store: MethodChannelCloudPaidDeviceStore(product: 'restaurants'),
      product: 'restaurants',
    );
  }
}

/// A readonly prerequisite check is not successful persistent device custody.
/// No current source qualification can truthfully return a qualified state.
enum CloudPaidCapability { disabled, unsupported, unqualified, unavailable }

class CloudPaidRuntime {
  CloudPaidRuntime.disabled()
    : authority = CloudPaidAuthority.disabled(),
      store = null,
      trust = null,
      _product = null,
      supportTimeout = const Duration(seconds: 3);
  CloudPaidRuntime.configured({
    required CloudNativeProfile profile,
    required CloudPaidTrust trust,
    required CloudPaidDeviceStore store,
    required String product,
    this.supportTimeout = const Duration(seconds: 3),
  }) : authority = CloudPaidAuthority(
         trust: trust,
         store: store,
         product: product,
       ),
       store = store,
       trust = trust,
       _product = product {
    if (profile.mode != CloudNativeMode.qualifiedRelease ||
        profile.targetBinding != trust.targetBinding ||
        supportTimeout <= Duration.zero ||
        supportTimeout > const Duration(seconds: 3)) {
      paidContractError();
    }
  }
  final CloudPaidAuthority authority;
  final CloudPaidDeviceStore? store;
  final CloudPaidTrust? trust;
  final String? _product;
  final Duration supportTimeout;
  bool _supportOutstanding = false, _closed = false;

  /// Explicit readonly check. Even a successful admitted read is unqualified:
  /// it neither creates/proves custody nor installs/verifies employee rights.
  Future<CloudPaidCapability> support() async {
    if (store == null) return CloudPaidCapability.disabled;
    if (_closed || _supportOutstanding) return CloudPaidCapability.unavailable;
    _supportOutstanding = true;
    final work = Future<CloudPaidDeviceRecord?>.sync(
      () => store!.readActive(trust!.targetBinding, _product!),
    ).whenComplete(() => _supportOutstanding = false);
    try {
      await work.timeout(supportTimeout);
      return _closed
          ? CloudPaidCapability.unavailable
          : CloudPaidCapability.unqualified;
    } on UnsupportedError {
      return CloudPaidCapability.unsupported;
    } catch (_) {
      return CloudPaidCapability.unavailable;
    }
  }

  void dispose() {
    _closed = true;
    authority.close();
  }
}
