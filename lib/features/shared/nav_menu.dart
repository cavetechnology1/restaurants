import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:flutter/material.dart';

/// The drawer's menu, as data: groups and items in display order. The ids and
/// groups follow docs/navigation-spec.json in the web project (the one menu
/// all Cave apps share); test/nav_menu_test.dart keeps them in step. Every
/// item has its own icon.
class NavMenuItem {
  const NavMenuItem(this.id, this.route, this.labelKey, this.icon);

  /// The id in the shared spec.
  final String id;
  final String route;
  final String labelKey;
  final IconData icon;
}

class NavMenuGroup {
  const NavMenuGroup(this.id, this.labelKey, this.items);

  final String id;
  final String labelKey;
  final List<NavMenuItem> items;
}

const posNavMenu = <NavMenuGroup>[
  NavMenuGroup('overview', 'navSectionOverview', [
    NavMenuItem('dashboard', Routes.dashboard, 'navDashboard', Icons.dashboard),
    if (PosProductBoundary.legacyShopsEnabled)
      NavMenuItem(
        'summary',
        Routes.dailySummary,
        'navSummary',
        Icons.summarize_outlined,
      ),
  ]),
  NavMenuGroup('sales', 'navSectionSales', [
    NavMenuItem('pos', Routes.pos, 'navPos', Icons.point_of_sale),
    NavMenuItem('orders', Routes.orderHistory, 'navOrders', Icons.receipt_long),
    NavMenuItem('tables', Routes.tables, 'navTables', Icons.table_restaurant),
    NavMenuItem(
      'kitchen',
      Routes.kitchen,
      'navKitchen',
      Icons.soup_kitchen_outlined,
    ),
  ]),
  NavMenuGroup('catalog', 'navSectionCatalog', [
    NavMenuItem(
      'ingredients',
      Routes.ingredients,
      'navIngredients',
      Icons.eco_outlined,
    ),
    NavMenuItem('products', Routes.products, 'navProducts', Icons.inventory_2),
    NavMenuItem(
      'categories',
      Routes.categories,
      'navCategories',
      Icons.category,
    ),
    NavMenuItem('brands', Routes.brands, 'navBrands', Icons.branding_watermark),
  ]),
  NavMenuGroup('customers', 'navSectionCustomers', [
    NavMenuItem('customers', Routes.customers, 'navCustomers', Icons.people),
    NavMenuItem('dues', Routes.dues, 'navDues', Icons.money_off),
  ]),
  NavMenuGroup('stock', 'navSectionStock', [
    NavMenuItem('restock', Routes.restock, 'navRestock', Icons.inventory),
    NavMenuItem(
      'purchases',
      Routes.purchases,
      'navPurchases',
      Icons.local_shipping_outlined,
    ),
    NavMenuItem(
      'expiry',
      Routes.expiry,
      'navExpiry',
      Icons.event_busy_outlined,
    ),
  ]),
  NavMenuGroup('money', 'navSectionMoney', [
    NavMenuItem('analytics', Routes.analytics, 'navAnalytics', Icons.analytics),
    NavMenuItem('profit', Routes.profit, 'navProfit', Icons.trending_up),
    NavMenuItem(
      'expenses',
      Routes.expenses,
      'navExpenses',
      Icons.request_quote_outlined,
    ),
    NavMenuItem(
      'tax',
      Routes.accounting,
      'navAccounting',
      Icons.account_balance_outlined,
    ),
  ]),
  NavMenuGroup('shop', 'navSectionShop', [
    NavMenuItem('settings', Routes.settings, 'navSettings', Icons.settings),
    NavMenuItem('help', Routes.featuresGuide, 'navGuide', Icons.help_outline),
  ]),
];

/// The group id of the item that opens [route] (null for a route not in the menu).
String? navGroupOf(String route) {
  for (final g in posNavMenu) {
    for (final i in g.items) {
      if (i.route == route) return g.id;
    }
  }
  return null;
}
