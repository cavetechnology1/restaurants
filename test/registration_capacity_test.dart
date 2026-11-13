import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';

void main() {
  final fixture =
      jsonDecode(File('test/fixtures/registration.json').readAsStringSync())
          as Map<String, dynamic>;
  final service = LicenseService(
    verificationKey: fixture['publicKey'] as String,
  );
  final installation = fixture['installationId'] as String;
  test(
    'permanent registration verifies offline and belongs to this installation',
    () {
      expect(
        service.verifyRegistration(
          fixture['token'],
          installation,
        )?['accountId'],
        'owner',
      );
      expect(
        service.verifyRegistration(fixture['token'], 'other-installation'),
        isNull,
      );
      expect(service.verifyAndParse(fixture['token']), isNull);
    },
  );
  test('tampering, wrong purpose, audience and expiry fail closed', () {
    for (final key in ['wrongAudience', 'wrongPurpose', 'expiring']) {
      expect(service.verifyRegistration(fixture[key], installation), isNull);
    }
    expect(
      service.verifyRegistration('${fixture['token']}x', installation),
      isNull,
    );
  });
  test('paid expiry keeps the registered baseline and existing records', () {
    final status = evaluateLicense(
      LicensePayload(
        licenseId: 'l',
        planId: 'p',
        planName: 'Growth',
        tier: 'common',
        limits: const {'products': 5000},
        expiresAt: DateTime.utc(2020),
        issuedAt: DateTime.utc(2019),
      ),
      ClockHealth.ok(DateTime.utc(2026)),
    );
    final limits = effectiveLocalLimits(status, registered: true);
    expect(limits['products'], 0);
    expect(limitAllowsCreation(limits['products'], 499), isTrue);
    expect(limitAllowsCreation(limits['products'], 500), isTrue);
    expect(limitAllowsCreation(limits['products'], 2000), isTrue);
  });
  test(
    'Free offline catalogs need no registration; existing employee allowances are preserved',
    () {
      final status = evaluateLicense(null, ClockHealth.ok(DateTime.utc(2026)));
      expect(effectiveLocalLimits(status, registered: false)['customers'], 0);
      expect(effectiveLocalLimits(status, registered: true)['customers'], 0);
      for (final registered in [false, true]) {
        final limits = effectiveLocalLimits(status, registered: registered);
        for (final resource in ['products', 'customers']) {
          expect(limits[resource], 0);
          for (final count in [0, 99, 100, 101, 100000]) {
            expect(limitAllowsCreation(limits[resource], count), isTrue);
          }
        }
      }
      expect(effectiveLocalLimits(status, registered: false)['cashiers'], 1);
      expect(effectiveLocalLimits(status, registered: true)['cashiers'], 3);
    },
  );
  test(
    'paid employee allowances apply only while the signed license is usable',
    () {
      final now = DateTime.utc(2026, 10, 13);
      LicenseStatus plan({
        int? employees = 10,
        int days = 30,
        bool configured = true,
      }) => evaluateLicense(
        LicensePayload(
          licenseId: 'paid',
          planId: 'growth',
          planName: 'Growth',
          tier: 'common',
          limits: {'products': 5000, if (configured) 'cashiers': employees},
          expiresAt: now.add(Duration(days: days)),
          issuedAt: now,
        ),
        ClockHealth.ok(now),
      );
      expect(effectiveLocalLimits(plan(), registered: true)['cashiers'], 10);
      expect(
        effectiveLocalLimits(plan(days: 1), registered: true)['cashiers'],
        10,
      );
      expect(
        effectiveLocalLimits(plan(days: -2), registered: true)['cashiers'],
        10,
      );
      expect(
        effectiveLocalLimits(plan(days: -8), registered: true)['cashiers'],
        3,
      );
      expect(
        effectiveLocalLimits(plan(days: -8), registered: false)['cashiers'],
        3,
      );
      expect(
        effectiveLocalLimits(
          plan(employees: null),
          registered: true,
        )['cashiers'],
        0,
      );
      expect(
        effectiveLocalLimits(plan(employees: 0), registered: true)['cashiers'],
        0,
      );
      expect(
        effectiveLocalLimits(plan(employees: 1), registered: true)['cashiers'],
        3,
      );
      expect(
        effectiveLocalLimits(
          plan(configured: false),
          registered: true,
        )['cashiers'],
        3,
      );
      expect(effectiveLocalLimits(plan(), registered: true)['products'], 0);
      final locked = LicenseStatus(
        state: LicenseState.clockVerifyRequired,
        license: plan().license,
        clock: ClockHealth.ok(now),
      );
      expect(effectiveLocalLimits(locked, registered: true)['cashiers'], 3);
    },
  );
}
