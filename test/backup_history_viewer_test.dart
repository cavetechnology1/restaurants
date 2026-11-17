import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/backup_archive_worker.dart';
import 'package:cave_restaurants/features/settings/widgets/backup_history_viewer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late String source, checksum;
  setUp(() async {
    sqfliteFfiInit();
    root = await Directory.systemTemp.createTemp('cave_history_ui_');
    source = p.join(root.path, 'old-shop.db');
    final db = await databaseFactoryFfi.openDatabase(
      source,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await db.execute(
      'CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, sell_price REAL)',
    );
    await db.insert('products', {
      'id': 1,
      'name': 'Grandpa Tea',
      'sell_price': 1.5,
    });
    await db.close();
    checksum = await backupFileChecksum(source);
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  Future<void> settle(WidgetTester tester) async {
    // SQLite/file work runs outside the fake widget clock. Wait for its real
    // loading state, rather than assuming every CI host finishes within 300ms.
    for (var i = 0; i < 400; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
      // Text-field cursor animation may keep scheduling frames after loading.
      if (find.byType(LinearProgressIndicator).evaluate().isEmpty) {
        return;
      }
    }
    fail('Backup history did not finish its local loading operation');
  }

  for (final language in ['en', 'ar']) {
    for (final dark in [false, true]) {
      testWidgets(
        'history is usable at minimum size · $language · dark:$dark',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(1000, 680));
          await tester.pumpWidget(
            MaterialApp(
              locale: Locale(language),
              theme: dark ? PosTheme.dark() : PosTheme.light(),
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: supportedLocales,
              home: Scaffold(body: BackupHistoryViewer(source: source)),
            ),
          );
          await settle(tester);
          final t = AppLocalizations.of(
            tester.element(find.byType(BackupHistoryViewer)),
          );
          expect(find.text(t.tr('backupHistoryTitle')), findsOneWidget);
          expect(find.text(t.tr('backupUnmarkedRecovery')), findsOneWidget);
          expect(find.text(t.tr('backupHistoryBody')), findsNothing);
          expect(
            find.textContaining(t.tr('backupLegacyVersion')),
            findsWidgets,
          );
          await tester.tap(find.text(t.tr('navProducts')));
          await settle(tester);
          expect(find.text('Grandpa Tea'), findsOneWidget);
          await tester.tap(find.text('Grandpa Tea'));
          await tester.pumpAndSettle();
          expect(find.textContaining('1.5'), findsWidgets);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await settle(tester);
          expect(
            await tester.runAsync(() => backupFileChecksum(source)),
            checksum,
          );
          await tester.binding.setSurfaceSize(null);
        },
      );
    }
  }
}
