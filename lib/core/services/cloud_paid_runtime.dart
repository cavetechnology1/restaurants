import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'cloud_native_profile.dart';
import 'cloud_native_runtime.dart';
import 'cloud_paid_authority.dart';
import 'cloud_paid_device_store.dart';
import 'cloud_paid_lease_v3.dart';

/// An additional closed source lane. A profile/provenance digest identifies
/// reviewed public configuration, never an entitlement or deployment approval.
abstract final class CloudPaidBuildPolicy {
  static const requested = bool.fromEnvironment(
    'CAVE_NATIVE_PAID_DELIVERY_ENABLED',
  );
  static const manifest = String.fromEnvironment(
    'CAVE_NATIVE_PAID_TRUST_MANIFEST',
  );
  static const acceptanceDigest = String.fromEnvironment(
    'CAVE_RESTAURANTS_PAID_DELIVERY_ACCEPTANCE_SHA256',
  );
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
  static CloudPaidRuntime compiled() {
    // Crucially do not evaluate profile/manifest/platform or construct custody
    // when disabled. Default, beta and offline free operation is zero paid IO.
    if (!requested) return CloudPaidRuntime.disabled();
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
        !CloudNativeSetupPolicy.enabled ||
        utf8.encode(manifest).length > 16384 ||
        manifest.isEmpty) {
      throw const FormatException(
        'Paid delivery requires a qualified macOS Cloud profile',
      );
    }
    return CloudPaidRuntime.configured(
      profile: profile,
      trust: CloudPaidTrust.parse(jsonDecode(manifest)),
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
