import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/l10n/translations_ar.dart';
import 'package:cave_restaurants/core/l10n/translations_en.dart';

/// The Cave account is shared by Cave Shops and Cave Restaurants, so its screens say
/// "Cave" (Arabic: كهف), never a product name. The POS local sign-in is not
/// the Cave account and keeps "Cave Restaurants".
void main() {
  const accountKeys = [
    'caveAccount',
    'manageCaveAccount',
    'accProfileManagedInAccounts',
    'accProfileUnavailable',
    'signInWithCave',
    'createCaveAccount',
    'registerWithCave',
    'signInCaveOnce',
    'usersCaveAccountTitle',
  ];

  test('account screens name the Cave account, not a product', () {
    for (final key in accountKeys) {
      final en = translationsEn[key]!;
      expect(en, contains('Cave'), reason: 'en $key');
      expect(en, isNot(contains('Cave Shops')), reason: 'en $key');
      expect(en, isNot(contains('Cave Restaurants')), reason: 'en $key');
    }
  });

  test('Arabic account strings use the Arabic brand name', () {
    for (final key in accountKeys) {
      final ar = translationsAr[key]!;
      expect(ar, contains('كهف'), reason: 'ar $key');
      expect(ar, isNot(contains('Cave')), reason: 'ar $key');
    }
  });

  test('Arabic copy writes the brand as كهف, not the Latin name', () {
    // Only the language switcher label and a font specimen may show Latin.
    const allowedLatin = {'brandDisplay', 'fontPreviewBrandEn'};
    for (final entry in translationsAr.entries) {
      if (allowedLatin.contains(entry.key)) continue;
      expect(entry.value, isNot(contains('Cave')), reason: 'ar ${entry.key}');
    }
  });

  test('the local app and the browser return screen identify Restaurants', () {
    for (final key in [
      'appTitle',
      'loginTitle',
      'navAppName',
      'centralAccountProductName',
    ]) {
      expect(translationsEn[key], 'Cave Restaurants', reason: 'en $key');
      expect(translationsAr[key], 'مطاعم كهف', reason: 'ar $key');
    }
    expect(
      translationsAr['centralAccountBrowserWaiting'],
      contains('مطاعم كهف'),
    );
  });
}
