import 'dart:io';
import 'package:crypto/crypto.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  test(
    'fresh launch and reopen never adopt a neighboring POS or retired beta database',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'restaurants_database_isolation_',
      );
      final oldPaths = PathProviderPlatform.instance;
      final database = AppDatabase.instance;
      addTearDown(() async {
        if (database.isOpen) await database.close();
        PathProviderPlatform.instance = oldPaths;
        await tempDir.delete(recursive: true);
      });
      PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;

      // Use schema-compatible copies with recognizable records, not empty files.
      await database.init();
      final own = File(await database.databasePath);
      await database.db.update('shop_profile', {'name': 'Foreign shop'});
      await database.db.insert('products', {
        'name': 'Foreign SKU',
        'sku': 'foreign-only',
        'barcode': 'foreign-code',
        'sell_price': 4,
      });
      await database.close();
      final retired = await own.rename(
        '${tempDir.path}/restaurants_legacy_disabled.db',
      );
      final pos = await retired.copy('${tempDir.path}/cave_pos.db');
      final fingerprints = <File, String>{};
      Future<String> fingerprint(File f) async =>
          (await sha256.bind(f.openRead()).first).toString();
      for (final f in [retired, pos]) {
        fingerprints[f] = await fingerprint(f);
        // These opaque neighbors must not be opened, renamed, cleaned, or deleted.
        for (final suffix in ['-wal', '-shm']) {
          final sidecar = File('${f.path}$suffix');
          await sidecar.writeAsString('untouched fixture: $suffix');
          fingerprints[sidecar] = await fingerprint(sidecar);
        }
      }

      await database
          .init(); // Ordinary startup including restore-journal checks.
      expect(await database.databasePath, own.path);
      expect(
        (await database.db.query('shop_profile')).single['name'],
        isNot('Foreign shop'),
      );
      expect(
        await database.db.query(
          'products',
          where: 'sku=?',
          whereArgs: ['foreign-only'],
        ),
        isEmpty,
      );
      await database.db.update('shop_profile', {'name': 'Local restaurant'});
      await database.db.insert('products', {
        'name': 'Local SKU',
        'sku': 'local-only',
        'barcode': 'local-code',
        'sell_price': 3,
      });
      await database.close();
      await database.init();
      expect(
        (await database.db.query('shop_profile')).single['name'],
        'Local restaurant',
      );
      expect(
        await database.db.query(
          'products',
          where: 'sku=?',
          whereArgs: ['local-only'],
        ),
        hasLength(1),
      );
      expect(
        await database.db.query(
          'products',
          where: 'sku=?',
          whereArgs: ['foreign-only'],
        ),
        isEmpty,
      );
      for (final entry in fingerprints.entries) {
        expect(
          await fingerprint(entry.key),
          entry.value,
          reason: entry.key.path,
        );
      }
    },
  );
}
