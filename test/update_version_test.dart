import 'package:cave_restaurants/core/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final versions = [
    '1.2.0+99',
    '1.2.1-alpha+9',
    '1.2.1-alpha.1+8',
    '1.2.1-alpha.beta+1',
    '1.2.1-beta+1',
    '1.2.1-beta.2+99',
    '1.2.1-beta.11+1',
    '1.2.1-rc.1+7',
    '1.2.1+0',
    '1.2.1+5',
    '1.2.1+6',
    '1.2.10+0',
    '1.10.0+0',
    '2.0.0+0',
  ];
  test('SemVer precedence and numeric build ordering are transitive', () {
    for (var i = 0; i < versions.length; i++) {
      final a = DesktopReleaseVersion.parse(versions[i]);
      expect(a.toString(), versions[i]);
      expect(a.compareTo(a), 0);
      for (var j = i + 1; j < versions.length; j++) {
        final b = DesktopReleaseVersion.parse(versions[j]);
        expect(
          a.compareTo(b),
          lessThan(0),
          reason: '${versions[i]} < ${versions[j]}',
        );
        expect(b.compareTo(a), greaterThan(0));
      }
    }
  });
  for (final bad in [
    '',
    '1.2',
    '01.2.3',
    '1.2.3-beta.01',
    'v1.2.3',
    '1.2.3+unknown',
    '1.2.3+01',
    '1.2.3+9+1',
    '1.2.3 ',
    '1.2.3\n',
    '999999999999999999999.0.0',
    '1.2.3-999999999999999999999',
  ]) {
    test('malformed version refused: ${bad.replaceAll('\n', 'newline')}', () {
      expect(() => DesktopReleaseVersion.parse(bad), throwsFormatException);
    });
  }
  test('version build and separate build cannot disagree', () {
    expect(
      () => DesktopReleaseVersion.parse('1.2.3+6', build: 7),
      throwsFormatException,
    );
    expect(
      DesktopReleaseVersion.parse('1.2.3', build: 7).toString(),
      '1.2.3+7',
    );
  });
}
