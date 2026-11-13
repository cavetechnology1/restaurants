import 'package:flutter/material.dart';

/// Loading placeholders for content that comes from the internet (account,
/// online shop settings, plans, payment history): grey shapes where the
/// content will be, with a light sweeping across them, instead of a bare
/// spinner. Local data loads instantly and doesn't need these.
///
/// The light is still when the system asks for reduced motion.
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child});

  final Widget child;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // Opaque: the mask paints these over the (black) shapes.
    final base = Color.alphaBlend(
      cs.onSurface.withValues(alpha: 0.08),
      cs.surfaceContainerLow,
    );
    final highlight = Color.alphaBlend(
      cs.onSurface.withValues(alpha: 0.03),
      cs.surfaceContainerLow,
    );
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Semantics(
      label: MaterialLocalizations.of(context).refreshIndicatorSemanticLabel,
      child: ExcludeSemantics(
        child: AnimatedBuilder(
          animation: _controller,
          child: widget.child,
          builder: (context, child) {
            // Sweeps from the reading-start edge to the far edge.
            final t = rtl ? 1 - _controller.value : _controller.value;
            return ShaderMask(
              blendMode: BlendMode.srcATop,
              shaderCallback:
                  (bounds) => LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [base, highlight, base],
                    stops: const [0.35, 0.5, 0.65],
                    transform: _SlideGradient(t),
                  ).createShader(bounds),
              child: child,
            );
          },
        ),
      ),
    );
  }
}

class _SlideGradient extends GradientTransform {
  const _SlideGradient(this.t);

  final double t;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * (t * 2 - 1), 0, 0);
}

/// One grey shape. Only meaningful inside a [Shimmer], which paints it.
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({
    super.key,
    this.width,
    this.height = 14,
    this.radius = 6,
    this.circle = false,
  });

  final double? width;
  final double height;
  final double radius;
  final bool circle;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: circle ? height : width,
      height: height,
      decoration: BoxDecoration(
        color: Colors.black,
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circle ? null : BorderRadius.circular(radius),
      ),
    );
  }
}

/// A few lines of text, the last one shorter.
class SkeletonLines extends StatelessWidget {
  const SkeletonLines({super.key, this.lines = 3, this.lineHeight = 12});

  final int lines;
  final double lineHeight;

  @override
  Widget build(BuildContext context) {
    return Shimmer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < lines; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            FractionallySizedBox(
              widthFactor: i == lines - 1 && lines > 1 ? 0.6 : 1,
              child: SkeletonBox(height: lineHeight),
            ),
          ],
        ],
      ),
    );
  }
}

/// Rows of a list: an optional leading circle, a title and a subtitle, and
/// a short value on the far side (payment history, shop list).
class SkeletonList extends StatelessWidget {
  const SkeletonList({super.key, this.rows = 3, this.leading = true});

  final int rows;
  final bool leading;

  @override
  Widget build(BuildContext context) {
    return Shimmer(
      child: Column(
        children: [
          for (var i = 0; i < rows; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  if (leading) ...[
                    const SkeletonBox(height: 36, circle: true),
                    const SizedBox(width: 12),
                  ],
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        FractionallySizedBox(
                          widthFactor: 0.55,
                          child: SkeletonBox(height: 13),
                        ),
                        SizedBox(height: 8),
                        FractionallySizedBox(
                          widthFactor: 0.35,
                          child: SkeletonBox(height: 11),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  const SkeletonBox(width: 64, height: 13),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A form: label + input pairs, two per row when there's room.
class SkeletonForm extends StatelessWidget {
  const SkeletonForm({super.key, this.fields = 6, this.header = true});

  final int fields;
  final bool header;

  @override
  Widget build(BuildContext context) {
    Widget field() => const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SkeletonBox(width: 90, height: 11),
        SizedBox(height: 8),
        SkeletonBox(height: 44, radius: 8),
      ],
    );
    return Shimmer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final perRow = constraints.maxWidth >= 560 ? 2 : 1;
          final rows = (fields / perRow).ceil();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (header) ...[
                const Row(
                  children: [
                    SkeletonBox(height: 64, circle: true),
                    SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FractionallySizedBox(
                            widthFactor: 0.4,
                            child: SkeletonBox(height: 16),
                          ),
                          SizedBox(height: 10),
                          FractionallySizedBox(
                            widthFactor: 0.25,
                            child: SkeletonBox(height: 12),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
              ],
              for (var r = 0; r < rows; r++) ...[
                if (r > 0) const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var c = 0; c < perRow; c++) ...[
                      if (c > 0) const SizedBox(width: 16),
                      Expanded(
                        child:
                            r * perRow + c < fields
                                ? field()
                                : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
