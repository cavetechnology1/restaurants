import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/features/settings/widgets/central_browser_sign_in.dart';

class _Cloud extends CloudSyncService {
  int starts = 0, cancels = 0;
  String? language;
  Future<({bool success, String? error})> Function()? answer;
  @override
  Future<({bool success, String? error})> signInWithAccounts({
    String language = 'en',
  }) {
    starts++;
    this.language = language;
    return answer?.call() ?? Future.value((success: false, error: 'synthetic'));
  }

  @override
  Future<void> cancelAccountsSignIn() async {
    cancels++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final boundary = GlobalKey();
  setUpAll(() async {
    for (final font in [
      ('Poppins', 'Poppins-Regular.ttf'),
      ('Almarai', 'Almarai-Regular.ttf'),
    ]) {
      await (FontLoader(font.$1)
        ..addFont(rootBundle.load('assets/fonts/${font.$2}'))).load();
    }
    await (FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  Future<void> pumpEntry(
    WidgetTester tester,
    _Cloud cloud, {
    String language = 'en',
    bool enabled = true,
    double scale = 1,
    double width = 440,
    Future<void> Function()? onSignedIn,
  }) async {
    tester.view.physicalSize = Size(width, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudSyncServiceProvider.overrideWithValue(cloud)],
        child: MaterialApp(
          locale: Locale(language),
          supportedLocales: supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          theme: PosTheme.light(
            fontFamily: language == 'ar' ? 'Almarai' : 'Poppins',
          ),
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: RepaintBoundary(
                key: boundary,
                child: Card(
                  margin: const EdgeInsets.all(16),
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: CentralBrowserSignIn(
                      enabled: enabled,
                      onSignedIn: onSignedIn ?? () async {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // Locale delegates finish before the entry is mounted. Decode its real asset
    // only after mounting, then paint another frame before inspecting/capturing it.
    await tester.pumpAndSettle();
    expect(find.byType(CentralBrowserSignIn), findsOneWidget);
    final entryContext = tester.element(find.byType(CentralBrowserSignIn));
    await tester.runAsync(
      () => precacheImage(
        const AssetImage('assets/images/cave_restaurants_logo.png'),
        entryContext,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> preview(WidgetTester tester, String name) async {
    final directory = Platform.environment['CAVE_ENTRY_PREVIEW_DIR'];
    if (directory == null) return;
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 1);
      final bytes =
          (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
      await Directory(directory).create(recursive: true);
      await File('$directory/$name.png').writeAsBytes(bytes);
      image.dispose();
    });
  }

  FilledButton primary(WidgetTester tester) => tester.widget<FilledButton>(
    find.byWidgetPredicate((w) => w is FilledButton),
  );
  testWidgets(
    'branded English entry has one handoff and no product credential fields',
    (tester) async {
      final cloud = _Cloud();
      await pumpEntry(tester, cloud);
      expect(find.text('Cave Restaurants'), findsOneWidget);
      expect(find.text('Continue with Cave Accounts'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(primary(tester).onPressed, isNotNull);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Image &&
              w.image is AssetImage &&
              (w.image as AssetImage).assetName ==
                  'assets/images/cave_restaurants_logo.png',
        ),
        findsOneWidget,
      );
      await preview(tester, 'pos-entry-en');
    },
  );
  testWidgets('the primary action is accessible with a large tap target', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await pumpEntry(tester, _Cloud());
      expect(
        tester
            .getSemantics(find.text('Continue with Cave Accounts'))
            .getSemanticsData()
            .flagsCollection
            .isButton,
        isTrue,
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    } finally {
      // The binding verifies handles before test-package tearDown callbacks.
      semantics.dispose();
    }
  });
  testWidgets(
    'waiting can be cancelled; a late result cannot complete sign-in',
    (tester) async {
      final cloud = _Cloud(),
          pending = Completer<({bool success, String? error})>();
      cloud.answer = () => pending.future;
      var completed = 0;
      await pumpEntry(
        tester,
        cloud,
        onSignedIn: () async {
          completed++;
        },
      );
      await tester.tap(find.text('Continue with Cave Accounts'));
      await tester.pump();
      expect(primary(tester).onPressed, isNull);
      expect(
        find.text('Complete sign-in in your browser, then return to Cave Restaurants.'),
        findsOneWidget,
      );
      await preview(tester, 'pos-entry-waiting-en');
      await tester.tap(find.text('Cancel sign-in'));
      await tester.pumpAndSettle();
      expect(cloud.cancels, 1);
      expect(primary(tester).onPressed, isNotNull);
      pending.complete((success: true, error: null));
      await tester.pumpAndSettle();
      expect(completed, 0);
      expect(find.textContaining('Sign-in cancelled'), findsOneWidget);
    },
  );
  testWidgets('unexpected failure is accessible and permits retry', (
    tester,
  ) async {
    final cloud = _Cloud();
    cloud.answer = () => Future.error(StateError('synthetic'));
    await pumpEntry(tester, cloud);
    await tester.tap(find.text('Continue with Cave Accounts'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('central-sign-in-error')), findsOneWidget);
    expect(find.text('Try again with Cave Accounts'), findsOneWidget);
    cloud.answer = () async => (success: true, error: null);
    await tester.tap(find.text('Try again with Cave Accounts'));
    await tester.pumpAndSettle();
    expect(cloud.starts, 2);
  });
  testWidgets(
    'account refresh retry reuses the completed session without another browser handoff',
    (tester) async {
      final cloud = _Cloud();
      cloud.answer = () async => (success: true, error: null);
      var refresh = 0;
      await pumpEntry(
        tester,
        cloud,
        onSignedIn: () async {
          if (++refresh == 1) throw StateError('synthetic');
        },
      );
      await tester.tap(find.text('Continue with Cave Accounts'));
      await tester.pumpAndSettle();
      expect(find.text('Refresh account details'), findsOneWidget);
      await tester.tap(find.text('Refresh account details'));
      await tester.pumpAndSettle();
      expect(cloud.starts, 1);
      expect(refresh, 2);
    },
  );
  testWidgets('unmount cancels a pending browser handoff', (tester) async {
    final cloud = _Cloud();
    cloud.answer = () => Completer<({bool success, String? error})>().future;
    await pumpEntry(tester, cloud);
    await tester.tap(find.text('Continue with Cave Accounts'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(cloud.cancels, 1);
  });
  testWidgets(
    'offline entry stays disabled without starting cloud authentication',
    (tester) async {
      final cloud = _Cloud();
      await pumpEntry(tester, cloud, enabled: false);
      expect(primary(tester).onPressed, isNull);
      expect(cloud.starts, 0);
    },
  );
  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language layout supports narrow screens and large text without overflow',
      (tester) async {
        final cloud = _Cloud();
        await pumpEntry(
          tester,
          cloud,
          language: language,
          width: 320,
          scale: 2,
        );
        expect(tester.takeException(), isNull);
        if (language == 'ar') {
          expect(find.text('مطاعم كهف'), findsOneWidget);
          expect(
            Directionality.of(
              tester.element(find.byType(CentralBrowserSignIn)),
            ),
            TextDirection.rtl,
          );
          await preview(tester, 'pos-entry-ar-large');
          await tester.ensureVisible(find.text('المتابعة باستخدام حساب كهف'));
          await tester.tap(find.text('المتابعة باستخدام حساب كهف'));
          await tester.pumpAndSettle();
          expect(cloud.language, 'ar');
        }
      },
    );
  }
}
