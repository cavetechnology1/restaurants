import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/app/startup.dart';
import 'package:cave_restaurants/app/startup_window.dart';

class _Window implements SplashWindow {
  int begins = 0, finishes = 0;
  bool fail = false, hang = false;
  @override
  Future<void> begin() async {
    begins++;
  }

  @override
  Future<void> finish() async {
    finishes++;
    if (fail) throw StateError('native unavailable');
    if (hang) await Completer<void>().future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final language in ['en', 'ar']) {
    testWidgets('$language first frame, pending work and immediate success', (
      tester,
    ) async {
      final done = Completer<Widget>();
      final window = _Window();
      await tester.pumpWidget(
        PosStartup(
          locale: Locale(language),
          window: window,
          initialize: () => done.future,
        ),
      );
      expect(
        find.text(language == 'ar' ? 'مطاعم كهف' : 'Cave Restaurants'),
        findsOneWidget,
      );
      final context = tester.element(find.byType(PosStartupSplash));
      expect(
        Directionality.of(context),
        language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
      );
      await tester.pump(const Duration(seconds: 20));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      done.complete(const MaterialApp(home: Text('ready')));
      await tester.pump();
      await tester.pump();
      expect(find.text('ready'), findsOneWidget);
      expect(window.finishes, 1);
    });

    testWidgets('$language failure, repeated retry, then success', (
      tester,
    ) async {
      var attempts = 0;
      final second = Completer<Widget>();
      final window = _Window();
      await tester.pumpWidget(
        PosStartup(
          locale: Locale(language),
          window: window,
          initialize: () async {
            attempts++;
            if (attempts == 1) throw StateError('fixture locked database');
            if (attempts == 2) return second.future;
            return const MaterialApp(home: Text('ready'));
          },
        ),
      );
      await tester.pumpAndSettle();
      final retry = language == 'ar' ? 'إعادة المحاولة' : 'Retry';
      expect(find.text(retry), findsOneWidget);
      await tester.tap(find.text(retry));
      await tester.pump();
      expect(attempts, 2);
      second.completeError(StateError('fixture disk full'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(retry));
      await tester.pumpAndSettle();
      expect(find.text('ready'), findsOneWidget);
      expect(window.begins, 2);
      expect(window.finishes, 3);
    });
  }

  for (final mode in ['failure', 'hang']) {
    testWidgets('native $mode cannot strand successful startup', (
      tester,
    ) async {
      final window =
          _Window()
            ..fail = mode == 'failure'
            ..hang = mode == 'hang';
      await tester.pumpWidget(
        PosStartup(
          locale: const Locale('en'),
          window: window,
          initialize: () async => const MaterialApp(home: Text('ready')),
        ),
      );
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(find.text('ready'), findsOneWidget);
    });
  }

  testWidgets('disposed startup does not change the window after completing', (
    tester,
  ) async {
    final done = Completer<Widget>();
    final window = _Window();
    await tester.pumpWidget(
      PosStartup(
        locale: const Locale('en'),
        window: window,
        initialize: () => done.future,
      ),
    );
    await tester.pumpWidget(const SizedBox());
    done.complete(const SizedBox());
    await tester.pump();
    expect(window.finishes, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'startup shows Cave attribution without opening an unconfigured website',
    (tester) async {
      String? url;
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'launch') {
          url = (call.arguments as Map)['url'] as String;
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.pumpWidget(
        PosStartup(
          locale: const Locale('en'),
          initialize: () => Completer<Widget>().future,
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Cave'));
      await tester.pump();
      expect(url, isNull);
      expect(
        find.ancestor(of: find.text('Cave'), matching: find.byType(InkWell)),
        findsNothing,
      );
    },
  );

  testWidgets('small Arabic screen, enlarged text and reduced motion', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(280, 240);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(280, 240),
          textScaler: TextScaler.linear(2),
          disableAnimations: true,
        ),
        child: PosStartup(
          locale: const Locale('ar'),
          initialize: () => Completer<Widget>().future,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
