import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// The customer-facing screen. Pure: it draws a [DisplaySnapshot] with a
/// [DisplayConfig] and nothing else, so the second window, the settings
/// preview, the tests and the screenshots all show the same thing.
class CustomerDisplayScreen extends StatelessWidget {
  const CustomerDisplayScreen({
    super.key,
    required this.config,
    required this.snapshot,
  });

  final DisplayConfig config;
  final DisplaySnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final ar = config.isArabic;
    return Directionality(
      textDirection: ar ? TextDirection.rtl : TextDirection.ltr,
      child: LayoutBuilder(
        builder: (context, box) {
          // Everything is sized in "u": 1 u is a hundredth of the short side,
          // so one layout reads from a 1366x768 monitor to a portrait tablet.
          final u = math.max(4.0, math.min(box.maxWidth, box.maxHeight) / 100);
          final landscape = box.maxWidth >= box.maxHeight * 1.05;
          final body = switch (snapshot.stage) {
            DisplayStage.idle => _Idle(config: config, u: u),
            DisplayStage.selling => _Selling(
              config: config,
              snapshot: snapshot,
              u: u,
              landscape: landscape,
            ),
            DisplayStage.paying => _Paying(
              config: config,
              snapshot: snapshot,
              u: u,
            ),
            DisplayStage.thanks => _Thanks(
              config: config,
              snapshot: snapshot,
              u: u,
            ),
          };
          return Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              child: KeyedSubtree(key: ValueKey(snapshot.stage), child: body),
            ),
          );
        },
      ),
    );
  }
}

/// Money and other numbers read left to right even in Arabic.
class _Num extends StatelessWidget {
  const _Num(this.text, {this.style});
  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: style,
    textDirection: TextDirection.ltr,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );
}

class _Logo extends StatelessWidget {
  const _Logo({required this.config, required this.size});
  final DisplayConfig config;
  final double size;

  @override
  Widget build(BuildContext context) {
    final path = config.logoPath;
    final fallback = Image.asset(
      'assets/images/cave_restaurants_logo.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
    );
    if (path == null || path.isEmpty || !File(path).existsSync()) {
      return fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.18),
      child: Image.file(
        File(path),
        width: size,
        height: size,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => fallback,
      ),
    );
  }
}

// ---------------------------------------------------------------- idle

class _Idle extends StatefulWidget {
  const _Idle({required this.config, required this.u});
  final DisplayConfig config;
  final double u;

  @override
  State<_Idle> createState() => _IdleState();
}

class _IdleState extends State<_Idle> {
  Timer? _timer;
  int _index = 0;

  List<String> get _promos =>
      widget.config.promoImages.where((p) => File(p).existsSync()).toList();

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(_Idle old) {
    super.didUpdateWidget(old);
    if (old.config.promoSeconds != widget.config.promoSeconds ||
        old.config.promoImages.length != widget.config.promoImages.length) {
      _restart();
    }
  }

  void _restart() {
    _timer?.cancel();
    if (_promos.length > 1) {
      _timer = Timer.periodic(Duration(seconds: widget.config.promoSeconds), (
        _,
      ) {
        if (mounted) setState(() => _index = (_index + 1) % _promos.length);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.u;
    final config = widget.config;
    final cs = Theme.of(context).colorScheme;
    final s = DisplayStrings(config.isArabic);
    final promos = _promos;
    final welcome = config.welcome.isEmpty ? s.welcomeDefault : config.welcome;
    final identity = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Logo(config: config, size: u * (promos.isEmpty ? 26 : 12)),
        SizedBox(height: u * (promos.isEmpty ? 3 : 1)),
        Text(
          config.name,
          textAlign: TextAlign.center,
          style: caveDisplayStyle(
            context,
            size: u * (promos.isEmpty ? 6.5 : 4.2),
            color: promos.isEmpty ? cs.onSurface : Colors.white,
          ),
        ),
        SizedBox(height: u * 1.2),
        Text(
          welcome,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: u * (promos.isEmpty ? 3.2 : 2.4),
            color: promos.isEmpty ? cs.onSurfaceVariant : Colors.white70,
          ),
        ),
      ],
    );
    final qr = config.shopUrl;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (promos.isNotEmpty)
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 900),
            child: SizedBox.expand(
              key: ValueKey(promos[_index % promos.length]),
              child: Image.file(
                File(promos[_index % promos.length]),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox(),
              ),
            ),
          ),
        if (promos.isNotEmpty)
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00000000), Color(0xCC000000)],
                stops: [0.45, 1],
              ),
            ),
          ),
        Align(
          alignment: promos.isEmpty ? Alignment.center : Alignment.bottomCenter,
          child: Padding(padding: EdgeInsets.all(u * 4), child: identity),
        ),
        if (qr != null && qr.isNotEmpty)
          PositionedDirectional(
            end: u * 3,
            bottom: u * 3,
            child: _QrCard(data: qr, caption: s.shopQr, u: u),
          ),
      ],
    );
  }
}

