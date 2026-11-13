import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class ReceiptCustomizationTab extends ConsumerStatefulWidget {
  const ReceiptCustomizationTab({super.key});

  @override
  ConsumerState<ReceiptCustomizationTab> createState() =>
      _ReceiptCustomizationTabState();
}

class _ReceiptCustomizationTabState
    extends ConsumerState<ReceiptCustomizationTab> {
  bool _loading = true;
  String _logoPosition = 'top';
  double _fontSize = 9.0;
  bool _showTaxId = true;
  bool _showCustomerInfo = true;
  final _socialCtrl = TextEditingController();
  final _cf1LabelCtrl = TextEditingController();
  final _cf1ValueCtrl = TextEditingController();
  final _cf2LabelCtrl = TextEditingController();
  final _cf2ValueCtrl = TextEditingController();
  final _footerCtrl = TextEditingController();
  final _thankYouCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final svc = ref.read(receiptSettingsServiceProvider);
    final s = await svc.load();
    _logoPosition = s.logoPosition;
    _fontSize = s.fontSize;
    _showTaxId = s.showTaxId;
    _showCustomerInfo = s.showCustomerInfo;
    _socialCtrl.text = s.socialMedia ?? '';
    _cf1LabelCtrl.text = s.customField1Label ?? '';
    _cf1ValueCtrl.text = s.customField1Value ?? '';
    _cf2LabelCtrl.text = s.customField2Label ?? '';
    _cf2ValueCtrl.text = s.customField2Value ?? '';
    _thankYouCtrl.text = s.thankYouMessage ?? 'Thank you!';
    final profile = await ref.read(shopServiceProvider).getProfile();
    _footerCtrl.text = profile.receiptFooter ?? '';
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save() async {
    final settings = ReceiptSettings(
      logoPosition: _logoPosition,
      fontSize: _fontSize,
      showTaxId: _showTaxId,
      showCustomerInfo: _showCustomerInfo,
      socialMedia:
          _socialCtrl.text.trim().isEmpty ? null : _socialCtrl.text.trim(),
      customField1Label:
          _cf1LabelCtrl.text.trim().isEmpty ? null : _cf1LabelCtrl.text.trim(),
      customField1Value:
          _cf1ValueCtrl.text.trim().isEmpty ? null : _cf1ValueCtrl.text.trim(),
      customField2Label:
          _cf2LabelCtrl.text.trim().isEmpty ? null : _cf2LabelCtrl.text.trim(),
      customField2Value:
          _cf2ValueCtrl.text.trim().isEmpty ? null : _cf2ValueCtrl.text.trim(),
      thankYouMessage:
          _thankYouCtrl.text.trim().isEmpty ? null : _thankYouCtrl.text.trim(),
    );
    await ref.read(receiptSettingsServiceProvider).save(settings);
    final profile = await ref.read(shopServiceProvider).getProfile();
    await ref
        .read(shopServiceProvider)
        .updateProfile(
          profile.copyWith(
            receiptFooter:
                _footerCtrl.text.trim().isEmpty
                    ? null
                    : _footerCtrl.text.trim(),
          ),
        );
    ref.invalidate(shopProfileProvider);
    ref.invalidate(whishSettingsProvider);
    if (mounted) {
      CaveToast.show(
        context,
        AppLocalizations.of(context).tr('receiptSettingsSaved'),
      );
    }
  }

  @override
  void dispose() {
    _socialCtrl.dispose();
    _cf1LabelCtrl.dispose();
    _cf1ValueCtrl.dispose();
    _cf2LabelCtrl.dispose();
    _cf2ValueCtrl.dispose();
    _footerCtrl.dispose();
    _thankYouCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final t = AppLocalizations.of(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t.tr('receiptCustomization'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 20),

              Text(
                t.tr('logoPosition'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(value: 'top', label: Text(t.tr('top'))),
                  ButtonSegment(value: 'left', label: Text(t.tr('left'))),
                  ButtonSegment(value: 'none', label: Text(t.tr('none'))),
                ],
                selected: {_logoPosition},
                onSelectionChanged:
                    (v) => setState(() => _logoPosition = v.first),
              ),
              const SizedBox(height: 20),

              Text(
                t.tr('receiptFontSize'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children:
                    [7.0, 8.0, 9.0, 10.0, 11.0, 12.0].map((size) {
                      return ChoiceChip(
                        label: Text('${size.toInt()}pt'),
                        selected: _fontSize == size,
                        onSelected: (_) => setState(() => _fontSize = size),
                      );
                    }).toList(),
              ),
              const SizedBox(height: 20),

              SwitchListTile(
                title: Text(t.tr('showTaxId')),
                value: _showTaxId,
                onChanged: (v) => setState(() => _showTaxId = v),
              ),
              SwitchListTile(
                title: Text(t.tr('showCustomerInfo')),
                value: _showCustomerInfo,
                onChanged: (v) => setState(() => _showCustomerInfo = v),
              ),
              const SizedBox(height: 16),

              TextField(
                controller: _socialCtrl,
                decoration: InputDecoration(
                  labelText: t.tr('socialMediaHandles'),
                  hintText: '@cave.technology',
                ),
                maxLines: 2,
              ),
              const SizedBox(height: 12),

              Text(
                t.tr('customFields'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _cf1LabelCtrl,
                      decoration: InputDecoration(
                        labelText: '${t.tr('label')} 1',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _cf1ValueCtrl,
                      decoration: InputDecoration(
                        labelText: '${t.tr('value')} 1',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _cf2LabelCtrl,
                      decoration: InputDecoration(
                        labelText: '${t.tr('label')} 2',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _cf2ValueCtrl,
                      decoration: InputDecoration(
                        labelText: '${t.tr('value')} 2',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              TextField(
                controller: _thankYouCtrl,
                decoration: InputDecoration(labelText: t.tr('thankYouMessage')),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _footerCtrl,
                decoration: InputDecoration(labelText: t.tr('receiptFooter')),
                maxLines: 2,
              ),
              const SizedBox(height: 24),

              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  onPressed: _save,
                  child: Text(t.tr('save')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
