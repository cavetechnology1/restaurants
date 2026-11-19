import 'package:flutter/material.dart';

import 'package:cave_restaurants/app/theme.dart';

/// Shared Cave UI pieces, the Flutter side of the Cave design system
/// (Toast, StatusBadge, EmptyState, stat tile, confirm dialog). Colours come
/// from [CaveTone] and the colour scheme; nothing here is hardcoded.

enum CaveToneKind { success, warning, error, info, neutral }

CaveTone _tone(CaveToneKind kind, Brightness b, {bool standardDark = false}) => switch (kind) {
      CaveToneKind.success => CaveTone.success(b),
      CaveToneKind.warning => CaveTone.warning(b),
      CaveToneKind.error => CaveTone.error(b),
      CaveToneKind.info => CaveTone.info(b),
      CaveToneKind.neutral => CaveTone.neutral(b, standardDark: standardDark),
    };

IconData _toneIcon(CaveToneKind kind) => switch (kind) {
      CaveToneKind.success => Icons.check_circle_outline,
      CaveToneKind.warning => Icons.warning_amber_rounded,
      CaveToneKind.error => Icons.error_outline,
      CaveToneKind.info => Icons.info_outline,
      CaveToneKind.neutral => Icons.info_outline,
    };

/// A short message at the bottom of the screen: a state icon (a shape, so
/// colour is never the only signal), the text, and an optional action.
/// Replaces ad hoc `SnackBar`s.
class CaveToast {
  CaveToast._();

  static void show(
    BuildContext context,
    String message, {
    bool? success,
    CaveToastKind? kind,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    showOn(messenger, message, success: success, kind: kind, actionLabel: actionLabel, onAction: onAction);
  }

  /// Same as [show], for code that captured the messenger before an await.
  static void showOn(
    ScaffoldMessengerState messenger,
    String message, {
    bool? success,
    CaveToastKind? kind,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    if (!messenger.mounted) {
      return;
    }
    final context = messenger.context;
    final k = kind ??
        (success == null
            ? CaveToastKind.info
            : success
                ? CaveToastKind.success
                : CaveToastKind.error);
    final cs = Theme.of(context).colorScheme;
    final tone = _tone(k.tone, cs.brightness, standardDark: CaveDark.matches(Theme.of(context)));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          backgroundColor: cs.surface,
          behavior: SnackBarBehavior.floating,
          elevation: 4,
          duration: Duration(seconds: k == CaveToastKind.error || actionLabel != null ? 8 : 4),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(CaveTokens.radiusMd),
            side: BorderSide(color: cs.outline),
          ),
          content: Row(
            children: [
              Icon(_toneIcon(k.tone), color: tone.fg, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(color: cs.onSurface, fontSize: 14),
                ),
              ),
            ],
          ),
          action: actionLabel == null
              ? null
              : SnackBarAction(
                  label: actionLabel,
                  textColor: cs.primary,
                  onPressed: onAction ?? () {},
                ),
        ),
      );
  }
}

enum CaveToastKind {
  success(CaveToneKind.success),
  warning(CaveToneKind.warning),
  error(CaveToneKind.error),
  info(CaveToneKind.info);

  const CaveToastKind(this.tone);
  final CaveToneKind tone;
}

/// A pill stating the status of a record in one or two words. The word is the
/// status; the dot and colour only support it.
class CaveBadge extends StatelessWidget {
  const CaveBadge(this.label, {super.key, this.kind = CaveToneKind.neutral});

  final String label;
  final CaveToneKind kind;

  @override
  Widget build(BuildContext context) {
    final tone = _tone(kind, Theme.of(context).brightness, standardDark: CaveDark.matches(Theme.of(context)));
    return Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: tone.bg,
        border: Border.all(color: tone.border),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: tone.fg, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(color: tone.fg, fontSize: 12, fontWeight: FontWeight.w600, height: 1.33),
          ),
        ],
      ),
    );
  }
}

/// What a list or page shows when it has nothing yet: say what is empty, what
/// to do, and offer the action.
class CaveEmptyState extends StatelessWidget {
  const CaveEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return LayoutBuilder(
      builder: (context, box) {
        // In a small space (a chart box, a narrow panel) drop the padding and
        // the extra copy so the placeholder never overflows.
        final small = box.maxHeight.isFinite && box.maxHeight < 200;
        return Center(
          child: Padding(
            padding: EdgeInsets.all(small ? 8 : 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: small ? 32 : 56,
                    height: small ? 32 : 56,
                    decoration: BoxDecoration(
                      color: cs.primaryContainer,
                      borderRadius: BorderRadius.circular(small ? CaveTokens.radiusMd : CaveTokens.radiusLg),
                    ),
                    child: Icon(icon, size: small ? 18 : 28, color: cs.onPrimaryContainer),
                  ),
                  SizedBox(height: small ? 6 : 16),
                  Text(
                    title,
                    style: small ? text.bodyMedium : text.titleMedium,
                    textAlign: TextAlign.center,
                    maxLines: small ? 2 : null,
                    overflow: small ? TextOverflow.ellipsis : null,
                  ),
                  if (message != null && !small) ...[
                    const SizedBox(height: 4),
                    Text(
                      message!,
                      style: text.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                      textAlign: TextAlign.center,
                    ),
                  ],
                  if (action != null && !small) ...[const SizedBox(height: 16), action!],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A single number with its label and an optional line under it (a badge or a
/// comparison), inside a flat bordered card.
class CaveStatTile extends StatelessWidget {
  const CaveStatTile({super.key, required this.label, required this.value, this.meta});

  final String label;
  final String value;
  final Widget? meta;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13, fontWeight: FontWeight.w500)),
            const SizedBox(height: 4),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Text(
                value,
                style: TextStyle(
                  color: cs.onSurface,
                  fontSize: 28,
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (meta != null) ...[const SizedBox(height: 4), meta!],
          ],
        ),
      ),
    );
  }
}

/// A confirm dialog: cancel first, the committing action last. Returns true
/// when confirmed. Use [destructive] for deletes; name the action on the
/// button ("Delete product"), not "OK".
Future<bool> showCaveConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  required String cancelLabel,
  bool destructive = false,
}) async {
  final cs = Theme.of(context).colorScheme;
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: Text(cancelLabel)),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(backgroundColor: cs.error, foregroundColor: cs.onError)
              : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// Approved Cave R3 title style for sign-in and splash screens.
TextStyle caveDisplayStyle(BuildContext context, {double size = 30, Color? color}) {
  final arabic = Directionality.of(context) == TextDirection.rtl;
  return TextStyle(
    fontFamily: arabic ? 'IBMPlexSansArabic' : 'IBMPlexSans',
    fontFamilyFallback: const ['IBMPlexSansArabic', 'IBMPlexSans'],
    fontSize: size,
    fontWeight: arabic ? FontWeight.w700 : FontWeight.w600,
    height: arabic ? 1.5 : 1.25,
    color: color ?? Theme.of(context).colorScheme.onSurface,
  );
}
