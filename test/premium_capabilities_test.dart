import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

void main() {
  Future<ProviderContainer> status(
    int version,
    List<String> features, {
    bool expired = false,
  }) async {
    final now = DateTime.utc(2026, 10, 13);
    final license = LicensePayload(
      licenseId: 'license',
      planId: 'plan',
      planName: 'Plan',
      tier: 'common',
      limits: const {},
      entitlementVersion: version,
      features: features,
      issuedAt: now.subtract(const Duration(days: 60)),
      expiresAt: now.add(Duration(days: expired ? -10 : 30)),
    );
    final result = evaluateLicense(license, ClockHealth.ok(now));
    final container = ProviderContainer(
      overrides: [
        licenseStatusProvider.overrideWith((ref) => Stream.value(result)),
      ],
    );
    addTearDown(container.dispose);
    await container.read(licenseStatusProvider.future);
    return container;
  }

  test(
    'new licenses need explicit cloud sync; legacy POS contracts retain sync',
    () async {
      final legacy = await status(1, ['POS']);
      final modern = await status(2, ['POS']);
      final explicit = await status(2, ['DESKTOP_SYNC']);
      expect(
        legacy.read(premiumFeatureAvailableProvider('DESKTOP_SYNC')),
        isTrue,
      );
      expect(
        modern.read(premiumFeatureAvailableProvider('DESKTOP_SYNC')),
        isFalse,
      );
      expect(
        explicit.read(premiumFeatureAvailableProvider('DESKTOP_SYNC')),
        isTrue,
      );
    },
  );
  test(
    'expiry stops premium loyalty and sync while local reporting and raw export remain available',
    () async {
      final active = await status(2, ['LOYALTY', 'DESKTOP_SYNC']);
      final expired = await status(2, [
        'LOYALTY',
        'DESKTOP_SYNC',
      ], expired: true);
      expect(active.read(premiumFeatureAvailableProvider('LOYALTY')), isTrue);
      expect(expired.read(premiumFeatureAvailableProvider('LOYALTY')), isFalse);
      expect(
        expired.read(premiumFeatureAvailableProvider('DESKTOP_SYNC')),
        isFalse,
      );
      for (final feature in [
        'ANALYTICS',
        'EXPORT',
        'MULTI_CURRENCY',
        'BRANDS',
      ]) {
        expect(expired.read(premiumFeatureAvailableProvider(feature)), isTrue);
      }
    },
  );
}
