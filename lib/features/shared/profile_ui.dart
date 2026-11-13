import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Flips its child left to right in right-to-left layouts, for icons that do
/// not mirror by themselves (Icons.menu_open and friends). Arrows and
/// chevrons already mirror: do not wrap those.
class MirrorInRtl extends StatelessWidget {
  const MirrorInRtl({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Directionality.of(context) == TextDirection.rtl
          ? Transform.flip(flipX: true, child: child)
          : child;
}

/// A round (a person) or rounded-square (a shop's logo) picture, or the
/// initials when there is no picture.
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({
    super.key,
    this.image,
    required this.initials,
    this.size = 76,
    this.square = false,
  });

  final ImageProvider? image;
  final String initials;
  final double size;
  final bool square;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(square ? size * 0.22 : size);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: cs.primaryContainer,
        borderRadius: radius,
        border: Border.all(color: cs.outlineVariant),
        image:
            image == null
                ? null
                : DecorationImage(
                  image: image!,
                  fit: square ? BoxFit.contain : BoxFit.cover,
                  onError: (_, __) {},
                ),
      ),
      alignment: Alignment.center,
      child:
          image == null
              ? Text(
                initials,
                style: TextStyle(
                  fontSize: size * 0.36,
                  fontWeight: FontWeight.w700,
                  color: cs.onPrimaryContainer,
                ),
              )
              : null,
    );
  }
}

/// Up to two letters from a name, for an avatar without a picture.
String initialsOf(String? name, {String fallback = '?'}) {
  final parts =
      (name ?? '')
          .trim()
          .split(RegExp(r'\s+'))
          .where((p) => p.isNotEmpty)
          .toList();
  if (parts.isEmpty) return fallback;
  final first = String.fromCharCode(parts.first.runes.first);
  if (parts.length == 1) return first.toUpperCase();
  return (first + String.fromCharCode(parts.last.runes.first)).toUpperCase();
}

/// The top of a profile: a picture, the name, a line under it and a row of
/// status chips; actions sit at the end (below on a narrow window).
class ProfileHeader extends StatelessWidget {
  const ProfileHeader({
    super.key,
    required this.avatar,
    required this.title,
    this.subtitle,
    this.subtitleLtr = false,
    this.secondary,
    this.chips = const [],
    this.actions = const [],
    this.busy = false,
  });

  final Widget avatar;
  final String title;
  final String? subtitle;

  /// Emails and phone numbers read left to right even in Arabic.
  final bool subtitleLtr;

  /// A second line (for example the name in the other language).
  final String? secondary;
  final List<Widget> chips;
  final List<Widget> actions;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        if (secondary != null && secondary!.trim().isNotEmpty)
          Text(secondary!, style: text.bodyLarge?.copyWith(color: cs.onSurfaceVariant)),
        if (subtitle != null && subtitle!.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: SelectableText(
              subtitle!,
              textDirection: subtitleLtr ? TextDirection.ltr : null,
              style: text.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        if (chips.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 6, children: chips),
        ],
      ],
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          if (busy) const LinearProgressIndicator(minHeight: 2),
          Container(
            color: cs.primaryContainer.withValues(alpha: 0.28),
            padding: const EdgeInsets.all(20),
            child: LayoutBuilder(
              builder: (context, box) {
                final narrow = box.maxWidth < 560;
                final head = Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    avatar,
                    const SizedBox(width: 18),
                    Expanded(child: info),
                  ],
                );
                if (actions.isEmpty) return head;
                final bar = Wrap(spacing: 8, runSpacing: 8, children: actions);
                return narrow
                    ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [head, const SizedBox(height: 14), bar],
                    )
                    : Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(child: head),
                        const SizedBox(width: 16),
                        Flexible(
                          child: Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: bar,
                          ),
                        ),
                      ],
                    );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// One line of a profile: an icon, a label and its value.
class ProfileFact {
  const ProfileFact(
    this.icon,
    this.label,
    this.value, {
    this.ltr = false,
    this.copy = false,
  });

  final IconData icon;
  final String label;
  final String? value;

  /// Phone numbers, emails, tax IDs and links read left to right.
  final bool ltr;

  /// A small button copies the value.
  final bool copy;

  bool get empty => value == null || value!.trim().isEmpty;
}

/// A card of [ProfileFact]s in two columns on a wide window, one on a narrow
/// one. A missing value shows a dash, so the page keeps its shape.
class ProfileFacts extends StatelessWidget {
  const ProfileFacts({
    super.key,
    required this.title,
    required this.facts,
    this.icon,
    this.trailing,
    this.copiedLabel,
  });

  final String title;
  final IconData? icon;
  final Widget? trailing;
  final List<ProfileFact> facts;
  final String? copiedLabel;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 20, color: cs.primary),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(
                    title,
                    style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                if (trailing != null) trailing!,
              ],
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, box) {
                final columns = box.maxWidth >= 560 ? 2 : 1;
                final width = (box.maxWidth - (columns - 1) * 16) / columns;
                return Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  children: [
                    for (final f in facts)
                      SizedBox(
                        width: width,
                        child: _FactRow(fact: f, copiedLabel: copiedLabel),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _FactRow extends StatelessWidget {
  const _FactRow({required this.fact, this.copiedLabel});
  final ProfileFact fact;
  final String? copiedLabel;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(fact.icon, size: 20, color: cs.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  fact.label,
                  style: text.labelMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 2),
                fact.empty
                    ? Text('—', style: text.bodyMedium?.copyWith(color: cs.onSurfaceVariant))
                    : Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: SelectableText(
                        fact.value!,
                        textDirection: fact.ltr ? TextDirection.ltr : null,
                        style: text.bodyLarge,
                      ),
                    ),
              ],
            ),
          ),
          if (fact.copy && !fact.empty)
            IconButton(
              tooltip: copiedLabel,
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              icon: const Icon(Icons.copy_outlined),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: fact.value!));
                if (context.mounted && copiedLabel != null) {
                  CaveToast.show(context, copiedLabel!);
                }
              },
            ),
        ],
      ),
    );
  }
}
