import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/shared/powered_by_cave.dart';

import 'startup_window.dart';

/// Starts real local work after the splash's first frame, with no timer or
/// minimum duration. A retry cannot overlap the previous initialization.
class PosStartup extends StatefulWidget {
  const PosStartup({
    super.key,
    required this.initialize,
    required this.locale,
    this.window,
  });
  final Future<Widget> Function() initialize;
  final Locale locale;
  final SplashWindow? window;

  @override
  State<PosStartup> createState() => _PosStartupState();
}

class _PosStartupState extends State<PosStartup> {
  Widget? _app;
  Object? _error;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _open();
    });
  }

  Future<void> _open({bool retry = false}) async {
    if (_opening) return;
    _opening = true;
    if (retry) {
      setState(() => _error = null);
      await _present(widget.window?.begin);
      if (!mounted) return;
    }
    Widget? app;
    Object? error;
    try {
      app = await widget.initialize();
    } catch (e, st) {
      debugPrint('[main] startup failed: $e\n$st');
      error = e;
    }
    if (!mounted) return;
    await _present(widget.window?.finish);
    if (!mounted) return;
    setState(() {
      _app = app;
      _error = error;
      _opening = false;
    });
  }

  Future<void> _present(Future<void> Function()? action) async {
    try {
      await action?.call().timeout(const Duration(seconds: 3));
    } catch (_) {
      // Window presentation must never prevent local startup or recovery.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_app != null) return _app!;
    final arabic = widget.locale.languageCode == 'ar';
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: widget.locale,
      supportedLocales: supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        fontFamily: arabic ? 'IBMPlexSansArabic' : 'IBMPlexSans',
        fontFamilyFallback: const ['IBMPlexSansArabic', 'IBMPlexSans'],
        colorScheme: const ColorScheme.dark(
          onSurfaceVariant: Color(0xBDFFFFFF),
        ),
      ),
      home:
          _error == null
              ? const PosStartupSplash()
              : Builder(
                builder: (context) {
                  final t = AppLocalizations.of(context);
                  return Scaffold(
                    backgroundColor: const Color(0xFF061B35),
                    body: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 560),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.error_outline, size: 48),
                              const SizedBox(height: 16),
                              Text(
                                t.tr('startupFailed'),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                t.tr('startupRecovery'),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 16),
                              SelectableText(
                                '$_error',
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 12),
                              ),
                              const SizedBox(height: 16),
                              FilledButton(
                                onPressed: () => _open(retry: true),
                                child: Text(t.tr('startupRetry')),
                              ),
                              const PoweredByCave(startup: true),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
    );
  }
}

/// Approved 642 × 396 design; scrolls at small sizes or larger text scales.
class PosStartupSplash extends StatelessWidget {
  const PosStartupSplash({super.key});

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final arabic = t.isRtl;
    return Scaffold(
      backgroundColor: const Color(0xFF061B35),
      body: Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(0, -.45),
                radius: .8,
                colors: [Color(0x3300B8CE), Color(0x0000B8CE)],
              ),
            ),
          ),
          const IgnorePointer(child: CustomPaint(painter: SplashWaves())),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = math.min(642.0, constraints.maxWidth);
                final logoSize = math.min(210.0, width * .327);
                return Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 8,
                    ),
                    child: SizedBox(
                      width: math.max(0, width - 48),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Image.asset(
                            'assets/images/cave_restaurants_logo.png',
                            width: logoSize,
                            height: logoSize,
fit: BoxFit.contain,
                            excludeFromSemantics: true,
                          ),
                          ShaderMask(
                            shaderCallback:
                                (bounds) => const LinearGradient(
                                  colors: [
                                    Colors.white,
                                    Color(0xFFEDFAFF),
                                    Color(0xFF32E4E9),
                                  ],
                                  stops: [0, .55, 1],
                                ).createShader(bounds),
                            child: Text(
                              t.tr('appTitle'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: math.min(
                                  arabic ? 50.0 : 64.0,
                                  width * (arabic ? .078 : .10),
                                ),
                                height: arabic ? 1.344 : 1.05,
                                fontWeight: FontWeight.w600,
                                letterSpacing: arabic ? 0 : -2,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          const PoweredByCave(startup: true),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: 214,
                            child:
                                MediaQuery.disableAnimationsOf(context)
                                    ? Semantics(
                                      label: t.tr('loading'),
                                      child: const SizedBox(
                                        height: 4,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.all(
                                              Radius.circular(8),
                                            ),
                                            gradient: LinearGradient(
                                              colors: [
                                                Color(0xFF0A4C71),
                                                Color(0xFF62E3EC),
                                                Color(0xFF0A4C71),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    )
                                    : LinearProgressIndicator(
                                      minHeight: 4,
                                      borderRadius: BorderRadius.circular(8),
                                      backgroundColor: const Color(0xFF0A4C71),
                                      color: const Color(0xFF39DDE8),
                                      semanticsLabel: t.tr('loading'),
                                    ),
                          ),
                          const SizedBox(height: 8),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              t.tr('loading'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 12,
                                height: 1.6,
                                color: Color(0xFFA6CBED),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class SplashWaves extends CustomPainter {
  const SplashWaves();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 1284, size.height / 744);
    final first =
        Path()
          ..moveTo(605, 744)
          ..cubicTo(835, 744, 1007, 699, 1115, 515)
          ..cubicTo(1172, 414, 1207, 348, 1284, 315);
    final second =
        Path()
          ..moveTo(619, 744)
          ..cubicTo(821, 739, 969, 707, 1095, 572)
          ..cubicTo(1176, 486, 1218, 458, 1284, 453);
    for (final path in [first, second]) {
      canvas.drawPath(
        Path.from(path)
          ..lineTo(1284, 744)
          ..close(),
        Paint()..color = const Color(0x180B7A9D),
      );
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = const Color(0x5509B6D1),
      );
    }
    canvas.drawPath(
      Path()
        ..moveTo(800, 744)
        ..cubicTo(1013, 707, 1097, 572, 1210, 619)
        ..cubicTo(1240, 631, 1268, 658, 1284, 668)
        ..lineTo(1284, 744)
        ..close(),
      Paint()..color = const Color(0x94031B37),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(SplashWaves oldDelegate) => false;
}
