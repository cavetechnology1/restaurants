import 'package:cave_restaurants/features/shared/setting_help.dart';
import 'dart:io';
import 'package:uuid/uuid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:cave_restaurants/core/utils/image_compress.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/products/label_print_dialog.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class ProductFormScreen extends ConsumerStatefulWidget {
  const ProductFormScreen({super.key, this.productId});
  final int? productId;

  @override
  ConsumerState<ProductFormScreen> createState() => _ProductFormScreenState();
}

class _ProductFormScreenState extends ConsumerState<ProductFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _skuCtrl = TextEditingController();
  final _barcodeCtrl = TextEditingController();
  final _costPriceCtrl = TextEditingController(text: '0');
  final _sellPriceCtrl = TextEditingController();
  final _discountPriceCtrl = TextEditingController();
  final _stockCtrl = TextEditingController(text: '0');
  final _descriptionCtrl = TextEditingController();
  final _lowStockCtrl = TextEditingController(text: '5');
  int? _categoryId;
  int? _brandId;
  String? _imagePath;
  bool _loading = true;
  bool _isGenerating = false;
  bool _saving = false, _saveUnconfirmed = false;
  String? _generatedSku;
  bool _soldByWeight = false;
  String _unit = 'kg';

  bool get _isEdit => widget.productId != null;

  @override
  void initState() {
    super.initState();
    _loadData();
    _barcodeCtrl.addListener(() => setState(() {}));
  }

  Future<void> _loadData() async {
    if (_isEdit) {
      final rows = await ref
          .read(productServiceProvider)
          .listProducts(activeOnly: false);
      final p = rows.firstWhere((x) => x.id == widget.productId);
      _nameCtrl.text = p.name;
      _skuCtrl.text = p.sku;
      _barcodeCtrl.text = p.barcode;
      _costPriceCtrl.text = p.costPrice.toString();
      _sellPriceCtrl.text = p.sellPrice.toString();
      _stockCtrl.text = p.stockQty.toString();
      _lowStockCtrl.text = p.lowStockThreshold.toString();
      _discountPriceCtrl.text = p.discountPrice?.toString() ?? '';
      _descriptionCtrl.text = p.description ?? '';
      _categoryId = p.categoryId;
      _brandId = p.brandId;
      _imagePath = p.imagePath;
      _soldByWeight = p.isWeightBased;
      _unit = p.unit ?? 'kg';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _pickImage() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.image);
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.first;
    if (picked.path == null) return;

    // Copy to app support dir
    final supportDir = await getApplicationSupportDirectory();
    final imgDir = Directory(p.join(supportDir.path, 'product_images'));
    if (!await imgDir.exists()) await imgDir.create(recursive: true);

    // Shrunk and re-encoded like the web does (see compressProductImage):
    // a raw phone photo is several MB, and every one of them otherwise
    // weighs down backups, the product grid and cloud upload.
    final original = await File(picked.path!).readAsBytes();
    final compressed = await compressProductImage(original);
    final ext = compressed?.extension ?? p.extension(picked.path!);
    final destName = '${DateTime.now().millisecondsSinceEpoch}$ext';
    final dest = p.join(imgDir.path, destName);
    if (compressed != null && compressed.bytes.length < original.length) {
      await File(dest).writeAsBytes(compressed.bytes, flush: true);
    } else {
      await File(picked.path!).copy(dest);
    }

    if (!mounted) return;
    setState(() => _imagePath = dest);
  }

  Future<void> _generateBarcode() async {
    setState(() => _isGenerating = true);
    try {
      final code =
          await ref.read(barcodeGeneratorServiceProvider).generateNext();
      _barcodeCtrl.text = code;
    } finally {
      if (mounted) setState(() => _isGenerating = false);
    }
  }

  Future<void> _save() async {
    if (_saving || _saveUnconfirmed || !_formKey.currentState!.validate()) {
      return;
    }
    final actor = ref.read(currentUserProvider);
    final t = AppLocalizations.of(context);
    final draft = ProductEntity(
      id: widget.productId ?? 0,
      name: _nameCtrl.text.trim(),
      sku: _skuCtrl.text.trim(),
      barcode: _barcodeCtrl.text.trim(),
      costPrice: double.tryParse(_costPriceCtrl.text) ?? 0,
      sellPrice: double.tryParse(_sellPriceCtrl.text) ?? 0,
      discountPrice:
          _discountPriceCtrl.text.trim().isEmpty
              ? null
              : double.tryParse(_discountPriceCtrl.text),
      stockQty: double.tryParse(_stockCtrl.text) ?? 0,
      lowStockThreshold: double.tryParse(_lowStockCtrl.text) ?? 5,
      // Only the qualified current profile fills currency before persistence.
      currencyCode: '',
      categoryId: _categoryId,
      brandId: _brandId,
      imagePath: _imagePath,
      description:
          _descriptionCtrl.text.trim().isEmpty
              ? null
              : _descriptionCtrl.text.trim(),
      pricingMethod: _soldByWeight ? 'weight' : 'fixed',
      unit: _soldByWeight ? _unit : null,
    );
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    var completed = false, writeAttempted = false;
    try {
      final shopProfile = await ref.read(shopServiceProvider).getProfile();
      final baseCurrency = shopProfile.baseCurrency;
      final codeMode = await ref.read(productCodeModeProvider.future);
      if (!mounted || !identical(ref.read(currentUserProvider), actor)) return;
      final manualSku = draft.sku;
      if (!{'required', 'optional', 'hidden'}.contains(codeMode)) return;
      if (!_isEdit &&
          manualSku.isEmpty &&
          !{'optional', 'hidden'}.contains(codeMode)) {
        return;
      }
      // Preserve every existing/manual identifier, including historical blanks.
      // Only a new product in optional/hidden mode gets a generated import SKU.
      final sku =
          !_isEdit &&
                  manualSku.isEmpty &&
                  {'optional', 'hidden'}.contains(codeMode)
              ? (_generatedSku ??= 'IMP-${const Uuid().v4()}')
              : manualSku;

      final product = draft.copyWith(sku: sku, currencyCode: baseCurrency);
      final svc = ref.read(productServiceProvider);
      await svc.assertCatalogPricing(product);
      if (!mounted || !identical(ref.read(currentUserProvider), actor)) return;
      writeAttempted = true;
      if (_isEdit) {
        await svc.update(product, actorId: actor?.id);
      } else {
        final result = await svc.create(product, actorId: actor?.id);
        if (result.cloudPending && mounted) {
          CaveToast.show(context, t.tr('localSavedPendingCloud'));
        }
        if (result.limitReached) {
          if (mounted) CaveToast.show(context, t.tr('productLimitReached'));
          return;
        }
      }
      completed = true;
    } on StateError catch (error) {
      if (mounted) {
        if (!writeAttempted && '$error'.contains('CATALOG_CURRENCY')) {
          CaveToast.show(context, t.tr('catalogCurrencyReview'));
        } else {
          setState(() => _saveUnconfirmed = true);
        }
      }
    } catch (_) {
      // A local commit may precede a failed optional cloud response. Require
      // an explicit Products review; do not generate another key or retry.
      if (mounted) setState(() => _saveUnconfirmed = true);
    } finally {
      if (mounted) {
        ref.invalidate(productListProvider);
        setState(() => _saving = false);
      }
    }
    if (mounted && completed) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _skuCtrl.dispose();
    _barcodeCtrl.dispose();
    _costPriceCtrl.dispose();
    _sellPriceCtrl.dispose();
    _discountPriceCtrl.dispose();
    _stockCtrl.dispose();
    _lowStockCtrl.dispose();
    _descriptionCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final categories = ref.watch(categoryListProvider);
    final brands = ref.watch(brandListProvider);
    final productCodeMode =
        ref.watch(productCodeModeProvider).value ?? 'required';
    final skuRequired = productCodeMode == 'required';
    final skuHidden = productCodeMode == 'hidden';
    final t = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEdit ? t.tr('editProduct') : t.tr('newProduct')),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          canPop: !_saving,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Image column
              Column(
                children: [
                  Container(
                    width: 180,
                    height: 180,
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey.shade300),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child:
                        _imagePath != null
                            ? ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.file(
                                File(_imagePath!),
                                fit: BoxFit.cover,
                                errorBuilder:
                                    (_, __, ___) => const Icon(
                                      Icons.broken_image,
                                      size: 64,
                                    ),
                              ),
                            )
                            : const Icon(
                              Icons.image,
                              size: 64,
                              color: Colors.grey,
                            ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _saving || _saveUnconfirmed ? null : _pickImage,
                    icon: const Icon(Icons.upload),
                    label: Text(t.tr('pickImage')),
                  ),
                ],
              ),
              const SizedBox(width: 32),

              // Fields column
              Expanded(
                child: Column(
                  children: [
                    TextFormField(
                      enabled: !_saving && !_saveUnconfirmed,
                      controller: _nameCtrl,
                      decoration: InputDecoration(
                        labelText: t.tr('productName'),
                      ),
                      validator:
                          (v) => v == null || v.isEmpty ? 'Required' : null,
                    ),
                    if (!skuHidden) ...[
                      const SizedBox(height: 12),
                      TextFormField(
                        enabled: !_saving && !_saveUnconfirmed,
                        controller: _skuCtrl,
                        textDirection: TextDirection.ltr,
                        textAlign: ltrValueAlign(context),
                        decoration: InputDecoration(
                          labelText: t.tr('sku'),
                          suffixIcon: const SettingHelpButton(topic: 'sku'),
                          hintText: skuRequired ? null : t.tr('optional'),
                        ),
                        validator:
                            skuRequired
                                ? (v) =>
                                    (v == null || v.trim().isEmpty)
                                        ? t.tr('requiredField')
                                        : null
                                : null,
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextFormField(
                      enabled: !_saving && !_saveUnconfirmed,
                      controller: _barcodeCtrl,
                      textDirection: TextDirection.ltr,
                      textAlign: ltrValueAlign(context),
                      decoration: InputDecoration(
                        labelText: t.tr('barcode'),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SettingHelpButton(topic: 'barcode'),
                            _isGenerating
                                ? const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                )
                                : IconButton(
                                  icon: const Icon(
                                    Icons.auto_fix_high,
                                    size: 18,
                                  ),
                                  tooltip: t.tr('generateBarcode'),
                                  onPressed:
                                      _saving || _saveUnconfirmed
                                          ? null
                                          : _generateBarcode,
                                ),
                          ],
                        ),
                      ),
                    ),
                    if (_barcodeCtrl.text.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: OutlinedButton.icon(
                          onPressed:
                              _saving || _saveUnconfirmed
                                  ? null
                                  : () async {
                                    final tmp = ProductEntity(
                                      id: widget.productId ?? 0,
                                      name:
                                          _nameCtrl.text.trim().isNotEmpty
                                              ? _nameCtrl.text.trim()
                                              : '—',
                                      sku: _skuCtrl.text.trim(),
                                      barcode: _barcodeCtrl.text.trim(),
                                      costPrice:
                                          double.tryParse(
                                            _costPriceCtrl.text,
                                          ) ??
                                          0,
                                      sellPrice:
                                          double.tryParse(
                                            _sellPriceCtrl.text,
                                          ) ??
                                          0,
                                      stockQty:
                                          double.tryParse(_stockCtrl.text) ?? 0,
                                      lowStockThreshold:
                                          double.tryParse(_lowStockCtrl.text) ??
                                          5,
                                      currencyCode: '',
                                      categoryId: _categoryId,
                                      imagePath: _imagePath,
                                      pricingMethod:
                                          _soldByWeight ? 'weight' : 'fixed',
                                      unit: _soldByWeight ? _unit : null,
                                    );
                                    await showLabelPrintDialog(
                                      context,
                                      ref,
                                      tmp,
                                    );
                                  },
                          icon: const Icon(Icons.label_outline, size: 16),
                          label: Text(t.tr('printLabels')),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            enabled: !_saving && !_saveUnconfirmed,
                            controller: _costPriceCtrl,
                            decoration: InputDecoration(
                              labelText: t.tr('costPrice'),
                              suffixIcon: const SettingHelpButton(
                                topic: 'cost',
                              ),
                            ),
                            keyboardType: TextInputType.number,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            enabled: !_saving && !_saveUnconfirmed,
                            controller: _sellPriceCtrl,
                            decoration: InputDecoration(
                              labelText:
                                  _soldByWeight
                                      ? t
                                          .tr('pricePerUnit')
                                          .replaceAll('{unit}', _unit)
                                      : t.tr('sellPrice'),
                              suffixIcon: const SettingHelpButton(
                                topic: 'price',
                              ),
                            ),
                            keyboardType: TextInputType.number,
                            validator:
                                (v) =>
                                    v == null || v.isEmpty ? 'Required' : null,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(t.tr('soldByWeight')),
                      subtitle: Text(t.tr('soldByWeightDesc')),
                      value: _soldByWeight,
                      onChanged:
                          _saving || _saveUnconfirmed
                              ? null
                              : (v) => setState(() {
                                _soldByWeight = v;
                              }),
                    ),
                    if (_soldByWeight) ...[
                      const SizedBox(height: 4),
                      DropdownButtonFormField<String>(
                        initialValue: _unit,
                        decoration: InputDecoration(labelText: t.tr('unit')),
                        items: [
                          DropdownMenuItem(
                            value: 'kg',
                            child: Text(t.tr('unitKg')),
                          ),
                          DropdownMenuItem(
                            value: 'g',
                            child: Text(t.tr('unitG')),
                          ),
                          DropdownMenuItem(
                            value: 'lb',
                            child: Text(t.tr('unitLb')),
                          ),
                        ],
                        onChanged:
                            _saving || _saveUnconfirmed
                                ? null
                                : (v) => setState(() => _unit = v ?? 'kg'),
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextFormField(
                      enabled: !_saving && !_saveUnconfirmed,
                      controller: _discountPriceCtrl,
                      decoration: InputDecoration(
                        labelText: t.tr('discountPrice'),
                        hintText: t.tr('optional'),
                      ),
                      keyboardType: TextInputType.number,
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            enabled: !_saving && !_saveUnconfirmed,
                            controller: _stockCtrl,
                            readOnly: _isEdit,
                            decoration: InputDecoration(
                              labelText: t.tr('stock'),
                              helperText:
                                  _isEdit ? t.tr('invEditViaCount') : null,
                            ),
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            enabled: !_saving && !_saveUnconfirmed,
                            controller: _lowStockCtrl,
                            decoration: InputDecoration(
                              labelText: t.tr('lowStockThreshold'),
                              suffixIcon: const SettingHelpButton(
                                topic: 'stock',
                              ),
                            ),
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      enabled: !_saving && !_saveUnconfirmed,
                      controller: _descriptionCtrl,
                      decoration: InputDecoration(
                        labelText: t.tr('description'),
                        hintText: t.tr('optional'),
                      ),
                      maxLines: 3,
                    ),
                    const SizedBox(height: 12),
                    categories.when(
                      data:
                          (list) => DropdownButtonFormField<int?>(
                            initialValue: _categoryId,
                            decoration: InputDecoration(
                              labelText: t.tr('category'),
                            ),
                            items: [
                              DropdownMenuItem(
                                value: null,
                                child: Text(t.tr('none')),
                              ),
                              ...list.map(
                                (c) => DropdownMenuItem(
                                  value: c.id,
                                  child: Text(c.name),
                                ),
                              ),
                            ],
                            onChanged:
                                _saving || _saveUnconfirmed
                                    ? null
                                    : (v) => setState(() => _categoryId = v),
                          ),
                      loading: () => const SizedBox.shrink(),
                      error: (_, __) => const SizedBox.shrink(),
                    ),
                    const SizedBox(height: 12),
                    brands.when(
                      data:
                          (list) => DropdownButtonFormField<int?>(
                            initialValue: _brandId,
                            decoration: InputDecoration(
                              labelText: t.tr('brand'),
                            ),
                            items: [
                              DropdownMenuItem(
                                value: null,
                                child: Text(t.tr('none')),
                              ),
                              ...list.map(
                                (b) => DropdownMenuItem(
                                  value: b.id,
                                  child: Text(b.name),
                                ),
                              ),
                            ],
                            onChanged:
                                _saving || _saveUnconfirmed
                                    ? null
                                    : (v) => setState(() => _brandId = v),
                          ),
                      loading: () => const SizedBox.shrink(),
                      error: (_, __) => const SizedBox.shrink(),
                    ),
                    const SizedBox(height: 24),
                    if (_saveUnconfirmed) ...[
                      Text(
                        t.tr('productSaveUnconfirmed'),
                        key: const Key('product-save-unconfirmed'),
                      ),
                      TextButton(
                        key: const Key('product-save-review-close'),
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(t.tr('close')),
                      ),
                    ],
                    if (_saving) const LinearProgressIndicator(),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: FilledButton(
                        onPressed: _saving || _saveUnconfirmed ? null : _save,
                        child: Text(_isEdit ? t.tr('save') : t.tr('save')),
                      ),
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
