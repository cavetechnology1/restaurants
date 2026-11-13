import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/barcode_label_service.dart';

/// Shows the label-printing configuration dialog and handles print / save.
Future<void> showLabelPrintDialog(
  BuildContext context,
  WidgetRef ref,
  ProductEntity product,
) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _LabelPrintDialog(product: product, ref: ref),
  );
}

class _LabelPrintDialog extends ConsumerStatefulWidget {
  const _LabelPrintDialog({required this.product, required this.ref});

  final ProductEntity product;
  // ignore: unused_field
  final WidgetRef ref;

  @override
  ConsumerState<_LabelPrintDialog> createState() => _LabelPrintDialogState();
}

class _LabelPrintDialogState extends ConsumerState<_LabelPrintDialog> {
  BarcodeLabelConfig _cfg = const BarcodeLabelConfig();
  bool _printing = false;
  bool _saving = false;
  String _shopName = '';

  final _copiesCtrl = TextEditingController(text: '1');

  @override
  void initState() {
    super.initState();
    _loadShopName();
  }

  Future<void> _loadShopName() async {
    final shop = await ref.read(shopServiceProvider).getProfile();
    if (mounted) setState(() => _shopName = shop.name);
  }

  @override
  void dispose() {
    _copiesCtrl.dispose();
    super.dispose();
  }

  int get _copies => int.tryParse(_copiesCtrl.text) ?? 1;

  /// Key that uniquely identifies the current preview config; changing any
  /// field causes FutureBuilder to re-run the preview render.
  String get _previewKey =>
      '${_cfg.size.index}_${_cfg.symbology.index}_${_cfg.showName}'
      '_${_cfg.showPrice}_${_cfg.showSku}_${_cfg.showShopName}_$_shopName';

  Future<Uint8List?> _buildPreviewImage() async {
    final service = BarcodeLabelService();
    final shop = await ref.read(shopServiceProvider).getProfile();
    final bytes = await service.buildLabelsPdf(
      product: widget.product,
      config: _cfg.copyWith(copies: 1),
      currency: shop.baseCurrency,
      shopName: shop.name,
    );
    final images = Printing.raster(bytes, pages: [0], dpi: 150);
    final first = await images.first;
    return first.toPng();
  }

