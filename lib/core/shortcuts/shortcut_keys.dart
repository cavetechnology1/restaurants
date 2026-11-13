import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Defines the global keyboard shortcuts for the POS app.
/// F1  → Dashboard
/// F2  → New Order (POS)
/// F3  → Products
/// F4  → Customers
/// F5  → Order History
/// F6  → Categories
/// F7  → Analytics
/// F8  → Checkout (only on POS screen)
/// F9  → Dues
/// F10 → Settings
/// F11 → Toggle Full Screen
/// F12 → Keyboard Shortcuts Help
class PosShortcutKeys {
  PosShortcutKeys._();

  static const dashboard = SingleActivator(LogicalKeyboardKey.f1);
  static const newOrder = SingleActivator(LogicalKeyboardKey.f2);
  static const products = SingleActivator(LogicalKeyboardKey.f3);
  static const customers = SingleActivator(LogicalKeyboardKey.f4);
  static const orderHistory = SingleActivator(LogicalKeyboardKey.f5);
  static const categories = SingleActivator(LogicalKeyboardKey.f6);
  static const analytics = SingleActivator(LogicalKeyboardKey.f7);
  static const checkout = SingleActivator(LogicalKeyboardKey.f8);
  static const dues = SingleActivator(LogicalKeyboardKey.f9);
  static const settings = SingleActivator(LogicalKeyboardKey.f10);
  static const fullscreen = SingleActivator(LogicalKeyboardKey.f11);
  static const shortcutsHelp = SingleActivator(LogicalKeyboardKey.f12);

  /// Returns the shortcut map label → key name for display.
  static List<(String, String)> shortcutDescriptions(
    String Function(String) tr,
  ) {
    return [
      ('F1', tr('navDashboard')),
      ('F2', tr('newOrder')),
      ('F3', tr('navProducts')),
      ('F4', tr('navCustomers')),
      ('F5', tr('navOrders')),
      ('F6', tr('navCategories')),
      ('F7', tr('navAnalytics')),
      ('F8', tr('checkout')),
      ('F9', tr('navDues')),
      ('F10', tr('navSettings')),
      ('F11', tr('toggleFullscreen')),
      ('F12', tr('keyboardShortcuts')),
    ];
  }
}

/// Shows a dialog listing all keyboard shortcuts.
void showShortcutsDialog(BuildContext context, String Function(String) tr) {
  showDialog(
    context: context,
    builder: (ctx) {
      final descriptions = PosShortcutKeys.shortcutDescriptions(tr);
      return AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.keyboard),
            const SizedBox(width: 8),
            Text(tr('keyboardShortcuts')),
          ],
        ),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children:
                descriptions.map((entry) {
                  final (key, action) = entry;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color:
                                Theme.of(
                                  ctx,
                                ).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: Theme.of(
                                ctx,
                              ).colorScheme.outline.withValues(alpha: 0.3),
                            ),
                          ),
                          child: Text(
                            key,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontFamily: 'monospace',
                              color: Theme.of(ctx).colorScheme.primary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(child: Text(action)),
                      ],
                    ),
                  );
                }).toList(),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('close')),
          ),
        ],
      );
    },
  );
}
