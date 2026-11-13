import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/app/close_backup_guard.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';

Future<CloseBackupGuardState> _pump(
  WidgetTester tester, {
  required Future<void> Function() runBackup,
  required Future<void> Function() closeWindow,
  Duration timeout = const Duration(seconds: 15),
  Duration closeTimeout = const Duration(seconds: 5),
  Future<Map<String, String?>> Function()? loadLastVerifiedBackup,
  Duration metadataTimeout = const Duration(milliseconds: 500),
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: const [AppLocalizations.delegate],
      supportedLocales: supportedLocales,
      builder:
          (context, child) => CloseBackupGuard(
            registerWithWindowManager: false,
            runBackup: runBackup,
            closeWindow: closeWindow,
            timeout: timeout,
            closeTimeout: closeTimeout,
            loadLastVerifiedBackup: loadLastVerifiedBackup,
            metadataTimeout: metadataTimeout,
            minimumOverlay: Duration.zero,
            child: child!,
          ),
      home: const Scaffold(body: Text('till')),
    ),
  );
  await tester.pump();
  return tester.state<CloseBackupGuardState>(find.byType(CloseBackupGuard));
}

void main() {
  testWidgets('an ongoing backup is explained before offering recovery', (
    tester,
  ) async {
    var closed = false;
    final state = await _pump(
      tester,
      runBackup: () async => throw StateError('BACKUP_BUSY'),
      closeWindow: () async => closed = true,
    );
    final closing = state.onWindowClose();
    await tester.pump(const Duration(milliseconds: 10));
    expect(
      find.textContaining('Another backup is still running.'),
      findsOneWidget,
    );
    expect(find.textContaining('Last backup stage:'), findsOneWidget);
    await tester.tap(find.text('Return to POS'));
    await tester.pump();
    await closing;
    expect(closed, isFalse);
  });
  testWidgets(
    'a failed native close removes the overlay and permits another close',
    (tester) async {
      var attempts = 0;
      final state = await _pump(
        tester,
        runBackup: () async {},
        closeWindow: () async {
          if (++attempts == 1) throw StateError('native close failed');
        },
      );
      final first = state.onWindowClose();
      await tester.pump(const Duration(milliseconds: 10));
      await first;
      await tester.pump();
      expect(find.text('Saving a backup...'), findsNothing);
      expect(
        find.textContaining('The window could not close.'),
        findsOneWidget,
      );
      final retry = state.onWindowClose();
      await tester.pump(const Duration(milliseconds: 10));
      await retry;
      expect(attempts, 2);
    },
  );

  testWidgets(
    'a hung native close times out and releases the closing overlay',
    (tester) async {
      final state = await _pump(
        tester,
        runBackup: () async {},
        closeWindow: () => Completer<void>().future,
        closeTimeout: const Duration(milliseconds: 50),
      );
      final closing = state.onWindowClose();
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 100));
      await closing;
      await tester.pump();
      expect(find.text('Saving a backup...'), findsNothing);
      expect(
        find.textContaining('The window could not close.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('quitting during a window backup waits for that same backup', (
    tester,
  ) async {
    final gate = Completer<void>();
    var backups = 0, quitFinished = false;
    final state = await _pump(
      tester,
      runBackup: () async {
        backups++;
        await gate.future;
      },
      closeWindow: () async {},
    );
    final closing = state.onWindowClose();
    await tester.pump();
    final quit = state.didRequestAppExit().then((result) {
      quitFinished = true;
      return result;
    });
    await tester.pump();
    expect(quitFinished, isFalse);
    gate.complete();
    await tester.pump(const Duration(milliseconds: 10));
    await closing;
    expect(await quit, AppExitResponse.exit);
    expect(backups, 1);
  });

  testWidgets(
    'closing shows the backup overlay, backs up, then closes - in that order',
    (tester) async {
      final events = <String>[];
      final backupGate = Completer<void>();
      final state = await _pump(
        tester,
        runBackup: () async {
          events.add('backup-start');
          await backupGate.future;
          events.add('backup-done');
        },
        closeWindow: () async => events.add('closed'),
      );

      final closing = state.onWindowClose();
      await tester.pump();

      expect(find.text('Saving a backup...'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(events, [
        'backup-start',
      ], reason: 'must not close before the backup finishes');

      backupGate.complete();
      await tester.pump(const Duration(milliseconds: 10));
      await closing;
      expect(events, ['backup-start', 'backup-done', 'closed']);
      await tester.pump();
      expect(find.text('Saving a backup...'), findsNothing);
    },
  );

  testWidgets('a failed backup requires an explicit choice before closing', (
    tester,
  ) async {
    var closed = false;
    final state = await _pump(
      tester,
      runBackup: () async => throw Exception('disk full'),
      closeWindow: () async => closed = true,
    );
    final closing = state.onWindowClose();
    await tester.pump(const Duration(milliseconds: 10));
    expect(closed, isFalse);
    expect(
      find.textContaining('could not be saved or verified'),
      findsOneWidget,
    );
    await tester.tap(find.text('Exit without a new backup'));
    await tester.pump();
    await closing;
    expect(closed, isTrue);
  });

  testWidgets('a timed-out backup offers a safe return to POS', (tester) async {
    var closed = false;
    final state = await _pump(
      tester,
      runBackup: () => Completer<void>().future,
      closeWindow: () async => closed = true,
      timeout: const Duration(milliseconds: 50),
    );
    final closing = state.onWindowClose();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Return to POS'));
    await tester.pump();
    await closing;
    expect(closed, isFalse);
    expect(find.text('Saving a backup...'), findsNothing);
  });

  testWidgets('retry verifies a new backup before exit', (tester) async {
    var attempts = 0, closed = false;
    final state = await _pump(
      tester,
      runBackup: () async {
        if (++attempts == 1) throw Exception('offline drive');
      },
      closeWindow: () async => closed = true,
    );
    final closing = state.onWindowClose();
    await tester.pump(const Duration(milliseconds: 10));
    await tester.tap(find.text('Try again'));
    await tester.pump(const Duration(milliseconds: 10));
    await closing;
    expect(attempts, 2);
    expect(closed, isTrue);
  });

  testWidgets('quitting the app (Cmd+Q) backs up before allowing the exit', (
    tester,
  ) async {
    final events = <String>[];
    final gate = Completer<void>();
    final state = await _pump(
      tester,
      runBackup: () async {
        events.add('backup-start');
        await gate.future;
        events.add('backup-done');
      },
      closeWindow: () async => events.add('window-destroyed'),
    );

    final exit = state.didRequestAppExit();
    await tester.pump();
    expect(find.text('Saving a backup...'), findsOneWidget);
    expect(events, ['backup-start']);

    gate.complete();
    await tester.pump(const Duration(milliseconds: 10));
    expect(await exit, AppExitResponse.exit);
    expect(events, [
      'backup-start',
      'backup-done',
    ], reason: 'the OS finishes the quit itself - no extra destroy call');
  });

  testWidgets(
    'the exit request that follows a window close does not back up twice',
    (tester) async {
      var backups = 0;
      final state = await _pump(
        tester,
        runBackup: () async => backups++,
        closeWindow: () async {},
      );

      final closing = state.onWindowClose();
      await tester.pump(const Duration(milliseconds: 10));
      await closing;
      // On macOS, destroy() terminates the app, which then asks to exit.
      expect(await state.didRequestAppExit(), AppExitResponse.exit);
      expect(backups, 1);
    },
  );

  testWidgets(
    'clicking close again while backing up does not start a second backup',
    (tester) async {
      var backups = 0;
      var closes = 0;
      final gate = Completer<void>();
      final state = await _pump(
        tester,
        runBackup: () async {
          backups++;
          await gate.future;
        },
        closeWindow: () async => closes++,
      );

      final first = state.onWindowClose();
      await tester.pump();
      await state.onWindowClose();
      gate.complete();
      await tester.pump(const Duration(milliseconds: 10));
      await first;

      expect(backups, 1);
      expect(closes, 1);
    },
  );
  testWidgets(
    'a blocked metadata read cannot trap timeout recovery or explicit exit',
    (tester) async {
      var closed = false;
      final state = await _pump(
        tester,
        runBackup: () => Completer<void>().future,
        closeWindow: () async => closed = true,
        timeout: const Duration(milliseconds: 50),
        metadataTimeout: const Duration(milliseconds: 100),
        loadLastVerifiedBackup: () => Completer<Map<String, String?>>().future,
      );
      final closing = state.onWindowClose();
      await tester.pump(const Duration(milliseconds: 60));
      expect(closed, isFalse);
      await tester.tap(find.text('Exit without a new backup'));
      await tester.pump();
      await closing;
      expect(closed, isTrue);
      await tester.pump(const Duration(milliseconds: 100));
    },
  );

  testWidgets('close progress starts at a definite step count', (tester) async {
    final gate = Completer<void>();
    final state = await _pump(
      tester,
      runBackup: () => gate.future,
      closeWindow: () async {},
    );
    final closing = state.onWindowClose();
    await tester.pump();
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0,
    );
    expect(find.text('0 of 4 steps complete'), findsOneWidget);
    gate.complete();
    await tester.pump(const Duration(milliseconds: 10));
    await closing;
  });
}
