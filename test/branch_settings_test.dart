import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const branch = ShopBranch(
    id: 'b1',
    nameEn: 'Hamra',
    nameAr: 'الحمرا',
    address: 'Hamra St.',
    phone: '01 123456',
  );

  test('localized name falls back to the other language', () {
    expect(branch.localizedName(arabic: true), 'الحمرا');
    expect(branch.localizedName(arabic: false), 'Hamra');
    expect(
      const ShopBranch(id: 'x', nameEn: '', nameAr: 'فرع').localizedName(
        arabic: false,
      ),
      'فرع',
    );
    expect(
      const ShopBranch(id: 'x', nameEn: 'Main').localizedName(arabic: true),
      'Main',
    );
  });

  test('round-trips through json (kept in local settings)', () {
    final back = ShopBranch.fromJson(
      Map<String, dynamic>.from(branch.toJson()),
    );
    expect(back.id, 'b1');
    expect(back.nameAr, 'الحمرا');
    expect(back.address, 'Hamra St.');
    expect(back.phone, '01 123456');
    expect(back.isActive, isTrue);
  });
}
