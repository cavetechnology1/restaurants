import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:window_manager/window_manager.dart';
import 'package:cave_restaurants/app/startup_window.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'settings_shared.dart';

class AppearanceTab extends ConsumerWidget {
  const AppearanceTab({super.key});

  // The same swatches as the web's shop colours and the phone app.
  static const _presetColors = [
    (Color(0xFF047283), 'Cave'),
    (Color(0xFFD97757), 'Coral'),
    (Color(0xFFDD6B20), 'Orange'),
    (Color(0xFFE53E3E), 'Red'),
    (Color(0xFFD53F8C), 'Pink'),
    (Color(0xFF805AD5), 'Purple'),
    (Color(0xFF5A67D8), 'Indigo'),
    (Color(0xFF3182CE), 'Blue'),
    (Color(0xFF38A169), 'Green'),
    (Color(0xFF2D3748), 'Dark'),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentMode = ref.watch(themeModeProvider);
    final isBlack = ref.watch(themeBlackProvider);
    final currentColor = ref.watch(themeColorProvider);
    final productImagesEnabledAsync = ref.watch(productImagesEnabledProvider);
    final productImagesEnabled = productImagesEnabledAsync.value ?? true;
    final posImageOnlyAsync = ref.watch(posImageOnlyModeProvider);
    final posImageOnlyMode = posImageOnlyAsync.value ?? false;
    final t = AppLocalizations.of(context);
    final showPremium =
        ref.watch(showPremiumFeaturesProvider).valueOrNull ?? true;

    // Light, Dark, Black and System. Black is a dark theme on a near-black
    // ground; System follows the device and never picks it.
    final modes = [
      (ThemeMode.light, false, t.tr('lightMode'), Icons.light_mode),
      (ThemeMode.dark, false, t.tr('darkMode'), Icons.dark_mode),
      (ThemeMode.dark, true, t.tr('blackMode'), Icons.circle),
      (ThemeMode.system, false, t.tr('systemMode'), Icons.settings_brightness),
    ];
    final canUseWindowManager =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;

    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (ref.watch(currentUserProvider)?.role == 'owner')
                SettingsSectionCard(
                  child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(t.tr('showPremiumFeatures')),
                    subtitle: Text(t.tr('showPremiumFeaturesBody')),
                    value: showPremium,
                    onChanged: (value) async {
                      await ref
                          .read(preferencesServiceProvider)
                          .setBool('show_premium_features', value);
                      ref.invalidate(showPremiumFeaturesProvider);
                    },
                  ),
                ),
              SettingsSectionCard(
                title: t.tr('appearance'),
                child: Column(
                  children:
                      modes.map((entry) {
                        final (mode, black, label, icon) = entry;
                        final isSelected =
                            currentMode == mode && isBlack == black;
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          color:
                              isSelected
                                  ? Theme.of(
                                    context,
                                  ).colorScheme.primaryContainer
                                  : null,
                          child: ListTile(
                            leading: Icon(
                              icon,
                              color:
                                  isSelected
                                      ? Theme.of(context).colorScheme.primary
                                      : null,
                            ),
                            title: Text(
                              label,
                              style: TextStyle(
                                fontWeight:
                                    isSelected
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                              ),
                            ),
                            trailing:
                                isSelected
                                    ? Icon(
                                      Icons.check_circle,
                                      color:
                                          Theme.of(context).colorScheme.primary,
                                    )
                                    : null,
                            onTap: () {
                              ref.read(themeModeProvider.notifier).state = mode;
                              ref.read(themeBlackProvider.notifier).state =
                                  black;
                              final modeStr = switch (mode) {
                                ThemeMode.dark => black ? 'black' : 'dark',
                                ThemeMode.system => 'system',
                                _ => 'light',
                              };
                              ref
                                  .read(preferencesServiceProvider)
                                  .setString('theme_mode', modeStr);
                            },
                          ),
                        );
                      }).toList(),
                ),
              ),
              kSettingsSectionGap,
              SettingsSectionCard(
                title: t.tr('themeColor'),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    ..._presetColors.map((entry) {
                      final (color, label) = entry;
                      final isSelected =
                          currentColor.toARGB32() == color.toARGB32();
                      return Tooltip(
                        message: label,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(24),
                          onTap: () async {
                            ref.read(themeColorProvider.notifier).state = color;
                            await ref
                                .read(preferencesServiceProvider)
                                .setString(
                                  'theme_seed_color',
                                  '${color.toARGB32()}',
                                );
                          },
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              CircleAvatar(radius: 20, backgroundColor: color),
                              if (isSelected)
                                const Icon(
                                  Icons.check,
                                  color: Colors.white,
                                  size: 18,
                                ),
                            ],
                          ),
                        ),
                      );
                    }),
                    // Custom color picker
                    _CustomColorCircle(
                      currentColor: currentColor,
                      isSelected:
                          !_presetColors.any(
                            (e) => e.$1.toARGB32() == currentColor.toARGB32(),
                          ),
                      onColorSelected: (color) async {
                        ref.read(themeColorProvider.notifier).state = color;
                        await ref
                            .read(preferencesServiceProvider)
                            .setString(
                              'theme_seed_color',
                              '${color.toARGB32()}',
                            );
                      },
                    ),
                  ],
                ),
              ),
              kSettingsSectionGap,
              SettingsSectionCard(
                title: t.tr('productDisplayMode'),
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue:
                      !productImagesEnabled
                          ? 'text'
                          : posImageOnlyMode
                          ? 'image'
                          : 'imageAndText',
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 'image',
                      child: Text(t.tr('showImage')),
                    ),
                    DropdownMenuItem(
                      value: 'text',
                      child: Text(t.tr('showText')),
                    ),
                    DropdownMenuItem(
                      value: 'imageAndText',
                      child: Text(t.tr('showImageAndText')),
                    ),
                  ],
                  onChanged: (v) async {
                    final prefs = ref.read(preferencesServiceProvider);
                    switch (v) {
                      case 'image':
                        await prefs.setBool('product_images_enabled', true);
                        await prefs.setBool('pos_image_only_mode', true);
                        break;
                      case 'text':
                        await prefs.setBool('product_images_enabled', false);
                        await prefs.setBool('pos_image_only_mode', false);
                        break;
                      case 'imageAndText':
                        await prefs.setBool('product_images_enabled', true);
                        await prefs.setBool('pos_image_only_mode', false);
                        break;
                    }
                    ref.invalidate(productImagesEnabledProvider);
                    ref.invalidate(posImageOnlyModeProvider);
                  },
                ),
              ),
              if (canUseWindowManager) ...[
                kSettingsSectionGap,
                SettingsSectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const _StartFullScreenSwitch(),
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final isFull = await windowManager.isFullScreen();
                            await windowManager.setFullScreen(!isFull);
                          },
                          icon: const Icon(Icons.fullscreen),
                          label: Text(t.tr('toggleFullscreen')),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// "Open in full screen" - saved, used the next time the till starts.
