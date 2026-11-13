import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:cave_restaurants/core/database/app_database.dart';

class LocalStorageHealth {
  const LocalStorageHealth({
    required this.databaseBytes,
    required this.imageBytes,
    required this.products,
    required this.customers,
    required this.orders,
    this.freeBytes,
    this.queryMilliseconds = 0,
    this.repeatedSlowQueries = false,
  });
  final int databaseBytes, imageBytes, products, customers, orders;
  final int? freeBytes;
  final int queryMilliseconds;
  final bool repeatedSlowQueries;
  bool get maintenanceRecommended =>
      lowSpace ||
      databaseBytes > 1024 * 1024 * 1024 ||
      imageBytes > 2 * 1024 * 1024 * 1024 ||
      repeatedSlowQueries;
  bool get lowSpace => freeBytes != null && freeBytes! < 1024 * 1024 * 1024;
}

/// Counts local records without loading their contents. Disk checks are read-only;
/// a warning never prevents checkout, export, restore or backup to another drive.
class LocalStorageHealthService {
  static int? parseDfFreeBytes(String output) {
    for (final line in output.split('\n').skip(1)) {
      final match = RegExp(
        r'^\S+\s+\d+\s+\d+\s+(\d+)\s+\d+%',
      ).firstMatch(line.trim());
      if (match != null) return int.parse(match.group(1)!) * 1024;
    }
    return null;
  }

  int _slowSamples = 0;
  Process? _process;
  Timer? _timeout;
  bool _disposed = false;
  void dispose() {
    _disposed = true;
    _timeout?.cancel();
    _process?.kill();
  }

  Future<int?> _freeSpace(String directory) async {
    if (_disposed) return null;
    try {
      final String command;
      final List<String> arguments;
      if (Platform.isWindows) {
        final drive = RegExp(
          r'^[A-Za-z]:[\\/]',
        ).firstMatch(directory)?.group(0);
        if (drive == null) return null;
        command = 'powershell.exe';
        arguments = [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          "[System.IO.DriveInfo]::new('${drive.replaceAll('/', '\\')}').AvailableFreeSpace",
        ];
      } else {
        command = 'df';
        arguments = ['-Pk', directory];
      }
      final process = await Process.start(command, arguments);
      if (_disposed) {
        process.kill();
        return null;
      }
      _process = process;
      _timeout = Timer(const Duration(seconds: 3), () => process.kill());
      final output = process.stdout.transform(utf8.decoder).join();
      unawaited(process.stderr.drain<void>());
      final code = await process.exitCode;
      final text = await output;
      if (code != 0) return null;
      return Platform.isWindows
          ? int.tryParse(text.trim())
          : parseDfFreeBytes(text);
    } catch (_) {
      return null;
    } finally {
      _timeout?.cancel();
      _process = null;
    }
  }

  Future<LocalStorageHealth> inspect() async {
    final directory = await getApplicationSupportDirectory();
    int databaseBytes = 0, imageBytes = 0;
    for (final suffix in ['', '-wal', '-shm']) {
      final file = File(p.join(directory.path, 'cave_restaurants.db$suffix'));
      if (await file.exists()) databaseBytes += await file.length();
    }
    for (final folder in ['product_images', 'logos', 'shop_images']) {
      final dir = Directory(p.join(directory.path, folder));
      if (await dir.exists()) {
        await for (final file in dir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (file is File) imageBytes += await file.length();
        }
      }
    }
    Future<int> count(String table, [String where = '']) async =>
        (await AppDatabase.instance.db.rawQuery(
              'SELECT COUNT(*) AS c FROM $table $where',
            )).first['c']
            as int;
    final clock = Stopwatch()..start();
    await AppDatabase.instance.db.rawQuery(
      'SELECT id FROM orders WHERE is_archived = 0 ORDER BY created_at DESC LIMIT 200',
    );
    clock.stop();
    _slowSamples = clock.elapsedMilliseconds > 1000 ? _slowSamples + 1 : 0;
    return LocalStorageHealth(
      queryMilliseconds: clock.elapsedMilliseconds,
      repeatedSlowQueries: _slowSamples >= 3,
      databaseBytes: databaseBytes,
      imageBytes: imageBytes,
      freeBytes: await _freeSpace(directory.path),
      products: await count('products', 'WHERE is_active = 1'),
      customers: await count('customers'),
      orders: await count('orders'),
    );
  }
}