class _QrCard extends StatelessWidget {
  const _QrCard({required this.data, required this.caption, required this.u});
  final String data;
  final String caption;
  final double u;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.all(u * 1.2),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(u * 1.4),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        QrImageView(
          data: data,
          size: u * 15,
          padding: EdgeInsets.zero,
          backgroundColor: Colors.white,
        ),
        SizedBox(height: u * 0.8),
        Text(
          caption,
          style: TextStyle(
            fontSize: u * 1.7,
            fontWeight: FontWeight.w600,
            color: CaveTokens.ink,
          ),
        ),
      ],
    ),
  );
}

// ------------------------------------------------------------- selling

class _Selling extends StatelessWidget {
  const _Selling({
    required this.config,
    required this.snapshot,
    required this.u,
    required this.landscape,
  });

  final DisplayConfig config;
  final DisplaySnapshot snapshot;
  final double u;
  final bool landscape;

  @override
  Widget build(BuildContext context) {
    final list = _LineList(config: config, snapshot: snapshot, u: u);
    final summary = _Summary(config: config, snapshot: snapshot, u: u);
    return Padding(
      padding: EdgeInsets.all(u * 2.4),
      child:
          landscape
              ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 62, child: list),
                  SizedBox(width: u * 2.4),
                  Expanded(flex: 38, child: summary),
                ],
              )
              : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: list),
                  SizedBox(height: u * 2),
                  summary,
                ],
              ),
    );
  }
}

class _LineList extends StatefulWidget {
  const _LineList({
    required this.config,
    required this.snapshot,
    required this.u,
  });
  final DisplayConfig config;
  final DisplaySnapshot snapshot;
  final double u;

  @override
  State<_LineList> createState() => _LineListState();
}

