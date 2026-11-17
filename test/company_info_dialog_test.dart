// Reach the real company dialog through its actual sidebar entry points.
// Every provider is synthetic and platform effects are intercepted: no DB,
// browser, contact application or real clipboard is accessed by these tests.
import 'dart:async';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _urlChannel = MethodChannel('plugins.flutter.io/url_launcher');
const _packageChannel = MethodChannel('dev.fluttercommunity.plus/package_info');

Widget _host(String language, {double textScale = 1}) => ProviderScope(
  overrides: [
    currentUserProvider.overrideWith((_) => null),
    shopProfileProvider.overrideWith(
      (_) async =>
          const ShopProfile(name: 'Synthetic shop', baseCurrency: 'USD'),
    ),
    restaurantModeProvider.overrideWith((_) async => true),
    showPremiumFeaturesProvider.overrideWith((_) async => false),
    premiumFeatureAvailableProvider('TABLE_ORDERING').overrideWith((_) => true),
    authBypassEnabledProvider.overrideWith((_) async => true),
    cloudSyncEnabledProvider.overrideWith((_) async => false),
  ],
  child: MaterialApp(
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
    home: const Scaffold(
      body: Row(
        children: [
          AppSidebar(currentRoute: Routes.dashboard),
          Expanded(child: SizedBox()),
        ],
      ),
    ),
  ),
);

Future<void> _open(WidgetTester tester, {bool shop = false}) async {
  final images = find.descendant(
    of: find.byType(AppSidebar),
    matching: find.byType(Image),
  );
  // Brand and shop both really call the dialog in AppSidebar; do not construct
  // a separate test-only dialog or invoke a private implementation directly.
  final image = shop ? images.at(1) : images.first;
  await tester.tap(
    find.ancestor(of: image, matching: find.byType(InkWell)).first,
  );
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
}

