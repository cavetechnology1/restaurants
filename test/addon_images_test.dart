import 'package:cave_restaurants/core/models/addon.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('optional catalog images change neither price nor benefits and legacy records still load', () {
    final base = {'name': 'Feature', 'features': ['LOYALTY'], 'price': 4};
    expect(AddonOption.fromMap('a', base).imageUrl, isNull);
    final pictured = AddonOption.fromMap('a', {...base, 'imageUrl': 'https://example.com/art.webp'});
    expect(pictured.imageUrl, 'https://example.com/art.webp');
    expect(pictured.price, 4);
    expect(pictured.features, ['LOYALTY']);
    expect(AddonOption.fromMap('a', {...base, 'imageUrl': 7}).imageUrl, isNull);
  });
}
