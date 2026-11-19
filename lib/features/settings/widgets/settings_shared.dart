import 'package:cave_restaurants/features/shared/setting_help.dart';
import 'package:flutter/material.dart';
import 'package:cave_restaurants/app/theme.dart';

const kSettingsPagePadding = EdgeInsets.all(24);
const kSettingsSectionGap = SizedBox(height: 16);

class SettingsSectionCard extends StatelessWidget {
  const SettingsSectionCard({
    super.key,
    required this.child,
    this.title,
    this.subtitle,
    this.icon,
    this.trailing,
  });

  final Widget child;
  final String? title;
  final String? subtitle;

  /// Shown before the title, in the theme's primary color.
  final IconData? icon;

  /// Shown at the end of the title row (e.g. a status chip).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final helpTopic = SettingHelpButton.topicForTitle(context, title);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null) ...[
              Row(
                children: [
                  if (icon != null) ...[
                    Icon(
                      icon,
                      size: 20,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Text(
                      title!,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (helpTopic != null) SettingHelpButton(topic: helpTopic),
                  if (trailing != null) trailing!,
                ],
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
              ],
              const SizedBox(height: 12),
            ],
            child,
          ],
        ),
      ),
    );
  }
}

/// A settings page is normally its own scrolling, centered, padded page.
/// When [embedded] (shown inside another page, like the Account & Cloud
/// steps) it returns just the content so the host controls scrolling/width.
Widget settingsTabBody({
  required bool embedded,
  required Widget child,
  double maxWidth = 500,
}) {
  if (embedded) return child;
  return SingleChildScrollView(
    padding: kSettingsPagePadding,
    child: Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    ),
  );
}

/// Two form fields side by side on a wide page, stacked on a narrow one.
class SettingsFieldPair extends StatelessWidget {
  const SettingsFieldPair({
    super.key,
    required this.first,
    required this.second,
  });

  final Widget first;
  final Widget second;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 520) {
          return Column(children: [first, const SizedBox(height: 12), second]);
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: first),
            const SizedBox(width: 12),
            Expanded(child: second),
          ],
        );
      },
    );
  }
}

/// A small colored label, e.g. "Connected" / "On this computer only".
class SettingsStatusChip extends StatelessWidget {
  const SettingsStatusChip({
    super.key,
    required this.label,
    required this.icon,
    this.positive = true,
  });

  final String label;
  final IconData icon;
  final bool positive;

  @override
  Widget build(BuildContext context) {
    final b = Theme.of(context).brightness;
    final tone = positive ? CaveTone.success(b) : CaveTone.neutral(b, standardDark: CaveDark.matches(Theme.of(context)));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: tone.bg,
        border: Border.all(color: tone.border),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: tone.fg),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelMedium?.copyWith(color: tone.fg),
          ),
        ],
      ),
    );
  }
}

/// A note shown in place of an online-only form while offline.
class SettingsOfflineNote extends StatelessWidget {
  const SettingsOfflineNote({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_outlined, size: 20, color: cs.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}
