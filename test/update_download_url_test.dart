import 'package:cave_restaurants/core/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const manifest = {
    'download_url': 'https://example.test/fallback',
    'download_url_windows': 'https://example.test/win.exe',
    'download_url_macos': 'https://example.test/mac.dmg',
  };

  test('each platform gets its own installer link', () {
    expect(
      UpdateService.downloadUrlFor(manifest, 'windows'),
      'https://example.test/win.exe',
    );
    expect(
      UpdateService.downloadUrlFor(manifest, 'macos'),
      'https://example.test/mac.dmg',
    );
  });

  test('a platform without its own link falls back to download_url', () {
    expect(
      UpdateService.downloadUrlFor(manifest, 'linux'),
      'https://example.test/fallback',
    );
    expect(UpdateService.downloadUrlFor(const {}, 'macos'), '');
  });
}
