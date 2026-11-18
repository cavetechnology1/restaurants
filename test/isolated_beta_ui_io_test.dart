import 'package:package_info_plus/package_info_plus.dart';
import 'package:cave_restaurants/app/theme.dart';
// Actual pages, actual SQLite preferences, owned files only. No native app launch.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';
import 'package:cave_restaurants/core/services/help_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_settings.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_providers.dart';
import 'package:cave_restaurants/features/customer_display/ui/customer_display_settings_page.dart';
import 'package:cave_restaurants/features/help/help_center_screen.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _Deny extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('owned HTTP deny');
  }
}

class _Picker extends FilePicker {
  _Picker(this.path);
  final String path;
  int calls = 0;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    calls++;
    expect(type, FileType.image);
    return FilePickerResult([
      PlatformFile(name: 'selected.png', size: 1, path: path),
    ]);
  }
}

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
);
String? _fileImagePath(ImageProvider provider) {
  if (provider is FileImage) return provider.file.path;
  if (provider is ResizeImage) return _fileImagePath(provider.imageProvider);
  return null;
}

Future<void> _progress(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 150 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue, reason: 'actual async page operation completed');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Unit-test runners do not register the native FilePicker singleton. Install
  // an owned sentinel first so saving/restoring the effective picker never reads
  // an uninitialized plugin field or reaches the native dialog.
  FilePicker.platform = _Picker('/unreachable-owned-picker-canary');
  setUpAll(() async {
    for (final family in ['IBMPlexSans', 'IBMPlexSansArabic']) {
      final loader = FontLoader(family);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        loader.addFont(rootBundle.load('assets/fonts/$family-$weight.ttf'));
      }
      await loader.load();
    }
  });
  late void Function(FlutterErrorDetails)? previousErrorHandler;
  setUp(() {
    previousErrorHandler = FlutterError.onError;
    FlutterError.onError = (details) {
      // Preserve the binding's error/failure handling and emit the full origin
      // diagnostic rather than only takeException's short overflow summary.
      debugPrint(details.toString());
      previousErrorHandler?.call(details);
    };
  });
  tearDown(() {
    FlutterError.onError = previousErrorHandler;
  });
  for (final kind in ['outside', 'nonasset', 'owned']) {
    testWidgets(
      'real promo remove preserves beta $kind boundary and persisted preferences',
      (tester) async {
        final f = await tester.runAsync(_Fixture.open);
        final fixture = f!;
        try {
          final path =
              kind == 'outside'
                  ? '${fixture.base.path}/outside.png'
                  : kind == 'nonasset'
                  ? '${fixture.root}/unrelated.png'
                  : '${fixture.root}/customer_display/promo_owned.png';
          await tester.runAsync(() async {
            await File(path).parent.create(recursive: true);
            await File(path).writeAsBytes(_png);
            await CustomerDisplaySettingsStore().save(
              CustomerDisplaySettings(promoImages: [path]),
            );
          });
          await fixture.mount(tester, const CustomerDisplaySettingsPage());
          await _progress(
            tester,
            () =>
                fixture.container
                    .read(customerDisplaySettingsProvider.notifier)
                    .loaded,
          );
          final denied = IsolatedBetaRuntime.enabled && kind != 'owned';
          final images = tester
              .widgetList<Image>(find.byType(Image))
              .where((image) => _fileImagePath(image.image) == path);
          expect(images, denied ? isEmpty : hasLength(1));
          expect(
            fixture.container.read(customerDisplayConfigProvider).promoImages,
            denied ? isEmpty : [path],
          );
          if (denied) {
            expect(
              find.byIcon(Icons.image_not_supported_outlined),
              findsOneWidget,
            );
          }
          final remove = find.descendant(
            of: find.byTooltip(
              AppLocalizations(const Locale('en')).tr('cdRemovePicture'),
            ),
            matching: find.byType(InkWell),
          );
          expect(remove, findsOneWidget);
          // Invoke the actual rendered action without scrolling/touching unrelated controls.
          tester.widget<InkWell>(remove).onTap!();
          if (denied) {
            await _progress(
              tester,
              () => find.byType(SnackBar).evaluate().isNotEmpty,
            );
          } else {
            var gone = false;
            for (var i = 0; i < 150 && !gone; i++) {
              await tester.runAsync(() async {
                gone =
                    !await File(path).exists() &&
                    (await CustomerDisplaySettingsStore().load())
                        .promoImages
                        .isEmpty;
              });
              await tester.pump(const Duration(milliseconds: 20));
            }
            expect(gone, isTrue);
          }
          await tester.runAsync(() async {
            expect(await File(path).exists(), denied);
            expect(
              (await CustomerDisplaySettingsStore().load()).promoImages,
              denied ? [path] : isEmpty,
            );
            if (denied) expect(await File(path).readAsBytes(), _png);
          });
          expect(
            fixture.container.read(customerDisplaySettingsProvider).enabled,
            isFalse,
          );
          expect(
            fixture.container
                .read(customerDisplaySettingsProvider)
                .tabletEnabled,
            isFalse,
          );
        } finally {
          await fixture.close(tester);
        }
      },
    );
  }
  for (final linked in [true, false]) {
    testWidgets(
      'real promo import linked=$linked preserves destination boundary',
      (tester) async {
        final fixture = (await tester.runAsync(_Fixture.open))!;
        final previous = FilePicker.platform;
        try {
          final selected = '${fixture.root}/selected.png';
          final outside = Directory('${fixture.base.path}/outside-import');
          await tester.runAsync(() async {
            await File(selected).writeAsBytes(_png);
            await outside.create();
            await File('${outside.path}/sentinel').writeAsString('unchanged');
            if (linked) {
              await Link(
                '${fixture.root}/customer_display',
              ).create(outside.path);
            }
          });
          final picker = _Picker(selected);
          FilePicker.platform = picker;
          await fixture.mount(tester, const CustomerDisplaySettingsPage());
          await _progress(
            tester,
            () =>
                fixture.container
                    .read(customerDisplaySettingsProvider.notifier)
                    .loaded,
          );
          final button = find.ancestor(
            of: find.byIcon(Icons.add_photo_alternate_outlined),
            matching: find.byWidgetPredicate((w) => w is OutlinedButton),
          );
          expect(button, findsOneWidget);
          tester.widget<OutlinedButton>(button).onPressed!();
          if (IsolatedBetaRuntime.enabled && linked) {
            await _progress(
              tester,
              () => find.byType(SnackBar).evaluate().isNotEmpty,
            );
          } else {
            await _progress(
              tester,
              () =>
                  fixture.container
                      .read(customerDisplaySettingsProvider)
                      .promoImages
                      .isNotEmpty,
            );
          }
          expect(picker.calls, 1);
          await tester.runAsync(() async {
            expect(
              await File('${outside.path}/sentinel').readAsString(),
              'unchanged',
            );
            if (IsolatedBetaRuntime.enabled && linked) {
              expect((await outside.list().toList()).length, 1);
              expect(
                (await CustomerDisplaySettingsStore().load()).promoImages,
                isEmpty,
              );
            } else {
              expect(
                (await CustomerDisplaySettingsStore().load()).promoImages,
                hasLength(1),
              );
            }
          });
        } finally {
          FilePicker.platform = previous;
          await fixture.close(tester);
        }
      },
    );
  }
  testWidgets('bundled Help service and real screen need no outbound client', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(_Fixture.open))!;
    try {
      final deny = _Deny();
      fixture.deny = deny;
      HttpOverrides.global = deny;
      expect(() => HttpClient(), throwsStateError);
      expect(deny.calls, 1);
      deny.calls = 0;
      final articles = await tester.runAsync(() => HelpService().local());
      expect(articles, isNotEmpty);
      await fixture.mount(tester, const HelpCenterScreen());
      await _progress(
        tester,
        () => articles!.any((a) => find.text(a.title).evaluate().isNotEmpty),
      );
      expect(deny.calls, 0);
      expect(find.byType(HelpCenterScreen), findsOneWidget);
    } finally {
      await fixture.close(tester);
    }
  });
}

