/// Local capabilities of the independent Restaurants product.
/// This is not a license override for retail POS or other premium features.
abstract final class RestaurantProduct {
  static bool includesCoreFeature(String feature) =>
      feature == "TABLE_ORDERING";
}
