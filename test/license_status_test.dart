import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

final _expires = DateTime.utc(2026, 6, 30, 12);

LicensePayload _license() => LicensePayload(
  licenseId: 'l1',
  planId: 'p1',
  planName: 'Pro',
  tier: 'pro',
  limits: const {'products': 100},
  expiresAt: _expires,
  issuedAt: _expires.subtract(const Duration(days: 365)),
);

LicenseStatus _at(
  DateTime now, {
  bool rollback = false,
  Duration runtime = Duration.zero,
}) => evaluateLicense(
  _license(),
  ClockHealth(
    effectiveNow: now,
    rollbackDetected: rollback,
    tampered: false,
    rollbackRuntime: runtime,
  ),
);

void main() {
  test('no license is the free tier and never needs attention', () {
    final s = evaluateLicense(null, ClockHealth.ok(_expires));
    expect(s.state, LicenseState.none);
    expect(s.needsAttention, isFalse);
    expect(s.softLocked, isFalse);
  });

  test('plenty of time left is active and quiet', () {
    final s = _at(_expires.subtract(const Duration(days: 100)));
    expect(s.state, LicenseState.active);
    expect(s.needsAttention, isFalse);
  });

  test('within 14 days it starts warning, with whole days left', () {
    final s = _at(_expires.subtract(const Duration(days: 10, hours: 3)));
    expect(s.state, LicenseState.expiringSoon);
    expect(s.daysLeft, 11);
    expect(s.needsAttention, isTrue);
    expect(s.softLocked, isFalse);
  });

  test('after the end date there are 7 grace days and nothing is blocked', () {
    final s = _at(_expires.add(const Duration(days: 3)));
    expect(s.state, LicenseState.inGrace);
    expect(s.graceDaysLeft, 4);
    expect(s.softLocked, isFalse);
  });

  test('past grace it is expired and soft-locked', () {
    final s = _at(_expires.add(const Duration(days: 8)));
    expect(s.state, LicenseState.expired);
    expect(s.softLocked, isTrue);
  });

  test('rolled-back clock with runtime left warns but does not lock', () {
    final s = _at(
      _expires.subtract(const Duration(days: 100)),
      rollback: true,
      runtime: const Duration(hours: 10),
    );
    expect(s.state, LicenseState.active);
    expect(s.clockWarning, isTrue);
    expect(s.needsAttention, isTrue);
    expect(s.softLocked, isFalse);
  });

  test('rolled-back clock past 72h of use locks regardless of dates', () {
    final s = _at(
      _expires.subtract(const Duration(days: 100)),
      rollback: true,
      runtime: const Duration(hours: 72),
    );
    expect(s.state, LicenseState.clockVerifyRequired);
    expect(s.softLocked, isTrue);
    expect(s.clockWarning, isFalse);
  });

  test('a clock problem is ignored when there is no license to protect', () {
    final s = evaluateLicense(
      null,
      ClockHealth(
        effectiveNow: _placeholder,
        rollbackDetected: true,
        tampered: true,
        rollbackRuntime: const Duration(hours: 100),
      ),
    );
    expect(s.state, LicenseState.none);
    expect(s.softLocked, isFalse);
    expect(s.clockWarning, isFalse);
  });
}

final _placeholder = DateTime.utc(2026, 1, 1);
