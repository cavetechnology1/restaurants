// Add-ons on the desktop: the plan-with-add-ons copy and when it applies,
// pricing and blockers (same rules as the web, phone and server), the
// catalog document, and that every string exists in both languages.
import 'package:cave_restaurants/core/l10n/translations_ar.dart';
import 'package:cave_restaurants/core/l10n/translations_en.dart';
import 'package:cave_restaurants/core/models/addon.dart';
import 'package:flutter_test/flutter_test.dart';

const funnel = AddonOption(
  id: 'funnel',
  name: 'Funnel',
  features: ['SALES_FUNNEL'],
  requires: ['ONLINE_STORE'],
  price: 3,
  regularPrice: 6,
);
const branches = AddonOption(
  id: 'branches',
  name: 'Branches',
  kind: 'quantity',
  features: ['BRANCHES'],
  allowanceKey: 'branches',
  allowanceAmount: 1,
  minUnits: 1,
  maxUnits: 3,
  price: 4,
  yearlyPrice: 36,
);

EntitlementsCopy copy({
  String sub = 'sub',
  String plan = 'pro',
  int revision = 3,
  DateTime? until,
}) => EntitlementsCopy(
  subscriptionId: sub,
  planId: plan,
  planRevision: revision,
  validUntil: until ?? DateTime(2099),
  planFeatures: const ['ONLINE_STORE', 'BRANCHES'],
  addons: const [RunningAddon(addonId: 'branches', units: 2)],
);

bool current(
  EntitlementsCopy c, {
  String sub = 'sub',
  String plan = 'pro',
  int revision = 3,
  DateTime? now,
}) => c.isCurrentFor(
  subscriptionId: sub,
  planId: plan,
  planRevision: revision,
  now: now,
);

