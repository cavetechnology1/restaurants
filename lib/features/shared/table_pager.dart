import 'package:flutter/material.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';

/// Page sizes for long tables (the same as the web console).
const tablePageSizes = [25, 50, 100];

/// The rows of page [page] (0-based) of [rows], [size] at a time; a page
/// past the end shows the last one.
({List<T> rows, int page, int pages}) pageOf<T>(
  List<T> rows,
  int page,
  int size,
) {
  final pages = rows.isEmpty ? 1 : (rows.length / size).ceil();
  final p = page.clamp(0, pages - 1);
  final start = p * size;
  final end = (start + size).clamp(0, rows.length);
  return (rows: rows.sublist(start.clamp(0, rows.length), end), page: p, pages: pages);
}

/// Under a long table: "26-50 of 120", rows per page, previous / next.
/// Hidden when everything fits on one page.
class TablePager extends StatelessWidget {
  const TablePager({
    super.key,
    required this.count,
    required this.page,
    required this.size,
    required this.onPage,
    required this.onSize,
  });

  final int count;
  final int page;
  final int size;
  final ValueChanged<int> onPage;
  final ValueChanged<int> onSize;

  @override
  Widget build(BuildContext context) {
    if (count <= tablePageSizes.first) return const SizedBox.shrink();
    final t = AppLocalizations.of(context);
    final pages = (count / size).ceil();
    final from = page * size + 1;
    final to = ((page + 1) * size).clamp(0, count);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Text(t.tr('rowsPerPage'), style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(width: 8),
          DropdownButton<int>(
            value: size,
            underline: const SizedBox.shrink(),
            items: [
              for (final s in tablePageSizes)
                DropdownMenuItem(value: s, child: Text('$s')),
            ],
            onChanged: (v) => v == null ? null : onSize(v),
          ),
          const SizedBox(width: 16),
          Text(
            t.tr('rowsOf')
                .replaceAll('{from}', '$from')
                .replaceAll('{to}', '$to')
                .replaceAll('{count}', '$count'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          IconButton(
            tooltip: t.tr('previousPage'),
            icon: const Icon(Icons.chevron_left),
            onPressed: page > 0 ? () => onPage(page - 1) : null,
          ),
          IconButton(
            tooltip: t.tr('nextPage'),
            icon: const Icon(Icons.chevron_right),
            onPressed: page < pages - 1 ? () => onPage(page + 1) : null,
          ),
        ],
      ),
    );
  }
}