Finder _dialogText(String text) =>
    find.descendant(of: find.byType(AlertDialog), matching: find.text(text));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> launches;
  late List<String> copies;
  late Object launchResult;
  late Object? copyResult;

  setUp(() {
    launches = [];
    copies = [];
    launchResult = true;
    copyResult = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      _packageChannel,
      (_) async => {
        'appName': 'Cave Restaurants',
        'packageName': 'technology.cave.restaurants',
        'version': '9.8.7',
        'buildNumber': '6',
      },
    );
    messenger.setMockMethodCallHandler(_urlChannel, (call) async {
      expect(call.method, 'launch');
      launches.add(call);
      if (launchResult is Exception) throw launchResult;
      if (launchResult is Future<bool>) return launchResult as Future<bool>;
      return launchResult;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copies.add((call.arguments as Map)['text'] as String);
        if (copyResult is Exception) throw copyResult!;
        if (copyResult is Future<void>) await (copyResult as Future<void>);
      }
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_urlChannel, null);
    messenger.setMockMethodCallHandler(_packageChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets(
    'brand and shop open honest unconfigured links, copy contacts and reopen',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_host('en'));
      await tester.pumpAndSettle();
      await _open(tester);
      expect(_dialogText('Not configured for this product'), findsNWidgets(3));
      expect(_dialogText('https://disabled.invalid'), findsNothing);
      for (final label in ['Website', 'Terms', 'Privacy']) {
        await tester.ensureVisible(_dialogText(label));
        await tester.tap(_dialogText(label));
        await tester.pumpAndSettle();
      }
      expect(launches, isEmpty, reason: 'Unconfigured links are not actions');
      await tester.tap(_dialogText('Copy'));
      await tester.pumpAndSettle();
      expect(
        copies,
        hasLength(1),
        reason: 'Prove the fake clipboard intercepted Copy',
      );
      expect(
        copies.single,
        'Cave | كهف\nEmail: info@cave.technology\nPhone: +96181804403\nWhatsApp: +96181804403\nSocial Media Handles: @cavetechnology\nLinkedIn: @cavetechnology\nApp Version: v9.8.7+6',
      );
      expect(copies.single, isNot(contains('disabled.invalid')));
      await tester.tap(_dialogText('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await _open(tester, shop: true);
      expect(_dialogText('Company Information'), findsOneWidget);
      await tester.tap(_dialogText('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language 320px dialog scrolls at 2x text and keeps actions usable',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_host(language, textScale: 2));
        await tester.pumpAndSettle();
        await _open(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Dialog must not overflow',
        );
        final t = AppLocalizations(Locale(language));
        for (final key in [
          'website',
          'email',
          'phone',
          'whatsapp',
          'socialMediaHandles',
          'linkedin',
          'terms',
          'privacy',
        ]) {
          await tester.ensureVisible(_dialogText(t.tr(key)));
          await tester.pumpAndSettle();
          expect(
            _dialogText(t.tr(key)).hitTestable(),
            findsOneWidget,
            reason: key,
          );
          expect(tester.takeException(), isNull, reason: key);
        }
        await tester.ensureVisible(
          _dialogText('${t.tr('appVersion')}: v9.8.7+6'),
        );
        await tester.pumpAndSettle();
        expect(
          _dialogText('${t.tr('appVersion')}: v9.8.7+6').hitTestable(),
          findsOneWidget,
        );
        await tester.tap(_dialogText(t.tr('copy')));
        await tester.pumpAndSettle();
        expect(copies, hasLength(1));
        expect(
          copies.single,
          contains('${t.tr('email')}: info@cave.technology'),
        );
        expect(copies.single, isNot(contains('disabled.invalid')));
        expect(launches, isEmpty);
        await tester.tap(_dialogText(t.tr('close')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        await _open(tester, shop: true);
        launchResult = false;
        await tester.ensureVisible(_dialogText(t.tr('email')));
        await tester.tap(_dialogText(t.tr('email')));
        await tester.pumpAndSettle();
        expect(launches, hasLength(1));
        final error = _dialogText(t.tr('companyContactOpenFailed'));
        await tester.ensureVisible(error);
        await tester.pumpAndSettle();
        expect(error.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(_dialogText(t.tr('close')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'each retained contact action reaches only the intercepted external launcher',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_host('en'));
      await tester.pumpAndSettle();
      await _open(tester);
      for (final label in ['Email', 'Phone', 'WhatsApp']) {
        await tester.ensureVisible(_dialogText(label));
        await tester.tap(_dialogText(label));
        await tester.pumpAndSettle();
      }
      expect(launches.map((call) => (call.arguments as Map)['url']), [
        'mailto:info@cave.technology',
        'tel:+96181804403',
        'https://wa.me/96181804403',
      ]);
      for (final call in launches) {
        expect((call.arguments as Map)['useSafariVC'], isFalse);
        expect((call.arguments as Map)['useWebView'], isFalse);
      }
      expect(copies, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  for (final language in ['en', 'ar']) {
    for (final throws in [false, true]) {
      testWidgets(
        '$language contact launch ${throws ? 'exception' : 'false'} is visible and recoverable',
        (tester) async {
          tester.view.physicalSize = const Size(1400, 1000);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          launchResult =
              throws
                  ? PlatformException(code: 'synthetic-launch-error')
                  : false;
          await tester.pumpWidget(_host(language));
          await tester.pumpAndSettle();
          await _open(tester);
          final t = AppLocalizations(Locale(language));
          await tester.tap(_dialogText(t.tr('email')));
          await tester.pumpAndSettle();
          expect(
            launches,
            hasLength(1),
            reason: 'Prove launch failure came from the fake',
          );
          expect(
            _dialogText(t.tr('companyContactOpenFailed')).hitTestable(),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          launchResult = true;
          await tester.tap(_dialogText(t.tr('email')));
          await tester.pumpAndSettle();
          expect(launches, hasLength(2));
          expect(_dialogText(t.tr('companyContactOpenFailed')), findsNothing);
          await tester.tap(_dialogText(t.tr('close')));
          await tester.pumpAndSettle();
          await _open(tester);
          expect(_dialogText(t.tr('companyContactOpenFailed')), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  testWidgets(
    'a late contact result cannot affect a closed and reopened dialog',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final pending = Completer<bool>();
      launchResult = pending.future;
      await tester.pumpWidget(_host('en'));
      await tester.pumpAndSettle();
      await _open(tester);
      await tester.tap(_dialogText('Email'));
      await tester.pump();
      expect(launches, hasLength(1));
      await tester.tap(_dialogText('Close'));
      await tester.pumpAndSettle();
      await _open(tester, shop: true);
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(
        _dialogText(
          'Could not open this contact. You can copy the contact details instead.',
        ),
        findsNothing,
      );
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an older failed contact cannot overwrite a newer successful action',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final pending = Completer<bool>();
      launchResult = pending.future;
      await tester.pumpWidget(_host('en'));
      await tester.pumpAndSettle();
      await _open(tester);
      await tester.tap(_dialogText('Email'));
      await tester.pump();
      launchResult = true;
      await tester.tap(_dialogText('Phone'));
      await tester.pumpAndSettle();
      expect(launches, hasLength(2));
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(
        _dialogText(
          'Could not open this contact. You can copy the contact details instead.',
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language clipboard failure is honest, visible at 320px/2x and recoverable',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        copyResult = PlatformException(code: 'synthetic-copy-error');
        await tester.pumpWidget(_host(language, textScale: 2));
        await tester.pumpAndSettle();
        await _open(tester);
        final t = AppLocalizations(Locale(language));
        await tester.tap(_dialogText(t.tr('copy')));
        await tester.pumpAndSettle();
        expect(
          copies,
          hasLength(1),
          reason: 'Prove the clipboard failure was fake-intercepted',
        );
        expect(
          _dialogText(t.tr('companyContactCopyFailed')).hitTestable(),
          findsOneWidget,
        );
        expect(find.text(t.tr('copied')), findsNothing);
        expect(_dialogText(t.tr('companyContactOpenFailed')), findsNothing);
        expect(tester.takeException(), isNull);
        copyResult = null;
        await tester.tap(_dialogText(t.tr('copy')));
        await tester.pumpAndSettle();
        expect(copies, hasLength(2));
        expect(_dialogText(t.tr('companyContactCopyFailed')), findsNothing);
        expect(find.text(t.tr('copied')), findsOneWidget);
        expect(launches, isEmpty);
        await tester.tap(_dialogText(t.tr('close')));
        await tester.pumpAndSettle();
        await _open(tester, shop: true);
        expect(_dialogText(t.tr('companyContactCopyFailed')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final fail in [false, true]) {
    testWidgets(
      'a late clipboard ${fail ? 'failure' : 'success'} cannot update a reopened dialog',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final pending = Completer<void>();
        copyResult = pending.future;
        await tester.pumpWidget(_host('en'));
        await tester.pumpAndSettle();
        await _open(tester);
        await tester.tap(_dialogText('Copy'));
        await tester.pump();
        expect(copies, hasLength(1));
        await tester.tap(_dialogText('Close'));
        await tester.pumpAndSettle();
        await _open(tester, shop: true);
        if (fail) {
          pending.completeError(
            PlatformException(code: 'synthetic-copy-error'),
          );
        } else {
          pending.complete();
        }
        await tester.pumpAndSettle();
        final t = AppLocalizations(const Locale('en'));
        expect(_dialogText(t.tr('companyContactCopyFailed')), findsNothing);
        expect(find.text(t.tr('copied')), findsNothing);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