void main() {
  test(
    'JOD catalog monthly/yearly line and basket totals retain three decimals',
    () {
      const tiny = AddonOption(
        id: 'tiny',
        name: 'Tiny',
        price: .001,
        currency: 'JOD',
        kind: 'quantity',
        maxUnits: 10,
      );
      expect(unitPriceOf(tiny, 'yearly'), .01);
      expect(const BasketLine(tiny, 3).total('monthly'), .003);
      expect(basketTotal([const BasketLine(tiny, 3)], 'monthly'), .003);
      expect(
        () => basketTotal([
          const BasketLine(tiny, 1),
          const BasketLine(funnel, 1),
        ], 'monthly'),
        throwsStateError,
      );
    },
  );
  group('the plan-with-add-ons copy', () {
    test(
      'a dirty projection never grants stale allowances even before expiry',
      () {
        final stale = EntitlementsCopy.fromMap({
          'subscriptionId': 'sub',
          'planId': 'pro',
          'planRevision': 3,
          'validUntil': DateTime(2030),
          'dirty': true,
          'plan': {
            'features': ['BRANCHES'],
          },
          'addons': <Object>[],
        });
        expect(stale.dirty, true);
        expect(current(stale), false);
        expect(EntitlementsCopy.fromMap({}).dirty, false);
      },
    );
    test(
      'applies only while it matches the subscription, plan revision and time',
      () {
        expect(current(copy()), isTrue);
        expect(current(copy(sub: 'other')), isFalse);
        expect(current(copy(plan: 'other')), isFalse);
        expect(current(copy(revision: 2)), isFalse);
        expect(current(copy(until: DateTime(2020))), isFalse);
        expect(
          current(
            const EntitlementsCopy(
              subscriptionId: 'sub',
              planId: 'pro',
              planRevision: 3,
            ),
          ),
          isFalse,
        );
      },
    );

    test('stops applying the moment it expires', () {
      final c = copy(until: DateTime(2030, 1, 1));
      expect(current(c, now: DateTime(2029, 12, 31)), isTrue);
      expect(current(c, now: DateTime(2030, 1, 1)), isFalse);
    });

    test('is read from the decoded document', () {
      final parsed = EntitlementsCopy.fromMap({
        'subscriptionId': 'sub',
        'planId': 'pro',
        'planRevision': 3,
        'validUntil': DateTime(2099),
        'plan': {
          'features': ['BRANCHES', 'ONLINE_STORE'],
        },
        'addons': [
          {'addonId': 'branches', 'units': 2, 'endDate': DateTime(2099)},
          {'units': 1},
        ],
      });
      expect(parsed.planFeatures, ['BRANCHES', 'ONLINE_STORE']);
      expect(parsed.addons, hasLength(1));
      expect(parsed.addons.single.units, 2);
      expect(current(parsed), isTrue);
      expect(EntitlementsCopy.fromMap({}).planFeatures, isEmpty);
    });
  });

  group('pricing', () {
    test('yearly is the explicit price or ten months', () {
      expect(unitPriceOf(funnel, 'monthly'), 3);
      expect(unitPriceOf(funnel, 'yearly'), 30);
      expect(unitPriceOf(branches, 'yearly'), 36);
    });

    test('the regular price and discount show only when higher', () {
      expect(regularUnitPriceOf(funnel, 'monthly'), 6);
      expect(regularUnitPriceOf(funnel, 'yearly'), 60);
      expect(addonDiscountPercent(funnel), 50);
      expect(regularUnitPriceOf(branches, 'monthly'), isNull);
      expect(addonDiscountPercent(branches), isNull);
    });

    test('a basket counts units for quantities and one for features', () {
      final lines = [
        const BasketLine(funnel, 5),
        const BasketLine(branches, 2),
      ];
      expect(basketTotal(lines, 'monthly'), 11);
      expect(basketTotal(lines, 'yearly'), 102);
      expect(unitRange(funnel), (min: 1, max: 1));
      expect(unitRange(branches), (min: 1, max: 3));
    });
  });

  group('blockers', () {
    AddonBlock? block(
      AddonOption a, {
      String? plan = 'pro',
      Set<String> features = const {'ONLINE_STORE'},
      Map<String, int> running = const {},
    }) => addonBlocker(a, planId: plan, features: features, running: running);

    test('say why an add-on cannot be bought', () {
      expect(block(funnel), isNull);
      expect(
        block(funnel, running: {'funnel': 1})!.kind,
        AddonBlockKind.active,
      );
      expect(
        block(funnel, features: {'ONLINE_STORE', 'SALES_FUNNEL'})!.kind,
        AddonBlockKind.included,
      );
      expect(block(funnel, features: {})!.kind, AddonBlockKind.requires);
      expect(block(funnel, features: {})!.feature, 'ONLINE_STORE');
      expect(
        block(branches, running: {'branches': 3})!.kind,
        AddonBlockKind.max,
      );
      expect(block(branches, running: {'branches': 2}), isNull);
      expect(
        block(const AddonOption(id: 'x', name: 'X', isActive: false))!.kind,
        AddonBlockKind.unavailable,
      );
      expect(
        block(
          const AddonOption(id: 'x', name: 'X', availableForPlans: ['other']),
        )!.kind,
        AddonBlockKind.unavailable,
      );
      expect(
        block(
          const AddonOption(id: 'x', name: 'X', availableForPlans: ['pro']),
        ),
        isNull,
      );
    });

    test('an older plan is only offered extra room it honours', () {
      const orders = AddonOption(
        id: 'orders',
        name: 'Orders',
        kind: 'quantity',
        allowanceKey: 'ordersPerMonth',
        allowanceAmount: 1000,
        maxUnits: 5,
        price: 3,
      );
      const products = AddonOption(
        id: 'products',
        name: 'Products',
        kind: 'quantity',
        allowanceKey: 'products',
        allowanceAmount: 500,
        maxUnits: 5,
        price: 3,
      );
      AddonBlock? legacy(AddonOption a, bool on) => addonBlocker(
        a,
        planId: 'p',
        features: const {'ONLINE_STORE'},
        running: const {},
        legacy: on,
      );
      expect(legacy(orders, true)!.kind, AddonBlockKind.unavailable);
      expect(legacy(products, true), isNull);
      expect(legacy(funnel, true), isNull);
      expect(legacy(orders, false), isNull);
    });

    test('read the server’s refusal', () {
      expect(addonErrorCode('MAX_UNITS: nope').code, 'MAX_UNITS');
      final needs = addonErrorCode(
        'REQUIRES:ANALYTICS Your plan needs ANALYTICS first.',
      );
      expect((needs.code, needs.feature), ('REQUIRES', 'ANALYTICS'));
      expect(addonErrorCode('Discount code expired').code, 'DISCOUNT');
      expect(addonErrorCode('odd').code, isNull);
      expect(addonErrorCode(null).code, isNull);
    });
  });

  group('a plan made of add-ons', () {
    final catalogMap = {'funnel': funnel, 'branches': branches};

    test('keeps only an absolute https artwork address', () {
      expect(
        httpsArtwork('https://disabled.invalid'),
        'https://disabled.invalid',
      );
      for (final bad in [
        'http://x.com/a.webp',
        '/images/a.webp',
        'javascript:alert(1)',
        'https://u:p@x.com/a.webp',
        '',
        null,
      ]) {
        expect(httpsArtwork(bad), isNull, reason: '$bad');
      }
    });

    test('reads the included add-ons and skips malformed entries', () {
      final list = parseIncludedAddons([
        {'addonId': 'funnel', 'units': 1},
        {'addonId': 'branches', 'units': 3},
        {'units': 2},
        'x',
      ]);
      expect(list.map((i) => (i.addonId, i.units)), [
        ('funnel', 1),
        ('branches', 3),
      ]);
      expect(parseIncludedAddons(null), isEmpty);
    });

    test('lists what is on sale and adds up what it is worth', () {
      final included = [
        const IncludedAddonRef('funnel', 1),
        const IncludedAddonRef('branches', 3),
        const IncludedAddonRef('gone', 1),
      ];
      expect(includedLines(included, catalogMap).map((l) => l.addon.id), [
        'funnel',
        'branches',
      ]);
      expect(includedWorth(included, catalogMap, 'monthly'), 15); // 3 + 3 x 4
      expect(includedWorth(included, catalogMap, 'yearly'), 138); // 30 + 3 x 36
    });
  });

  group('the plan card lines', () {
    test(
      'bullets keep the caption apart and at most four lines, in the reader\'s language',
      () {
        final b = planBulletLines(
          ['Everything in Menu, plus:', 'One', 'Two', 'Three', 'Four', 'Five'],
          ['كل ما في «القائمة»، مع:', 'واحد'],
          'en',
        );
        expect(b.caption, 'Everything in Menu, plus:');
        expect(b.items, ['One', 'Two', 'Three', 'Four']);
        expect(
          planBulletLines(
            const ['x'],
            const ['كل ما في «القائمة»، مع:', 'واحد'],
            'ar',
          ).items,
          ['واحد'],
        );
        final f = planBulletLines(
          const [],
          const [],
          'en',
          fallback: ['A', 'B', 'C', 'D', 'E'],
        );
        expect(f.caption, isNull);
        expect(f.items, ['A', 'B', 'C', 'D']);
      },
    );

    test(
      'limit rows drop what is not included and the local employee line',
      () {
        final rows = limitRowsOf([
          'Cloud products: 1,000',
          'Cloud staff seats (owner separate): Not included',
          'Local employees (owner separate): 5',
          'Images per product: 3',
        ]);
        expect(rows.map((r) => (r.label, r.value)), [
          ('Cloud products', '1,000'),
          ('Images per product', '3'),
        ]);
      },
    );

    test('storage shows as MB or GB', () {
      expect(
        limitRowsOf([
          'Cloud media storage (GiB): 0.29',
        ], storageBytes: 314572800).single,
        (label: 'Cloud media storage', value: '300 MB'),
      );
      expect(limitRowsOf(['Cloud media storage (GiB): 5']).single, (
        label: 'Cloud media storage',
        value: '5 GB',
      ));
    });

    test(
      'included add-ons are grouped in a fixed order; unknown kinds go last',
      () {
        final groups = groupIncluded([
          const IncludedLine(
            AddonOption(id: 'a', name: 'A', category: 'weird'),
            1,
          ),
          const IncludedLine(
            AddonOption(id: 'b', name: 'B', category: 'insights'),
            1,
          ),
          const IncludedLine(
            AddonOption(id: 'c', name: 'C', category: 'selling'),
            1,
          ),
        ]);
        expect(groups.map((g) => g.category), ['selling', 'insights', 'other']);
      },
    );

    test('whole allowance amounts print without a decimal point', () {
      expect(allowanceShown('branches', 3), 3);
      expect('+${allowanceShown('branches', 3)}', '+3');
      expect(allowanceShown('storageBytes', 1536 * 1024 * 1024), 1.5);
    });
  });

  test('the catalog document becomes an add-on', () {
    final a = AddonOption.fromMap('branches', {
      'name': 'Extra branches',
      'nameAr': 'فروع',
      'kind': 'quantity',
      'category': 'capacity',
      'features': ['BRANCHES'],
      'allowance': {'key': 'branches', 'amount': 1},
      'minUnits': 1,
      'maxUnits': 5,
      'unitName': 'branch',
      'price': 4,
      'regularPrice': 8,
      'order': 2,
    });
    expect(a.isFeature, isFalse);
    expect(a.allowanceKey, 'branches');
    expect(a.title('ar'), 'فروع');
    expect(a.title('en'), 'Extra branches');
    expect(a.unit('ar', 'وحدة'), 'branch');
    expect(a.benefits('en'), hasLength(2));
    expect(allowanceShown('storageBytes', 2 * 1073741824), 2);
  });

  test(
    'every add-on string exists in both languages, with the same placeholders',
    () {
      final keys = translationsEn.keys.where((k) => k.startsWith('addons'));
      expect(keys.length, greaterThan(50));
      final placeholder = RegExp(r'\{(\w+)\}');
      for (final key in keys) {
        expect(translationsAr[key], isNotNull, reason: key);
        expect(
          placeholder
              .allMatches(translationsAr[key]!)
              .map((m) => m.group(1))
              .toSet(),
          placeholder
              .allMatches(translationsEn[key]!)
              .map((m) => m.group(1))
              .toSet(),
          reason: key,
        );
      }
      for (final key in [
        'planIncluded',
        'planIncludedCount',
        'planWorth',
        'planUnitsOf',
        'planSeeEverything',
        'planDetailsIncluded',
        'planDetailsRoom',
        'planDetailsNeedMore',
        'planDetailsGives',
        'planDetailsChoose',
      ]) {
        expect(translationsEn[key], isNotNull, reason: key);
        expect(translationsAr[key], isNotNull, reason: key);
      }
      for (final code in [
        'INVALID_ORDER',
        'MAX_UNITS',
        'ALREADY_ACTIVE',
        'ALREADY_INCLUDED',
        'REQUIRES',
        'DISCOUNT',
        'PENDING_PAYMENT',
        'PLAN_REQUIRED',
      ]) {
        expect(translationsEn['addonsErr$code'], isNotNull, reason: code);
      }
    },
  );
}