class _LineListState extends State<_LineList> {
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(_LineList old) {
    super.didUpdateWidget(old);
    final changed = widget.snapshot.changedIndex;
    if (changed == null) return;
    // Bring the line that just changed into view: the newest sits at the end.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final rowHeight = widget.u * (widget.config.showPictures ? 11 : 8);
      final target = (changed * rowHeight - rowHeight).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      final atEnd = changed >= widget.snapshot.lines.length - 1;
      _scroll.animateTo(
        atEnd ? _scroll.position.maxScrollExtent : target,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.u;
    final cs = Theme.of(context).colorScheme;
    final s = DisplayStrings(widget.config.isArabic);
    final lines = widget.snapshot.lines;
    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(u * 1.6),
        border: Border.all(color: cs.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(u * 2.4, u * 2, u * 2.4, u * 1.4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    s.items,
                    style: caveDisplayStyle(context, size: u * 3),
                  ),
                ),
                if (widget.snapshot.customerName != null)
                  Text(
                    '${s.yourName} ${widget.snapshot.customerName}',
                    style: TextStyle(
                      fontSize: u * 2.2,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: cs.outlineVariant),
          Expanded(
            child: ListView.separated(
              controller: _scroll,
              padding: EdgeInsets.symmetric(vertical: u * 0.6),
              itemCount: lines.length,
              separatorBuilder:
                  (_, __) => Divider(height: 1, color: cs.outlineVariant),
              itemBuilder:
                  (_, i) => _LineRow(
                    line: lines[i],
                    u: u,
                    pictures: widget.config.showPictures,
                    highlight: i == widget.snapshot.changedIndex,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LineRow extends StatelessWidget {
  const _LineRow({
    required this.line,
    required this.u,
    required this.pictures,
    required this.highlight,
  });
  final DisplayLine line;
  final double u;
  final bool pictures;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final path = line.imagePath;
    final hasImage = pictures && path != null && File(path).existsSync();
    return AnimatedContainer(
      duration: const Duration(milliseconds: 400),
      color:
          highlight ? cs.primary.withValues(alpha: 0.12) : Colors.transparent,
      padding: EdgeInsets.symmetric(horizontal: u * 2.4, vertical: u * 1.1),
      child: Row(
        children: [
          if (pictures)
            Container(
              width: u * 8,
              height: u * 8,
              margin: EdgeInsetsDirectional.only(end: u * 1.8),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(u * 1.2),
              ),
              clipBehavior: Clip.antiAlias,
              child:
                  hasImage
                      ? Image.file(
                        File(path),
                        fit: BoxFit.cover,
                        cacheWidth: 240,
                        errorBuilder: (_, __, ___) => const SizedBox(),
                      )
                      : Icon(
                        Icons.shopping_bag_outlined,
                        size: u * 3.6,
                        color: cs.onSurfaceVariant,
                      ),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  line.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: u * 2.8,
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                  ),
                ),
                SizedBox(height: u * 0.3),
                Row(
                  children: [
                    _Num(
                      '${line.qtyText} × ${line.unitText}',
                      style: TextStyle(
                        fontSize: u * 2.1,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    if (line.discountText != null) ...[
                      SizedBox(width: u * 1.2),
                      _Num(
                        line.discountText!,
                        style: TextStyle(
                          fontSize: u * 2.1,
                          color: cs.tertiary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
                if (line.note != null)
                  Text(
                    line.note!,
                    style: TextStyle(
                      fontSize: u * 2,
                      fontStyle: FontStyle.italic,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(width: u * 1.4),
          _Num(
            line.totalText,
            style: TextStyle(fontSize: u * 3, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({
    required this.config,
    required this.snapshot,
    required this.u,
  });
  final DisplayConfig config;
  final DisplaySnapshot snapshot;
  final double u;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = DisplayStrings(config.isArabic);
    final black =
        Theme.of(context).scaffoldBackgroundColor == CaveTokens.charcoal;
    final onPrimary = CaveDark.matches(Theme.of(context))
        ? cs.onPrimary
        : CaveTokens.on(cs.primary, black: black);
    Widget row(String label, String? value, {bool strong = false}) {
      if (value == null) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.symmetric(vertical: u * 0.6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: u * 2.4,
                  color: cs.onSurfaceVariant,
                  fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
            _Num(
              value,
              style: TextStyle(
                fontSize: u * 2.6,
                fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: EdgeInsets.all(u * 2.4),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(u * 1.6),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _Logo(config: config, size: u * 7),
              SizedBox(width: u * 1.6),
              Expanded(
                child: Text(
                  config.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: caveDisplayStyle(context, size: u * 2.8),
                ),
              ),
            ],
          ),
          Column(
            children: [
              row(s.subtotal, snapshot.subtotalText),
              row(s.discount, snapshot.discountText),
              row(s.service, snapshot.serviceText),
              row(s.tax, snapshot.taxText),
            ],
          ),
          Container(
            padding: EdgeInsets.symmetric(horizontal: u * 2.4, vertical: u * 2),
            decoration: BoxDecoration(
              color: cs.primary,
              borderRadius: BorderRadius.circular(u * 1.4),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.total,
                  style: TextStyle(
                    fontSize: u * 2.4,
                    color: onPrimary.withValues(alpha: 0.85),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: _Num(
                    snapshot.totalText ?? '',
                    style: TextStyle(
                      fontSize: u * 7.5,
                      fontWeight: FontWeight.w800,
                      color: onPrimary,
                      height: 1.1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// -------------------------------------------------------------- paying

class _Paying extends StatelessWidget {
  const _Paying({
    required this.config,
    required this.snapshot,
    required this.u,
  });
  final DisplayConfig config;
  final DisplaySnapshot snapshot;
  final double u;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = DisplayStrings(config.isArabic);
    final payment = snapshot.payment ?? DisplayPayment.cash;
    final qrPath = snapshot.whishQrPath;
    final qrBytes = snapshot.whishQrBytes;
    final hasQr =
        qrBytes != null ||
        (snapshot.whishQrBase64 == null &&
            qrPath != null &&
            File(qrPath).existsSync());
    final black =
        Theme.of(context).scaffoldBackgroundColor == CaveTokens.charcoal;
    final onPrimary = CaveDark.matches(Theme.of(context))
        ? cs.onPrimary
        : CaveTokens.on(cs.primary, black: black);

    Widget big(String label, String? value, {Color? color, double size = 7}) {
      if (value == null || value.isEmpty) return const SizedBox.shrink();
      return Column(
        children: [
          Text(
            label,
            style: TextStyle(fontSize: u * 2.6, color: cs.onSurfaceVariant),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: _Num(
              value,
              style: TextStyle(
                fontSize: u * size,
                fontWeight: FontWeight.w800,
                color: color,
                height: 1.15,
              ),
            ),
          ),
        ],
      );
    }

    return Center(
      child: Container(
        constraints: BoxConstraints(maxWidth: u * 100),
        margin: EdgeInsets.all(u * 3),
        padding: EdgeInsets.all(u * 4),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(u * 2),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: u * 2.4,
                vertical: u * 0.9,
              ),
              decoration: BoxDecoration(
                color: cs.primary,
                borderRadius: BorderRadius.circular(u * 5),
              ),
              child: Text(
                s.paying(payment),
                style: TextStyle(
                  fontSize: u * 2.6,
                  fontWeight: FontWeight.w700,
                  color: onPrimary,
                ),
              ),
            ),
            SizedBox(height: u * 2.4),
            big(s.amountDue, snapshot.totalText, size: 9),
            if (payment == DisplayPayment.cash ||
                payment == DisplayPayment.mixed) ...[
              SizedBox(height: u * 2.4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  Flexible(
                    child: big(s.tendered, snapshot.tenderedText, size: 5),
                  ),
                  if (snapshot.changeText != null)
                    Flexible(
                      child: big(
                        s.change,
                        snapshot.changeText,
                        size: 5,
                        color: cs.primary,
                      ),
                    ),
                ],
              ),
            ],
            if (payment == DisplayPayment.whish) ...[
              SizedBox(height: u * 2.4),
              if (hasQr)
                Container(
                  padding: EdgeInsets.all(u),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(u * 1.4),
                  ),
                  child:
                      qrBytes != null
                          ? Image.memory(
                            qrBytes,
                            width: u * 26,
                            height: u * 26,
                            fit: BoxFit.contain,
                            errorBuilder:
                                (_, __, ___) => const Icon(Icons.broken_image),
                          )
                          : Image.file(
                            File(qrPath!),
                            width: u * 26,
                            height: u * 26,
                            fit: BoxFit.contain,
                          ),
                ),
              if (snapshot.whishPhone != null) ...[
                SizedBox(height: u * 1.4),
                Text(
                  s.whishHint,
                  style: TextStyle(
                    fontSize: u * 2.2,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                _Num(
                  snapshot.whishPhone!,
                  style: TextStyle(
                    fontSize: u * 3.6,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
            if (payment == DisplayPayment.due && snapshot.customerName != null)
              Padding(
                padding: EdgeInsets.only(top: u * 2),
                child: Text(
                  snapshot.customerName!,
                  style: TextStyle(
                    fontSize: u * 3.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// -------------------------------------------------------------- thanks

class _Thanks extends StatelessWidget {
  const _Thanks({
    required this.config,
    required this.snapshot,
    required this.u,
  });
  final DisplayConfig config;
  final DisplaySnapshot snapshot;
  final double u;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = DisplayStrings(config.isArabic);
    final black =
        Theme.of(context).scaffoldBackgroundColor == CaveTokens.charcoal;
    final onPrimary = CaveDark.matches(Theme.of(context))
        ? cs.onPrimary
        : CaveTokens.on(cs.primary, black: black);
    final review = snapshot.reviewUrl;
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.6, end: 1),
                  duration: const Duration(milliseconds: 520),
                  curve: Curves.elasticOut,
                  builder:
                      (_, v, child) => Transform.scale(scale: v, child: child),
                  child: Container(
                    width: u * 16,
                    height: u * 16,
                    decoration: BoxDecoration(
                      color: cs.primary,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.check_rounded,
                      size: u * 10,
                      color: onPrimary,
                    ),
                  ),
                ),
                SizedBox(height: u * 3),
                Text(
                  s.thanks,
                  textAlign: TextAlign.center,
                  style: caveDisplayStyle(context, size: u * 8),
                ),
                SizedBox(height: u),
                Text(
                  config.name.isEmpty ? s.thanksSub : config.name,
                  style: TextStyle(fontSize: u * 3, color: cs.onSurfaceVariant),
                ),
                if (snapshot.changeText != null) ...[
                  SizedBox(height: u * 3),
                  Text(
                    s.change,
                    style: TextStyle(
                      fontSize: u * 2.6,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  _Num(
                    snapshot.changeText!,
                    style: TextStyle(
                      fontSize: u * 6.5,
                      fontWeight: FontWeight.w800,
                      color: cs.primary,
                    ),
                  ),
                ],
                SizedBox(height: u * 2.4),
                Wrap(
                  spacing: u * 3,
                  runSpacing: u,
                  alignment: WrapAlignment.center,
                  children: [
                    if (snapshot.receiptNumber != null)
                      _Fact(
                        label: s.receipt,
                        value: snapshot.receiptNumber!,
                        u: u,
                      ),
                    if (snapshot.pointsText != null)
                      _Fact(label: s.points, value: snapshot.pointsText!, u: u),
                  ],
                ),
              ],
            ),
          ),
          if (review != null && review.isNotEmpty) ...[
            SizedBox(width: u * 8),
            _QrCard(data: review, caption: s.review, u: u * 1.3),
          ],
        ],
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value, required this.u});
  final String label;
  final String value;
  final double u;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      children: [
        Text(
          label,
          style: TextStyle(fontSize: u * 2, color: cs.onSurfaceVariant),
        ),
        _Num(
          value,
          style: TextStyle(fontSize: u * 3, fontWeight: FontWeight.w700),
        ),
      ],
    );
  }
}