class _StartFullScreenSwitch extends StatefulWidget {
  const _StartFullScreenSwitch();

  @override
  State<_StartFullScreenSwitch> createState() => _StartFullScreenSwitchState();
}

class _StartFullScreenSwitchState extends State<_StartFullScreenSwitch> {
  final _prefs = PreferencesService();
  bool _on = true;

  @override
  void initState() {
    super.initState();
    startsFullScreen(_prefs).then((v) {
      if (mounted) setState(() => _on = v);
    }, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return SwitchListTile(
      key: const Key('start-fullscreen'),
      contentPadding: EdgeInsets.zero,
      title: Text(t.tr('startFullscreen')),
      subtitle: Text(t.tr('startFullscreenHint')),
      value: _on,
      onChanged: (v) async {
        setState(() => _on = v);
        await _prefs.setBool(startFullScreenKey, v);
      },
    );
  }
}

// ── Custom color picker circle + dialog ──────────────────────────────────────

class _CustomColorCircle extends StatelessWidget {
  const _CustomColorCircle({
    required this.currentColor,
    required this.isSelected,
    required this.onColorSelected,
  });

  final Color currentColor;
  final bool isSelected;
  final ValueChanged<Color> onColorSelected;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Custom',
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () async {
          final picked = await showDialog<Color>(
            context: context,
            builder: (_) => _ColorPickerDialog(initialColor: currentColor),
          );
          if (picked != null) onColorSelected(picked);
        },
        child: Stack(
          alignment: Alignment.center,
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: isSelected ? currentColor : null,
              child:
                  isSelected
                      ? const Icon(Icons.check, color: Colors.white, size: 18)
                      : const Icon(Icons.colorize, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}

class _ColorPickerDialog extends StatefulWidget {
  const _ColorPickerDialog({required this.initialColor});
  final Color initialColor;

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late double _hue;
  late double _saturation;
  late double _lightness;
  late TextEditingController _hexCtrl;

  static const _swatchColors = [
    Color(0xFFD32F2F),
    Color(0xFFC2185B),
    Color(0xFF7B1FA2),
    Color(0xFF512DA8),
    Color(0xFF303F9F),
    Color(0xFF1976D2),
    Color(0xFF0288D1),
    Color(0xFF0097A7),
    Color(0xFF00796B),
    Color(0xFF388E3C),
    Color(0xFF689F38),
    Color(0xFFAFB42B),
    Color(0xFFFFA000),
    Color(0xFFF57C00),
    Color(0xFFE64A19),
    Color(0xFF5D4037),
    Color(0xFF616161),
    Color(0xFF455A64),
    Color(0xFFE91E63),
    Color(0xFF9C27B0),
    Color(0xFF673AB7),
    Color(0xFF3F51B5),
    Color(0xFF2196F3),
    Color(0xFF03A9F4),
    Color(0xFF00BCD4),
    Color(0xFF009688),
    Color(0xFF4CAF50),
    Color(0xFF8BC34A),
    Color(0xFFCDDC39),
    Color(0xFFFFEB3B),
    Color(0xFFFFC107),
    Color(0xFFFF9800),
    Color(0xFFFF5722),
    Color(0xFF795548),
    Color(0xFF9E9E9E),
    Color(0xFF607D8B),
  ];

  @override
  void initState() {
    super.initState();
    final hsl = HSLColor.fromColor(widget.initialColor);
    _hue = hsl.hue;
    _saturation = hsl.saturation;
    _lightness = hsl.lightness;
    _hexCtrl = TextEditingController(text: _colorToHex(_currentColor));
  }

  @override
  void dispose() {
    _hexCtrl.dispose();
    super.dispose();
  }

  Color get _currentColor =>
      HSLColor.fromAHSL(1.0, _hue, _saturation, _lightness).toColor();

  String _colorToHex(Color c) {
    final r = (c.r * 255.0).round().clamp(0, 255);
    final g = (c.g * 255.0).round().clamp(0, 255);
    final b = (c.b * 255.0).round().clamp(0, 255);
    return r.toRadixString(16).padLeft(2, '0').toUpperCase() +
        g.toRadixString(16).padLeft(2, '0').toUpperCase() +
        b.toRadixString(16).padLeft(2, '0').toUpperCase();
  }

  void _setFromColor(Color c) {
    final hsl = HSLColor.fromColor(c);
    setState(() {
      _hue = hsl.hue;
      _saturation = hsl.saturation;
      _lightness = hsl.lightness;
      _hexCtrl.text = _colorToHex(c);
    });
  }

  void _onHexChanged(String hex) {
    final cleaned = hex.replaceAll('#', '').trim();
    if (cleaned.length == 6) {
      final v = int.tryParse(cleaned, radix: 16);
      if (v != null) {
        final c = Color(0xFF000000 | v);
        final hsl = HSLColor.fromColor(c);
        setState(() {
          _hue = hsl.hue;
          _saturation = hsl.saturation;
          _lightness = hsl.lightness;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return AlertDialog(
      title: const Text('Pick a Color'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Preview
            Container(
              height: 48,
              decoration: BoxDecoration(
                color: _currentColor,
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            const SizedBox(height: 16),

            // Hex input
            TextField(
              controller: _hexCtrl,
              decoration: InputDecoration(
                prefixText: '#',
                labelText: 'Hex Color',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.check, size: 18),
                  onPressed: () => _onHexChanged(_hexCtrl.text),
                ),
              ),
              onChanged: _onHexChanged,
            ),
            const SizedBox(height: 16),

            // Hue slider
            Row(
              children: [
                const SizedBox(width: 60, child: Text('Hue')),
                Expanded(
                  child: SliderTheme(
                    data: SliderThemeData(
                      trackHeight: 10,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 8,
                      ),
                      trackShape: _HueTrackShape(),
                    ),
                    child: Slider(
                      value: _hue,
                      min: 0,
                      max: 360,
                      onChanged:
                          (v) => setState(() {
                            _hue = v;
                            _hexCtrl.text = _colorToHex(_currentColor);
                          }),
                    ),
                  ),
                ),
              ],
            ),

            // Saturation slider
            Row(
              children: [
                const SizedBox(width: 60, child: Text('Saturation')),
                Expanded(
                  child: Slider(
                    value: _saturation,
                    min: 0,
                    max: 1,
                    activeColor: _currentColor,
                    onChanged:
                        (v) => setState(() {
                          _saturation = v;
                          _hexCtrl.text = _colorToHex(_currentColor);
                        }),
                  ),
                ),
              ],
            ),

            // Lightness slider
            Row(
              children: [
                const SizedBox(width: 60, child: Text('Lightness')),
                Expanded(
                  child: Slider(
                    value: _lightness,
                    min: 0.1,
                    max: 0.9,
                    activeColor: _currentColor,
                    onChanged:
                        (v) => setState(() {
                          _lightness = v;
                          _hexCtrl.text = _colorToHex(_currentColor);
                        }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Quick swatches
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children:
                  _swatchColors.map((c) {
                    return InkWell(
                      borderRadius: BorderRadius.circular(4),
                      onTap: () => _setFromColor(c),
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: c,
                          borderRadius: BorderRadius.circular(4),
                          border:
                              c.toARGB32() == _currentColor.toARGB32()
                                  ? Border.all(color: cs.onSurface, width: 2)
                                  : null,
                        ),
                      ),
                    );
                  }).toList(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _currentColor),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

/// Custom track shape that paints a rainbow hue gradient.
class _HueTrackShape extends RoundedRectSliderTrackShape {
  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 0,
  }) {
    final trackHeight = sliderTheme.trackHeight ?? 10;
    final trackRect = Rect.fromLTWH(
      offset.dx + 8,
      thumbCenter.dy - trackHeight / 2,
      parentBox.size.width - 16,
      trackHeight,
    );
    final rrect = RRect.fromRectAndRadius(trackRect, const Radius.circular(5));

    final colors = List.generate(
      7,
      (i) => HSLColor.fromAHSL(1.0, i * 60.0, 1.0, 0.5).toColor(),
    );
    final gradient = LinearGradient(colors: colors);
    final paint = Paint()..shader = gradient.createShader(trackRect);

    context.canvas.drawRRect(rrect, paint);
  }
}
