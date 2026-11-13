import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/core/utils/search_text.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class BrandsScreen extends ConsumerStatefulWidget {
  const BrandsScreen({super.key});

  @override
  ConsumerState<BrandsScreen> createState() => _BrandsScreenState();
}

class _BrandsScreenState extends ConsumerState<BrandsScreen> {
  String _search = '';

  void _showAddEditDialog({BrandEntity? brand}) {
    final nameCtrl = TextEditingController(text: brand?.name ?? '');
    final imageUrlCtrl = TextEditingController(text: brand?.imageUrl ?? '');
    final displayOrderCtrl = TextEditingController(
      text: '${brand?.displayOrder ?? 0}',
    );
    var isActive = brand?.isActive ?? true;
    final t = AppLocalizations.of(context);
    final isEdit = brand != null;

    showDialog(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setDialogState) => AlertDialog(
                  title: Text(isEdit ? t.tr('editBrand') : t.tr('addBrand')),
                  content: SizedBox(
                    width: 360,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextField(
                          controller: nameCtrl,
                          autofocus: true,
                          decoration: InputDecoration(
                            labelText: t.tr('brandName'),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: imageUrlCtrl,
                          decoration: InputDecoration(
                            labelText: t.tr('imageUrl'),
                            hintText: 'https://...',
                            prefixIcon: const Icon(
                              Icons.image_outlined,
                              size: 18,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: displayOrderCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: t.tr('displayOrder'),
                            prefixIcon: const Icon(Icons.sort, size: 18),
                          ),
                        ),
                        const SizedBox(height: 4),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(t.tr('active')),
                          value: isActive,
                          onChanged: (v) =>
                              setDialogState(() => isActive = v),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(t.tr('cancel')),
                    ),
                    FilledButton(
                      onPressed: () => _submitBrand(
                        ctx,
                        nameCtrl,
                        imageUrlCtrl,
                        displayOrderCtrl,
                        isActive,
                        brand,
                      ),
                      child: Text(t.tr('save')),
                    ),
                  ],
                ),
          ),
    );
  }

  Future<void> _submitBrand(
    BuildContext ctx,
    TextEditingController ctrl,
    TextEditingController imageUrlCtrl,
    TextEditingController displayOrderCtrl,
    bool isActive,
    BrandEntity? existing,
  ) async {
    final name = ctrl.text.trim();
    if (name.isEmpty) return;
    final imageUrl = imageUrlCtrl.text.trim();
    final displayOrder = int.tryParse(displayOrderCtrl.text.trim()) ?? 0;
    final nav = Navigator.of(ctx);
    final svc = ref.read(productServiceProvider);
    final int brandId;
    if (existing != null) {
      await svc.updateBrand(
        existing.id,
        name,
        imageUrl: imageUrl.isEmpty ? null : imageUrl,
        displayOrder: displayOrder,
        isActive: isActive,
      );
      brandId = existing.id;
    } else {
      brandId = await svc.createBrand(
        name,
        imageUrl: imageUrl.isEmpty ? null : imageUrl,
        displayOrder: displayOrder,
        isActive: isActive,
      );
    }
    unawaited(ref.read(cloudSyncServiceProvider).pushBrandToCloud(brandId));
    ref.invalidate(brandListProvider);
    if (mounted) nav.pop();
  }

  Future<void> _deleteBrand(BrandEntity brand) async {
    final t = AppLocalizations.of(context);
    final count = await ref
        .read(productServiceProvider)
        .productCountForBrand(brand.id);
    if (!mounted) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('delete')),
            content: Text(
              count > 0
                  ? '${t.tr('deleteBrandWarning')} ($count ${t.tr('products').toLowerCase()})'
                  : '${t.tr('deleteBrandConfirm')} "${brand.name}"?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(ctx).colorScheme.error,
                ),
                child: Text(t.tr('delete')),
              ),
            ],
          ),
    );
    if (confirm != true) return;

    await ref.read(productServiceProvider).deleteBrand(brand.id);
    ref.invalidate(brandListProvider);
    ref.invalidate(productListProvider);
  }

  @override
  Widget build(BuildContext context) {
    final brandsAsync = ref.watch(brandListProvider);
    final t = AppLocalizations.of(context);

    return AppShell(
      currentRoute: Routes.brands,
      body: Column(
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isCompact = constraints.maxWidth < 780;

                final addButton = FilledButton.icon(
                  onPressed: () => _showAddEditDialog(),
                  icon: const Icon(Icons.add),
                  label: Text(t.tr('addBrand')),
                );

                if (isCompact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              t.tr('brands'),
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.bold),
                            ),
                          ),
                          addButton,
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        decoration: InputDecoration(
                          hintText: t.tr('searchBrands'),
                          prefixIcon: const Icon(Icons.search),
                        ),
                        onChanged:
                            (v) => setState(() => _search = v.toLowerCase()),
                      ),
                    ],
                  );
                }

                return Row(
                  children: [
                    Expanded(
                      child: Text(
                        t.tr('brands'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(width: 16),
                    SizedBox(
                      width: 240,
                      child: TextField(
                        decoration: InputDecoration(
                          hintText: t.tr('searchBrands'),
                          prefixIcon: const Icon(Icons.search),
                        ),
                        onChanged:
                            (v) => setState(() => _search = v.toLowerCase()),
                      ),
                    ),
                    const SizedBox(width: 12),
                    addButton,
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 12),

          // Brand list
          Expanded(
            child: brandsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => CaveEmptyState(icon: Icons.error_outline, title: '${t.tr('error')}: $e'),
              data: (brands) {
                final filtered =
                    _search.isEmpty
                        ? brands
                        : brands
                            .where(
                              (b) => matchesSearch(_search, [b.name]),
                            )
                            .toList();

                if (filtered.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.branding_watermark,
                          size: 64,
                          color: Colors.grey.shade300,
                        ),
                        const SizedBox(height: 12),
                        Text(t.tr('noBrands')),
                      ],
                    ),
                  );
                }

                return ListView.builder(
                  padding: const EdgeInsets.all(24),
                  itemCount: filtered.length,
                  itemBuilder: (_, i) {
                    final brand = filtered[i];
                    return Card(
                      child: Opacity(
                        opacity: brand.isActive ? 1.0 : 0.5,
                        child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor:
                              Theme.of(context).colorScheme.primaryContainer,
                          backgroundImage: brand.imageUrl != null &&
                                  brand.imageUrl!.isNotEmpty
                              ? NetworkImage(ApiRoute.image(brand.imageUrl!))
                              : null,
                          child: brand.imageUrl != null &&
                                  brand.imageUrl!.isNotEmpty
                              ? null
                              : Icon(
                                  Icons.branding_watermark,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onPrimaryContainer,
                                ),
                        ),
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(
                                brand.name,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                            if (!brand.isActive) ...[
                              const SizedBox(width: 8),
                              Chip(
                                label: Text(
                                  t.tr('inactive'),
                                  style: const TextStyle(fontSize: 10),
                                ),
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                              ),
                            ],
                          ],
                        ),
                        subtitle: FutureBuilder<int>(
                          future: ref
                              .read(productServiceProvider)
                              .productCountForBrand(brand.id),
                          builder: (_, snap) {
                            final count = snap.data ?? 0;
                            return Text(
                              '$count ${t.tr('products').toLowerCase()}',
                            );
                          },
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.edit, size: 20),
                              tooltip: t.tr('edit'),
                              onPressed:
                                  () => _showAddEditDialog(brand: brand),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete, size: 20),
                              tooltip: t.tr('delete'),
                              onPressed: () => _deleteBrand(brand),
                            ),
                          ],
                        ),
                      ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
