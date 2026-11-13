import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'settings_shared.dart';

class FontSettingsTab extends ConsumerWidget {
  const FontSettingsTab({super.key});

  static const _fontFamilies = [
    ('Default', 'Default'),
    ('NotoSans', 'Noto Sans'),
    ('NotoNaskhArabic', 'Noto Naskh Arabic'),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentFont = ref.watch(fontFamilyProvider);
    final effectiveCurrentFont =
        _fontFamilies.any((entry) => entry.$1 == currentFont)
            ? currentFont
            : 'Default';
    final currentSizeOffset = ref.watch(fontSizeOffsetProvider);
    final currentBold = ref.watch(fontBoldProvider);
    final t = AppLocalizations.of(context);

    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SettingsSectionCard(
                title: t.tr('fontSettings'),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children:
                      _fontFamilies.map((fontEntry) {
                        final (fontValue, fontLabel) = fontEntry;
                        final isSelected = fontValue == effectiveCurrentFont;
                        return ChoiceChip(
                          label: Text(fontLabel),
                          selected: isSelected,
                          onSelected: (_) {
                            ref.read(fontFamilyProvider.notifier).state =
                                fontValue;
                            ref
                                .read(preferencesServiceProvider)
                                .setString('font_family', fontValue);
                          },
                        );
                      }).toList(),
                ),
              ),
              kSettingsSectionGap,
              SettingsSectionCard(
                title: t.tr('fontSize'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${t.tr('fontScale')}: ${((1 + currentSizeOffset) * 100).round()}%',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    Slider(
                      min: -0.15,
                      max: 0.40,
                      divisions: 11,
                      value: currentSizeOffset.clamp(-0.15, 0.40).toDouble(),
                      label: '${((1 + currentSizeOffset) * 100).round()}%',
                      onChanged: (v) {
                        ref.read(fontSizeOffsetProvider.notifier).state = v;
                        ref
                            .read(preferencesServiceProvider)
                            .setDouble('font_size_offset', v);
                      },
                    ),
                    Text(
                      t.tr('fontScaleHint'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              kSettingsSectionGap,
              SettingsSectionCard(
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t.tr('boldText')),
                  subtitle: Text(t.tr('boldTextDesc')),
                  value: currentBold,
                  onChanged: (v) {
                    ref.read(fontBoldProvider.notifier).state = v;
                    ref
                        .read(preferencesServiceProvider)
                        .setBool('font_bold', v);
                  },
                ),
              ),
              kSettingsSectionGap,
              SettingsSectionCard(
                title: t.tr('preview'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.tr('fontPreviewText'),
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      t.tr('fontPreviewBrandAr'),
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      t.tr('fontPreviewBrandEn'),
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
