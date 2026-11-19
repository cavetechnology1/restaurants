import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:cave_restaurants/app/close_backup_guard.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_providers.dart';

class PosApp extends ConsumerWidget {
  const PosApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = ref.watch(localeProvider);
    final themeMode = ref.watch(themeModeProvider);
    final explicitBlack = ref.watch(themeBlackProvider);
    final blackTheme = ref.watch(darkSlotIsBlackProvider);
    // Fetch the platform's default dark theme once; the cached one applies first.
    ref.watch(platformDarkThemeRefreshProvider);
    final seedColor = ref.watch(themeColorProvider);
    final fontFamily = ref.watch(fontFamilyProvider);
    final fontSizeOffset = ref.watch(fontSizeOffsetProvider);
    final fontBold = ref.watch(fontBoldProvider);
    final textScale = (1 + fontSizeOffset).clamp(0.85, 1.40);

    return MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context).tr('appTitle'),
      debugShowCheckedModeBanner: false,
      theme: PosTheme.light(
        seedColor: seedColor,
        fontFamily: fontFamily == 'Default' ? null : fontFamily,
        fontSizeOffset: fontSizeOffset,
        fontBold: fontBold,
      ),
      // Dark is the navy theme; Black swaps in the near-black one.
      darkTheme: (blackTheme ? PosTheme.black : PosTheme.dark)(
        seedColor: seedColor,
        fontFamily: fontFamily == 'Default' ? null : fontFamily,
        fontSizeOffset: fontSizeOffset,
        fontBold: fontBold,
      ),
      themeMode: explicitBlack ? ThemeMode.dark : themeMode,
      locale: locale,
      supportedLocales: supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) {
        final mediaQuery = MediaQuery.of(context);
        return CloseBackupGuard(
          child: CustomerDisplayLifecycle(
            child: MediaQuery(
              data: mediaQuery.copyWith(
                textScaler: TextScaler.linear(textScale),
              ),
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
      },
      initialRoute: Routes.login,
      onGenerateInitialRoutes: generateInitialRoutes,
      onGenerateRoute: generateRoute,
    );
  }
}
