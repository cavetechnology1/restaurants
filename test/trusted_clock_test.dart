// The anti-clock-rollback logic against a real temp SQLite database with a
// clock the test controls. Covers the actual attack (set the OS date back),
// hand-editing the stored evidence, honest false alarms, and the online fix.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

class _StubLicenseService extends LicenseService {
  _StubLicenseService(this._license, TrustedClock clock) : super(clock: clock);
  final LicensePayload? _license;

  @override
  Future<LicensePayload?> getCachedLicense() async => _license;
}

LicensePayload _license(DateTime expiresAt, {Map<String, int?>? limits}) =>
    LicensePayload(
      licenseId: 'l1',
      planId: 'p1',
      planName: 'Pro',
      tier: 'pro',
      limits: limits ?? const {'products': 100, 'customers': 100},
      expiresAt: expiresAt,
      issuedAt: expiresAt.subtract(const Duration(days: 30)),
    );

void main() {
  late Directory tempDir;
  late DateTime now;
  DateTime? evidence;
  late TrustedClock clock;

  final day0 = DateTime.utc(2026, 1, 1, 12);

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_clock_test_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    now = day0;
    evidence = null;
    clock = TrustedClock(
      clock: () => now,
      latestEvidence: () async => evidence,
    );
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<void> setStored(String key, String value) =>
      AppDatabase.instance.db.rawUpdate(
        'UPDATE app_settings SET value = ? WHERE key = ?',
        [value, key],
      );

  group('normal use', () {
    test(
      'overlapping observations never see half-written signatures',
      () async {
        final readings = await Future.wait(
          List.generate(30, (_) => clock.observe()),
        );
        expect(
          readings.every(
            (reading) => !reading.tampered && !reading.rollbackDetected,
          ),
          isTrue,
        );
      },
    );
    test(
      'a fresh install is healthy and effective time follows the clock',
      () async {
        final h = await clock.observe();
        expect(h.rollbackDetected, isFalse);
        expect(h.tampered, isFalse);
        expect(h.effectiveNow, day0);
      },
    );

    test(
      'time moving forward is followed; small backward jitter is tolerated',
      () async {
        await clock.observe();
        now = day0.add(const Duration(days: 2));
        expect((await clock.observe()).effectiveNow, now);

        now = now.subtract(const Duration(hours: 5)); // DST / small correction
        final h = await clock.observe();
        expect(h.rollbackDetected, isFalse);
      },
    );
  });

  group('the rollback attack', () {
    test(
      'setting the date back is detected and time does not go backwards',
      () async {
        now = day0.add(const Duration(days: 40));
        await clock.observe();

        now = day0.add(const Duration(days: 20)); // owner sets the date back
        final h = await clock.observe();
        expect(h.rollbackDetected, isTrue);
        expect(h.effectiveNow, day0.add(const Duration(days: 40)));
      },
    );

    test(
      'a subscription that ended stays ended after the date is set back',
      () async {
        final expires = day0.add(const Duration(days: 30));
        now = day0.add(const Duration(days: 40)); // 10 days past expiry
        await clock.observe();

        now = day0.add(
          const Duration(days: 20),
        ); // rolled back to "before expiry"
        final health = await clock.observe();

        // Without the trusted clock this would read as active.
        final fooled = evaluateLicense(_license(expires), ClockHealth.ok(now));
        expect(
          fooled.softLocked || fooled.state == LicenseState.inGrace,
          isFalse,
          reason: 'sanity: the raw OS date alone WOULD be fooled',
        );
        expect(
          evaluateLicense(_license(expires), health).state,
          LicenseState.expired,
        );
      },
    );

    test(
      'clock verification disables paid allowances but keeps the Free fallback',
      () async {
        now = day0.add(const Duration(days: 40));
        await clock.observe();
        now = day0.add(const Duration(days: 20));

        final expires = day0.add(const Duration(days: 90));
        final service = _StubLicenseService(_license(expires), clock);

        var h = await clock.observe(elapsed: const Duration(minutes: 1));
        expect(h.verifyRequired, isFalse);
        var s = evaluateLicense(_license(expires), h);
        expect(s.clockWarning, isTrue);
        expect(await service.canCreateLocally('products', 0), isTrue);

        // 72 hours of runtime in 2-minute credits.
        for (var i = 0; i < 36 * 60; i++) {
          h = await clock.observe(elapsed: const Duration(minutes: 2));
        }
        expect(h.verifyRequired, isTrue);
        s = evaluateLicense(_license(expires), h);
        expect(s.state, LicenseState.clockVerifyRequired);
        expect(await service.canCreateLocally('products', 0), isTrue);
        expect(await service.canCreateLocally('products', 500), isTrue);
      },
    );

    test(
      'a long gap between ticks (sleep) earns at most the capped credit',
      () async {
        now = day0.add(const Duration(days: 40));
        await clock.observe();
        now = day0.add(const Duration(days: 20));
        final h = await clock.observe(elapsed: const Duration(hours: 10));
        expect(h.rollbackRuntime, const Duration(minutes: 2));
      },
    );

    test(
      'newer order timestamps count as evidence even if the stored mark is gone',
      () async {
        evidence = day0.add(const Duration(days: 10));
        now = day0.add(const Duration(days: 2));
        final h = await clock.observe();
        expect(h.rollbackDetected, isTrue);
        expect(h.effectiveNow, evidence);
      },
    );
  });

  group('hand-editing the database', () {
    test('changing the stored time is detected', () async {
      now = day0.add(const Duration(days: 40));
      await clock.observe();
      await setStored(
        'tc_hwm',
        day0.toIso8601String(),
      ); // pretend it was earlier

      final h = await clock.observe();
      expect(h.tampered, isTrue);
      expect(h.rollbackDetected, isTrue);
    });

    test(
      'tampering survives a restart and clears only after an online check',
      () async {
        now = day0.add(const Duration(days: 5));
        await clock.observe();
        await setStored('tc_hwm', 'garbage');
        await clock.observe();

        final restarted = TrustedClock(
          clock: () => now,
          latestEvidence: () async => null,
        );
        expect((await restarted.observe()).tampered, isTrue);

        final fixed = await restarted.applyServerTime(now);
        expect(fixed.tampered, isFalse);
        expect(fixed.rollbackDetected, isFalse);
      },
    );
  });

  group('the online fix', () {
    test(
      'startup verifies a saved warning and publishes the healthy state',
      () async {
        now = day0.add(const Duration(days: 400));
        await clock.observe();
        now = day0;
        await clock.observe();
        final readings = <ClockHealth>[];
        final sub = clock.healthChanges.listen(readings.add);
        final client = MockClient(
          (_) async => http.Response(
            '',
            404,
            headers: {'date': 'Thu, 01 Jan 2026 12:00:00 GMT'},
          ),
        );
        final startup = clock.verifyAtStartup(client: client);
        expect(clock.verifying.value, isTrue);
        await startup;
        await Future<void>.delayed(Duration.zero);
        expect(clock.lastHealth.rollbackDetected, isFalse);
        expect(clock.verifying.value, isFalse);
        expect(readings.any((health) => !health.rollbackDetected), isTrue);
        await sub.cancel();
      },
    );

    test('overlapping online checks share one request', () async {
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return http.Response(
          '',
          404,
          headers: {'date': 'Thu, 01 Jan 2026 12:00:00 GMT'},
        );
      });
      final results = await Future.wait(
        List.generate(5, (_) => clock.verifyOnline(client: client)),
      );
      expect(results.every((value) => value), isTrue);
      expect(requests, 1);
      expect(clock.verifying.value, isFalse);
    });
    test('future imported orders cannot undo a server-confirmed date', () async {
      evidence = day0.add(const Duration(days: 400));
      expect((await clock.observe()).rollbackDetected, isTrue);
      expect((await clock.applyServerTime(day0)).rollbackDetected, isFalse);
      expect((await clock.observe()).rollbackDetected, isFalse);
      // The rejection survives a restart, while new future evidence is checked.
      final restarted = TrustedClock(
        clock: () => now,
        latestEvidence: () async => evidence,
      );
      expect((await restarted.observe()).rollbackDetected, isFalse);
      evidence = evidence!.add(const Duration(days: 1));
      expect((await restarted.observe()).rollbackDetected, isTrue);
    });
    test(
      'one server check clears a false alarm (clock briefly set far ahead)',
      () async {
        now = day0.add(const Duration(days: 400)); // a typo'd year
        await clock.observe();
        now = day0.add(const Duration(days: 1)); // corrected
        expect((await clock.observe()).rollbackDetected, isTrue);

        final h = await clock.applyServerTime(
          day0.add(const Duration(days: 1)),
        );
        expect(h.rollbackDetected, isFalse);
        expect(h.effectiveNow, day0.add(const Duration(days: 1)));
      },
    );

    test('a verify-required lock is lifted by one successful check', () async {
      now = day0.add(const Duration(days: 40));
      await clock.observe();
      now = day0.add(const Duration(days: 20));
      ClockHealth h = await clock.observe();
      for (var i = 0; i < 36 * 60; i++) {
        h = await clock.observe(elapsed: const Duration(minutes: 2));
      }
      expect(h.verifyRequired, isTrue);

      h = await clock.applyServerTime(day0.add(const Duration(days: 20)));
      expect(h.verifyRequired, isFalse);
      expect(h.rollbackRuntime, Duration.zero);
    });

    test(
      'a computer clock far behind the server stays flagged so it gets fixed',
      () async {
        final h = await clock.applyServerTime(
          day0.add(const Duration(days: 3)),
        );
        expect(h.rollbackDetected, isTrue);
        expect(h.serverSkew, const Duration(days: 3));
      },
    );

    test('verifyOnline reads the server Date header', () async {
      final client = MockClient(
        (_) async => http.Response(
          '',
          404,
          headers: {'date': 'Thu, 01 Jan 2026 12:00:30 GMT'},
        ),
      );
      expect(await clock.verifyOnline(client: client), isTrue);
    });

    test(
      'verifyOnline fails quietly when offline or the header is missing',
      () async {
        final offline = MockClient(
          (_) async => throw const SocketException('offline'),
        );
        expect(await clock.verifyOnline(client: offline), isFalse);
        final noDate = MockClient((_) async => http.Response('', 200));
        expect(await clock.verifyOnline(client: noDate), isFalse);
      },
    );
  });

  group('parsing', () {
    test('SQLite UTC timestamps and ISO strings both parse as UTC', () {
      expect(
        TrustedClock.parseDbTime('2026-01-01 12:00:00'),
        DateTime.utc(2026, 1, 1, 12),
      );
      expect(
        TrustedClock.parseDbTime('2026-01-01T12:00:00Z'),
        DateTime.utc(2026, 1, 1, 12),
      );
      expect(
        TrustedClock.parseDbTime('2026-01-01T14:00:00+02:00'),
        DateTime.utc(2026, 1, 1, 12),
      );
      expect(TrustedClock.parseDbTime(null), isNull);
      expect(TrustedClock.parseDbTime('nonsense'), isNull);
    });

    test('HTTP dates parse; junk does not', () {
      expect(
        TrustedClock.parseHttpDate('Sat, 19 Sep 2026 14:30:01 GMT'),
        DateTime.utc(2026, 9, 19, 14, 30, 1),
      );
      expect(TrustedClock.parseHttpDate('not a date'), isNull);
      expect(TrustedClock.parseHttpDate(null), isNull);
    });
  });
}
