import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/features/shared/table_pager.dart';
import 'package:cave_restaurants/features/shared/table_scroll_view.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/auth/permissions.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/core/utils/search_text.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class CustomersScreen extends ConsumerStatefulWidget {
  const CustomersScreen({super.key});

  @override
  ConsumerState<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends ConsumerState<CustomersScreen> {
  String _search = '';
  int _page = 0;
  int _size = tablePageSizes.first;

  @override
  Widget build(BuildContext context) {
    final customersAsync = ref.watch(customerListProvider);
    final t = AppLocalizations.of(context);
    final canManage = roleCan(
      ref.watch(currentUserProvider)?.role,
      Permission.manageCustomers,
    );

    return AppShell(
      currentRoute: Routes.customers,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isCompact = constraints.maxWidth < 800;

                final addButton = FilledButton.icon(
                  onPressed: () async {
                    await Navigator.of(context).pushNamed(Routes.customerForm);
                    ref.invalidate(localCustomerDataProvider);
                  },
                  icon: const Icon(Icons.person_add),
                  label: Text(t.tr('addCustomer')),
                );

                if (isCompact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              t.tr('customers'),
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
                          hintText: t.tr('searchCustomers'),
                          prefixIcon: const Icon(Icons.search),
                        ),
                        onChanged:
                            (v) => setState(() {
                              _search = v.toLowerCase();
                              _page = 0;
                            }),
                      ),
                    ],
                  );
                }

                return Row(
                  children: [
                    Text(
                      t.tr('customers'),
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const Spacer(),
                    SizedBox(
                      width: 280,
                      child: TextField(
                        decoration: InputDecoration(
                          hintText: t.tr('searchCustomers'),
                          prefixIcon: const Icon(Icons.search),
                        ),
                        onChanged:
                            (v) => setState(() {
                              _search = v.toLowerCase();
                              _page = 0;
                            }),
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
          Expanded(
            child: customersAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => CaveEmptyState(icon: Icons.error_outline, title: '${t.tr('error')}: $e'),
              data: (customers) {
                final filtered =
                    _search.isEmpty
                        ? customers
                        : customers
                            .where(
                              (c) => matchesSearch(_search, [c.name, c.phone]),
                            )
                            .toList();

                if (filtered.isEmpty) {
                  return CaveEmptyState(icon: Icons.inbox_outlined, title: t.tr('noCustomers'));
                }

                final page = pageOf(filtered, _page, _size);
                return Column(
                  children: [
                    Expanded(
                      child: TableScrollView(
                        child: DataTable(
                          columns: [
                            const DataColumn(label: Text('#')),
                            DataColumn(label: Text(t.tr('name'))),
                            DataColumn(label: Text(t.tr('phone'))),
                            DataColumn(label: Text(t.tr('email'))),
                            DataColumn(
                              label: Text(t.tr('creditLimit')),
                              numeric: true,
                            ),
                            DataColumn(label: Text(t.tr('actions'))),
                          ],
                          rows: List.generate(page.rows.length, (i) {
                            final c = page.rows[i];
                            return DataRow(
                              cells: [
                                DataCell(Text('${page.page * _size + i + 1}')),
                                DataCell(Text(c.name)),
                                DataCell(LtrText(c.phone ?? '–')),
                                DataCell(LtrText(c.email ?? '–')),
                                DataCell(
                                  Text(
                                    (c.creditLimit == null
                                            ? null
                                            : ref.watch(moneyFormatterProvider)(
                                              c.creditLimit!,
                                            )) ??
                                        '–',
                                  ),
                                ),
                                DataCell(
                                  canManage
                                      ? Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          IconButton(
                                            icon: const Icon(
                                              Icons.edit,
                                              size: 18,
                                            ),
                                            onPressed: () async {
                                              await Navigator.of(
                                                context,
                                              ).pushNamed(
                                                Routes.customerForm,
                                                arguments: c.id,
                                              );
                                              ref.invalidate(
                                                localCustomerDataProvider,
                                              );
                                            },
                                          ),
                                          IconButton(
                                            icon: const Icon(
                                              Icons.delete,
                                              size: 18,
                                            ),
                                            onPressed: () async {
                                              await ref
                                                  .read(customerServiceProvider)
                                                  .delete(c.id);
                                              ref.invalidate(
                                                localCustomerDataProvider,
                                              );
                                            },
                                          ),
                                        ],
                                      )
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            );
                          }),
                        ),
                      ),
                    ),
                    TablePager(
                      count: filtered.length,
                      page: page.page,
                      size: _size,
                      onPage: (p) => setState(() => _page = p),
                      onSize:
                          (n) => setState(() {
                            _size = n;
                            _page = 0;
                          }),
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