class _Fixture {
  _Fixture(this.base, this.root, this.paths, this.http, this.container);
  final Directory base;
  final String root;
  final PathProviderPlatform paths;
  final HttpOverrides? http;
  final ProviderContainer container;
  int vaultCalls = 0;
  late _Deny deny;
  static Future<_Fixture> open() async {
    IsolatedBetaRuntime.resetForTesting();
    PackageInfo.setMockInitialValues(
      appName: IsolatedBetaRuntime.appName,
      packageName: IsolatedBetaRuntime.appId,
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    final paths = PathProviderPlatform.instance;
    final http = HttpOverrides.current;
    final raw = await Directory.systemTemp.createTemp('owned-beta-ui-');
    final base = Directory(await raw.resolveSymbolicLinks());
    final root =
        '${base.path}/Library/Application Support/${IsolatedBetaRuntime.appId}';
    await Directory(root).create(recursive: true);
    final provider = _Paths(root);
    PathProviderPlatform.instance = provider;
    await IsolatedBetaRuntime.prepare(
      identityProbe:
          () async => {
            'appId': IsolatedBetaRuntime.appId,
            'appName': IsolatedBetaRuntime.appName,
            'appVersion': '1.0.0',
            'appBuild': '1',
          },
      supportCandidateProbe: () async => root,
      isMacOS: true,
    );
    if (IsolatedBetaRuntime.enabled) {
      expect(() => HttpClient(), throwsStateError);
    }
    final deny = _Deny();
    HttpOverrides.global = deny;
    expect(() => HttpClient(), throwsStateError);
    expect(deny.calls, 1);
    deny.calls = 0;
    await AppDatabase.instance.init();
    final container = ProviderContainer(
      overrides: [
        cloudSyncEnabledProvider.overrideWith((_) async => false),
        isOnlineProvider.overrideWith((_) => Stream.value(false)),
        restaurantModeProvider.overrideWith((_) async => false),
        showPremiumFeaturesProvider.overrideWith((_) async => false),
        premiumFeatureAvailableProvider(
          'TABLE_ORDERING',
        ).overrideWith((_) => false),
        authBypassEnabledProvider.overrideWith((_) async => false),
        silentUpdateCheckProvider.overrideWith((_) async => null),
        localStorageHealthProvider.overrideWith((_) => Stream.value(null)),
        licenseStatusProvider.overrideWith(
          (_) => Stream.value(
            LicenseStatus(
              state: LicenseState.none,
              license: null,
              clock: ClockHealth.ok(DateTime.utc(2026)),
            ),
          ),
        ),
      ],
    );
    await container.read(shopProfileProvider.future);
    final fixture = _Fixture(base, root, paths, http, container);
    fixture.deny = deny;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async {
        fixture.vaultCalls++;
        throw PlatformException(code: 'owned-vault-denied');
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.leanflutter.plugins/screen_retriever'),
      (_) async => throw PlatformException(code: 'owned-monitor-denied'),
    );
    await expectLater(
      const MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      ).invokeMethod<void>('read', {'key': 'owned-positive-canary'}),
      throwsA(isA<PlatformException>()),
    );
    expect(fixture.vaultCalls, 1);
    fixture.vaultCalls = 0;
    return fixture;
  }

  Future<void> mount(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          theme: PosTheme.light(fontFamily: 'IBMPlexSans'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: Scaffold(body: page),
        ),
      ),
    );
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    container.dispose();
    await tester.runAsync(() async {
      await AppDatabase.instance.db.rawQuery('SELECT 1');
      await AppDatabase.instance.close();
      IsolatedBetaRuntime.resetForTesting();
      PathProviderPlatform.instance = paths;
      HttpOverrides.global = http;
      await base.delete(recursive: true);
    });
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.leanflutter.plugins/screen_retriever'),
      null,
    );
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    expect(vaultCalls, 0);
    expect(deny.calls, 0);
    expect(tester.takeException(), isNull);
  }
}