  Future<void> _print() async {
    final cfg = _cfg.copyWith(copies: _copies.clamp(1, 500));
    setState(() => _printing = true);
    try {
      final service = BarcodeLabelService();
      final preferredPrinter =
          ref.read(preferredPrinterNameProvider).valueOrNull;
      final shop = await ref.read(shopServiceProvider).getProfile();
      await service.printLabels(
        product: widget.product,
        config: cfg,
        currency: shop.baseCurrency,
        shopName: shop.name,
        preferredPrinterName: preferredPrinter,
      );
      if (mounted) Navigator.pop(context);
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  Future<void> _savePdf() async {
    final cfg = _cfg.copyWith(copies: _copies.clamp(1, 500));
    setState(() => _saving = true);
    try {
      final service = BarcodeLabelService();
      final shop = await ref.read(shopServiceProvider).getProfile();
      final path = await service.saveLabelsPdf(
        product: widget.product,
        config: cfg,
        currency: shop.baseCurrency,
        shopName: shop.name,
      );
      if (!mounted) return;
      if (path != null) {
        await launchUrl(
          Uri.file(path),
          mode: LaunchMode.externalApplication,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.label_outline),
          const SizedBox(width: 8),
          Expanded(child: Text(t.tr('printLabels'))),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // ── Label preview ─────────────────────────────────
              FutureBuilder<Uint8List?>(
                key: ValueKey(_previewKey),
                future: _buildPreviewImage(),
                builder: (context, snap) {
                  return Card(
                    elevation: 0,
                    color: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                      side: BorderSide(color: cs.outlineVariant),
                    ),
                    child: SizedBox(
                      height: 100,
                      child: Center(
                        child: snap.connectionState == ConnectionState.waiting
                            ? const CircularProgressIndicator()
                            : snap.data != null
                                ? ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.memory(
                                      snap.data!,
                                      fit: BoxFit.contain,
                                    ),
                                  )
                                : Icon(
                                    Icons.image_not_supported_outlined,
                                    color: cs.outlineVariant,
                                  ),
                      ),
                    ),
                  );
                },
              ),
              const Divider(height: 20),

              // Product info
              _InfoRow(t.tr('product'), widget.product.name),
              _InfoRow(
                t.tr('barcode'),
                widget.product.barcode.isNotEmpty
                    ? widget.product.barcode
                    : widget.product.sku.isNotEmpty
                        ? widget.product.sku
                        : '${widget.product.id}',
              ),
              const Divider(height: 24),

              // ── Label size ───────────────────────────────────
              Text(
                t.tr('labelSize'),
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(color: cs.primary),
              ),
              const SizedBox(height: 8),
              _SizeSelector(
                selected: _cfg.size,
                onChanged: (s) => setState(() => _cfg = _cfg.copyWith(size: s)),
                t: t,
              ),
              const SizedBox(height: 16),

              // ── Barcode type ─────────────────────────────────
              Text(
                t.tr('barcodeType'),
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(color: cs.primary),
              ),
              const SizedBox(height: 8),
              SegmentedButton<BarcodeSymbology>(
                segments: [
                  ButtonSegment(
                    value: BarcodeSymbology.code128,
                    label: Text(t.tr('barcodeCode128')),
                    icon: const Icon(Icons.barcode_reader, size: 16),
                  ),
                  ButtonSegment(
                    value: BarcodeSymbology.qrCode,
                    label: Text(t.tr('barcodeQr')),
                    icon: const Icon(Icons.qr_code, size: 16),
                  ),
                ],
                selected: {_cfg.symbology},
                onSelectionChanged: (s) =>
                    setState(() => _cfg = _cfg.copyWith(symbology: s.first)),
              ),
              const SizedBox(height: 16),

              // ── Fields to show ───────────────────────────────
              Text(
                t.tr('labelFields'),
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(color: cs.primary),
              ),
              CheckboxListTile(
                dense: true,
                title: Text(t.tr('showShopName')),
                value: _cfg.showShopName,
                onChanged: (v) => setState(
                  () => _cfg = _cfg.copyWith(showShopName: v ?? false),
                ),
                controlAffinity: ListTileControlAffinity.leading,
              ),
              CheckboxListTile(
                dense: true,
                title: Text(t.tr('name')),
                value: _cfg.showName,
                onChanged: (v) =>
                    setState(() => _cfg = _cfg.copyWith(showName: v ?? true)),
                controlAffinity: ListTileControlAffinity.leading,
              ),
              CheckboxListTile(
                dense: true,
                title: Text(t.tr('price')),
                value: _cfg.showPrice,
                onChanged: (v) =>
                    setState(() => _cfg = _cfg.copyWith(showPrice: v ?? true)),
                controlAffinity: ListTileControlAffinity.leading,
              ),
              CheckboxListTile(
                dense: true,
                title: Text(t.tr('sku')),
                value: _cfg.showSku,
                onChanged: (v) =>
                    setState(() => _cfg = _cfg.copyWith(showSku: v ?? false)),
                controlAffinity: ListTileControlAffinity.leading,
              ),
              const SizedBox(height: 16),

              // ── Copies ───────────────────────────────────────
              Text(
                t.tr('labelCopies'),
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(color: cs.primary),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: 120,
                child: TextField(
                  controller: _copiesCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                    labelText: t.tr('copies'),
                    prefixIcon: const Icon(Icons.copy, size: 18),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.tr('cancel')),
        ),
        OutlinedButton.icon(
          onPressed: _saving ? null : _savePdf,
          icon: _saving
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.picture_as_pdf, size: 16),
          label: Text(t.tr('savePdf')),
        ),
        FilledButton.icon(
          onPressed: (_printing || _copies < 1) ? null : _print,
          icon: _printing
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.print, size: 16),
          label: Text(t.tr('print')),
        ),
      ],
    );
  }
}

// ── Helper widgets ─────────────────────────────────────────────────────────

class _InfoRow extends StatelessWidget {
  const _InfoRow(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Text(
            '$label: ',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: Theme.of(context).colorScheme.outline),
          ),
          Expanded(
            child: Text(
              value,
              style: Theme.of(context).textTheme.bodySmall,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _SizeSelector extends StatelessWidget {
  const _SizeSelector({
    required this.selected,
    required this.onChanged,
    required this.t,
  });

  final BarcodeLabelSize selected;
  final ValueChanged<BarcodeLabelSize> onChanged;
  final AppLocalizations t;

  @override
  Widget build(BuildContext context) {
    const sizes = [
      (BarcodeLabelSize.small, '38×25 mm', 'Small'),
      (BarcodeLabelSize.medium, '57×32 mm', 'Medium'),
      (BarcodeLabelSize.large, '80×40 mm', 'Large'),
      (BarcodeLabelSize.a4Sheet, 'A4 Sheet', '30/page'),
    ];

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: sizes.map((s) {
        final (size, dim, desc) = s;
        final isSelected = selected == size;
        final cs = Theme.of(context).colorScheme;
        return InkWell(
          onTap: () => onChanged(size),
          borderRadius: BorderRadius.circular(8),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isSelected ? cs.primary : cs.outlineVariant,
                width: isSelected ? 2 : 1,
              ),
              color: isSelected
                  ? cs.primary.withValues(alpha: 0.08)
                  : Colors.transparent,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  dim,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                    color: isSelected ? cs.primary : null,
                  ),
                ),
                Text(
                  desc,
                  style: TextStyle(fontSize: 11, color: cs.outline),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }
}
