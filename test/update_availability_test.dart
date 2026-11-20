import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:cave_restaurants/app/theme.dart';
// Offline-only availability checks. Preferences are in memory and no app DB
// is opened; the HTTP client and installed package information are synthetic.
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/update_service.dart';
import 'package:cave_restaurants/features/settings/widgets/app_updates_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _Preferences extends PreferencesService {
  _Preferences([this.skipped]);

  final String? skipped;
  var reads = 0;

  @override
  Future<String?> getString(String key) async {
    reads++;
    expect(key, 'skipped_update_version');
    return skipped;
  }
}

class _ResultService extends UpdateService {
  _ResultService(this.result);

  final UpdateCheckResult result;

  @override
  bool get isConfigured => true;

  @override
  Future<UpdateCheckResult> checkForUpdates({
    String manifestUrl = UpdateService.defaultManifestUrl,
  }) async => result;
}

class _CountingService extends UpdateService {
  var checks = 0;

  @override
  Future<UpdateCheckResult> checkForUpdates({
    String manifestUrl = UpdateService.defaultManifestUrl,
  }) {
    checks++;
    return super.checkForUpdates(manifestUrl: manifestUrl);
  }
}

Widget _host(String language, UpdateService service, double textScale) =>
    ProviderScope(
      overrides: [updateServiceProvider.overrideWithValue(service)],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: PosTheme.light(fontFamily: language == 'ar' ? 'IBMPlexSansArabic' : 'IBMPlexSans'),
        locale: Locale(language),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: supportedLocales,
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
        home: const Scaffold(body: AppUpdatesSection()),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (Platform.environment['CAVE_UPDATE_CAPTURE_DIR'] == null) return;
    for (final family in ['IBMPlexSans', 'IBMPlexSansArabic']) {
      final loader = FontLoader(family);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        loader.addFont(Future.value(ByteData.sublistView(
          File('assets/fonts/$family-$weight.ttf').readAsBytesSync())));
      }
      await loader.load();
    }
    final flutterRoot = Platform.environment['FLUTTER_ROOT'] ??
      '/opt/homebrew/Caskroom/flutter/3.29.3/flutter';
    final icons = FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(
      File('$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf').readAsBytesSync())));
    await icons.load();
  });

  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'Synthetic Restaurants',
      packageName: 'invalid.synthetic.restaurants',
      version: '1.2.1',
      buildNumber: '5',
      buildSignature: '',
    );
  });

  test(
    'default silent startup check has no network or preference access',
    () async {
      var requests = 0;
      final service = _CountingService();
      final preferences = _Preferences();
      final container = ProviderContainer(
        overrides: [
          updateServiceProvider.overrideWithValue(service),
          preferencesServiceProvider.overrideWithValue(preferences),
        ],
      );
      addTearDown(container.dispose);

      await http.runWithClient(
        () async {
          expect(
            await container.read(silentUpdateCheckProvider.future),
            isNull,
          );
          expect(
            await container.read(silentUpdateCheckProvider.future),
            isNull,
          );
        },
        () => MockClient((_) async {
          requests++;
          return http.Response('{"version":"9.0.0"}', 200);
        }),
      );

      expect(service.checks, 1);
      expect(requests, 0);
      expect(preferences.reads, 0);
    },
  );

  for (final status in UpdateCheckStatus.values) {
    test(
      'silent provider only surfaces real updates: ${status.name}',
      () async {
        final result = UpdateCheckResult(
          status: status,
          currentVersion: '1.2.1',
          latestVersion: '2.0.0',
        );
        final preferences = _Preferences();
        final container = ProviderContainer(
          overrides: [
            updateServiceProvider.overrideWithValue(_ResultService(result)),
            preferencesServiceProvider.overrideWithValue(preferences),
          ],
        );
        addTearDown(container.dispose);

        final shouldSurface =
            status == UpdateCheckStatus.updateAvailable ||
            status == UpdateCheckStatus.updateRequired;
        expect(result.hasUpdate, shouldSurface);
        expect(
          await container.read(silentUpdateCheckProvider.future),
          shouldSurface ? same(result) : isNull,
        );
        expect(
          preferences.reads,
          status == UpdateCheckStatus.updateAvailable ? 1 : 0,
        );
      },
    );
  }

  for (final isRequired in [false, true]) {
    test(
      'skipping a version ${isRequired ? 'cannot suppress a required update' : 'suppresses an optional update'}',
      () async {
        final result = UpdateCheckResult(
          status:
              isRequired
                  ? UpdateCheckStatus.updateRequired
                  : UpdateCheckStatus.updateAvailable,
          currentVersion: '1.2.1',
          latestVersion: '2.0.0',
        );
        final preferences = _Preferences('2.0.0');
        final container = ProviderContainer(
          overrides: [
            updateServiceProvider.overrideWithValue(_ResultService(result)),
            preferencesServiceProvider.overrideWithValue(preferences),
          ],
        );
        addTearDown(container.dispose);

        expect(
          await container.read(silentUpdateCheckProvider.future),
          isRequired ? same(result) : isNull,
        );
        expect(preferences.reads, isRequired ? 0 : 1);
      },
    );
  }

  for (final language in ['en', 'ar']) {
    testWidgets('configured signed-release actions stay usable: $language', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final t = AppLocalizations(Locale(language));
      final result = UpdateCheckResult(
        status: UpdateCheckStatus.updateAvailable,
        currentVersion: '1.2.1+5',
        latestVersion: '1.2.1+6',
        channel: 'beta',
        releaseNotes: 'Fictional release.',
        downloadUrl: 'https://release.synthetic.invalid/installer.zip',
        artifactSha256: '0' * 64,
        artifactSize: 24,
      );
      final captureKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: captureKey,
          child: _host(language, _ResultService(result), 1.5),
        ),
      );
      await tester.tap(find.text(t.tr('checkForUpdates')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(t.tr('updateVerifyInstaller')), findsOneWidget);
      expect(find.text(t.tr('downloadUpdate')), findsOneWidget);
      expect(find.textContaining('1.2.1+6'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final captureDir = Platform.environment['CAVE_UPDATE_CAPTURE_DIR'];
      if (captureDir != null) {
        await tester.runAsync(() async {
          final boundary =
              captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory(captureDir).create(recursive: true);
          await File(
            '$captureDir/update-$language.png',
          ).writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }
    });
  }

  for (final language in ['en', 'ar']) {
    for (final narrow in [false, true]) {
      testWidgets(
        'unconfigured Updates is honest and disabled: $language ${narrow ? 'narrow/large text' : 'desktop'}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(narrow ? 360 : 1200, 900);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final service = _CountingService();
          var requests = 0;
          final t = AppLocalizations(Locale(language));
          expect(
            t.tr('appUpdatesUnavailable'),
            language == 'ar'
                ? 'التحقق من التحديثات غير متاح'
                : 'Update checks unavailable',
          );
          expect(
            t.tr('appUpdatesUnavailableDesc'),
            language == 'ar'
                ? 'لم يتم إعداد مصدر تحديث موثوق لهذا الإصدار. لم يتم التحقق من حالة تحديثه.'
                : 'A verified update source is not configured for this build. Its update status has not been checked.',
          );

          await http.runWithClient(
            () async {
              await tester.pumpWidget(_host(language, service, narrow ? 2 : 1));
              await tester.pumpAndSettle();
              expect(
                find.text(t.tr('appUpdatesUnavailableDesc')),
                findsOneWidget,
              );
              expect(find.text(t.tr('appUpdatesUnavailable')), findsOneWidget);
              expect(find.text(t.tr('appUpdatesDesc')), findsNothing);
              expect(find.text(t.tr('appUpToDate')), findsNothing);
              final button = tester.widget<OutlinedButton>(
                find.byType(OutlinedButton),
              );
              expect(button.onPressed, isNull);
              await tester.tap(find.byType(OutlinedButton));
              await tester.pumpAndSettle();
            },
            () => MockClient((_) async {
              requests++;
              return http.Response('{"version":"9.0.0"}', 200);
            }),
          );

          expect(service.checks, 0);
          expect(requests, 0);
          expect(find.byType(AlertDialog), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
