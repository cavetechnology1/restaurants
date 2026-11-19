import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_paid_authority.dart';
import 'package:cave_restaurants/core/services/cloud_paid_runtime.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

void main() {
  final target = CloudBackendTarget(
    project: 'fictional-cloud',
    database: '(default)',
    namespace: 'cloud_tenant_sets/closed_policy_fixture',
    publicOrigin: 'https://cloud.example.test',
    accountsOrigin: 'https://accounts.example.test',
    accountsAudience: 'https://accounts-api.example.test',
  );
  late CloudNativeProfile profile;
  setUp(
    () =>
        profile = CloudNativeProfile.qualifiedRelease(
          target: target,
          targetBinding: target.binding,
          qualificationSha256: 'b' * 64,
        ),
  );
  test(
    'only explicit qualified macOS Cloud customer intent can request paid composition',
    () {
      bool allowed({
        bool requested = true,
        bool web = false,
        bool macOS = true,
        bool isolated = false,
        String purpose = 'cloud-customer',
        String digest = '',
        CloudNativeProfile? override,
      }) => CloudPaidBuildPolicy.allowed(
        requested: requested,
        web: web,
        macOS: macOS,
        isolatedBeta: isolated,
        purpose: purpose,
        profile: override ?? profile,
        acceptanceDigest: digest,
      );
      expect(allowed(digest: 'c' * 64), isTrue);
      expect(allowed(requested: false, digest: 'c' * 64), isFalse);
      expect(allowed(web: true, digest: 'c' * 64), isFalse);
      expect(allowed(macOS: false, digest: 'c' * 64), isFalse);
      expect(allowed(isolated: true, digest: 'c' * 64), isFalse);
      for (final purpose in [
        'development',
        'customer',
        'offline-customer',
        'isolated-beta',
      ]) {
        expect(allowed(purpose: purpose, digest: 'c' * 64), isFalse);
      }
      expect(allowed(), isFalse);
      expect(allowed(digest: 'not-evidence'), isFalse);
      expect(
        allowed(
          digest: 'c' * 64,
          override: const CloudNativeProfile.development(),
        ),
        isFalse,
      );
      expect(
        allowed(
          digest: 'c' * 64,
          override: const CloudNativeProfile.disabled(),
        ),
        isFalse,
      );
    },
  );
  test(
    'default provider and disabled authority remain inert and free',
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      if (!CloudPaidBuildPolicy.requested) {
        CloudPaidBuildPolicy.verifyEntrypoint();
        final runtime = container.read(cloudPaidRuntimeProvider);
        expect(runtime.store, isNull);
        expect(runtime.trust, isNull);
        expect(
          (await runtime.authority.inspect()).state,
          CloudPaidAccessState.disabled,
        );
        expect(await runtime.authority.allowsEmployeeAddition(0), isTrue);
        expect(await runtime.authority.allowsEmployeeAddition(1), isFalse);
        expect(
          identical(
            container.read(localLicenseServiceProvider),
            container.read(localLicenseServiceProvider),
          ),
          isTrue,
        );
      }
    },
  );
  test(
    'trusted manifest from another backend or unqualified profile never mounts custody',
    () async {
      final f = Fixture();
      await f.init();
      expect(
        () => CloudPaidRuntime.configured(
          profile: profile,
          trust: f.trust,
          store: f.store,
          product: 'restaurants',
        ),
        throwsFormatException,
      );
      expect(
        () => CloudPaidRuntime.configured(
          profile: const CloudNativeProfile.development(),
          trust: f.trust,
          store: f.store,
          product: 'restaurants',
        ),
        throwsFormatException,
      );
      expect(f.store.calls, 0);
    },
  );
  test(
    'presentation lifetime comes only from signed native elapsed time',
    () async {
      final f = Fixture();
      await f.init();
      expect(await f.accept(await f.delivery()), isTrue);
      final status = await f.authority.inspect();
      expect(status.state, CloudPaidAccessState.active);
      expect(status.validForMs, 19990);
      expect(status.paidTotal, 2);
      expect(status.effectiveTotal, 2);
      await f.authority.pause();
      expect((await f.authority.inspect()).effectiveTotal, 1);
      expect((await f.authority.inspect()).paidTotal, isNull);
    },
  );
}
