import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/constants/feature_catalog.dart';

void main() {
  test(
    'all paid feature labels and descriptions are complete in both languages',
    () {
      expect(featureCatalog.length, 30);
      for (final feature in featureCatalog.values) {
        expect(feature.label('en'), isNot(feature.id));
        expect(feature.label('ar'), isNot(feature.id));
        expect(feature.description('en'), isNotEmpty);
        expect(feature.description('ar'), isNotEmpty);
        for (final dependency in feature.dependencies) {
          expect(featureCatalog.containsKey(dependency), isTrue);
        }
      }
      expect(featureLabel('BRANCHES', 'en'), 'Multiple branches');
      expect(featureLabel('SALES_FUNNEL', 'en'), 'Sales funnel analytics');
      expect(featureLabel('CUSTOM_UNKNOWN_CODE', 'en'), 'Legacy feature');
      expect(featureCatalog['MULTI_EMPLOYEE']!.derived, isTrue);
    },
  );
  test(
    'numeric benefits distinguish local employees, excluded staff and unlimited cloud data',
    () {
      final plan = <String, dynamic>{
        'entitlementVersion': 2,
        'price': 30,
        'localLimits': {'employees': 10},
        'cloudLimits': {
          'staffSeats': 0,
          'products': null,
          'ordersPerMonth': 5000,
        },
      };
      final labels = planAllowanceLabels(plan, 'en');
      expect(labels, contains('Local employees (owner separate): 10'));
      expect(
        labels,
        contains('Cloud staff seats (owner separate): Not included'),
      );
      expect(labels, contains('Cloud products: Unlimited'));
      expect(
        planAllowanceLabels({...plan, 'isTrial': true}, 'en'),
        contains('Local employees (owner separate): 3'),
      );
      expect(
        planAllowanceLabels({'price': 30}, 'en'),
        contains('Local employees (owner separate): Unlimited'),
      );
      expect(
        planAllowanceLabels(
          plan,
          'ar',
        ).every((label) => !label.contains('Cloud')),
        isTrue,
      );
    },
  );
}
