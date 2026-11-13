import "package:flutter_test/flutter_test.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:cave_restaurants/core/services/restaurant_product.dart";
import "package:cave_restaurants/core/providers/providers.dart";

void main() {
  test("only local table ordering is a Restaurants core entitlement", () {
    expect(RestaurantProduct.includesCoreFeature("TABLE_ORDERING"), isTrue);
    for (final feature in [
      "DESKTOP_SYNC",
      "CUSTOMER_DISPLAY",
      "THEME_COLORS",
      "POS",
      "",
      "UNKNOWN",
    ]) {
      expect(RestaurantProduct.includesCoreFeature(feature), isFalse);
    }
  });
  test(
    "new offline installations expose tables without a Shops license",
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(
        container.read(premiumFeatureAvailableProvider("TABLE_ORDERING")),
        isTrue,
      );
      expect(await container.read(restaurantPlanProvider.future), isTrue);
      expect(await container.read(restaurantModeProvider.future), isTrue);
    },
  );
}
