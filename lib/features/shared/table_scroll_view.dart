import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Scroll container for wide tables (orders, customers, products, dues).
/// Both scrollbars are always visible and pinned to the edges of the
/// visible area - the horizontal one used to sit below the table's last
/// row, off-screen, so on a small window the right-hand columns were
/// effectively unreachable with a normal mouse. Also scrolls by dragging
/// with the mouse, and by Shift + mouse wheel.
class TableScrollView extends StatefulWidget {
  const TableScrollView({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(24),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  State<TableScrollView> createState() => _TableScrollViewState();
}

class _TableScrollViewState extends State<TableScrollView> {
  final _vertical = ScrollController();
  final _horizontal = ScrollController();

  @override
  void dispose() {
    _vertical.dispose();
    _horizontal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: {
          PointerDeviceKind.mouse,
          PointerDeviceKind.touch,
          PointerDeviceKind.trackpad,
          PointerDeviceKind.stylus,
        },
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final padding = widget.padding.resolve(Directionality.of(context));
          return Scrollbar(
            controller: _vertical,
            thumbVisibility: true,
            child: Scrollbar(
              controller: _horizontal,
              thumbVisibility: true,
              // The horizontal view is nested one level inside the
              // vertical one; listening at depth 1 lets this bar sit at
              // the bottom of the visible area instead of the content.
              notificationPredicate: (n) => n.depth == 1,
              child: SingleChildScrollView(
                controller: _vertical,
                child: SingleChildScrollView(
                  controller: _horizontal,
                  scrollDirection: Axis.horizontal,
                  padding: padding,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: constraints.maxWidth - padding.horizontal,
                    ),
                    child: widget.child,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
