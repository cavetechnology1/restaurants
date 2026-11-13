import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/auth/permissions.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'router.dart';

const workspaceRoutes = <String>{
  Routes.dashboard,
  Routes.products,
  Routes.customers,
  Routes.pos,
  Routes.orderHistory,
  Routes.dues,
  Routes.analytics,
  Routes.settings,
  Routes.categories,
  Routes.brands,
  Routes.featuresGuide,
  Routes.profit,
  Routes.accounting,
  Routes.expiry,
  Routes.expenses,
  Routes.purchases,
  Routes.dailySummary,
  Routes.restock,
  Routes.tables,
  Routes.kitchen,
  Routes.ingredients,
};

class WorkspaceScope extends InheritedWidget {
  const WorkspaceScope({
    super.key,
    required this.navigate,
    required super.child,
  });
  final void Function(RouteSettings) navigate;
  static WorkspaceScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WorkspaceScope>();
  @override
  bool updateShouldNotify(WorkspaceScope oldWidget) => false;
}

void navigateWorkspace(
  BuildContext context,
  String route, {
  Object? arguments,
}) {
  final workspace = WorkspaceScope.maybeOf(context);
  if (workspace != null && workspaceRoutes.contains(route)) {
    workspace.navigate(RouteSettings(name: route, arguments: arguments));
  } else {
    Navigator.of(context).pushReplacementNamed(route, arguments: arguments);
  }
}

/// Lazy page retention: one mounted page per visited destination, and one drawer.
/// Forms use ordinary push/pop on the nested navigator above the retained pages.
class DesktopWorkspace extends ConsumerStatefulWidget {
  const DesktopWorkspace({
    super.key,
    required this.initialSettings,
    this.pageBuilder,
  });
  final RouteSettings initialSettings;
  final Widget Function(RouteSettings)? pageBuilder;
  @override
  ConsumerState<DesktopWorkspace> createState() => _DesktopWorkspaceState();
}

class _DesktopWorkspaceState extends ConsumerState<DesktopWorkspace> {
  final _navigator = GlobalKey<NavigatorState>();
  final _revision = ValueNotifier<int>(0);
  final _pages = <String, Widget>{};
  late RouteSettings _selected = widget.initialSettings;
  String? _sessionId;
  Widget _buildPage(RouteSettings settings) =>
      (widget.pageBuilder ?? buildRoutePage)(settings);
  String get _pageKey =>
      _selected.arguments != null &&
              (_selected.name == Routes.pos ||
                  _selected.name == Routes.purchases)
          ? '${_selected.name}/context'
          : _selected.name!;
  @override
  void dispose() {
    _revision.dispose();
    super.dispose();
  }

  void _select(RouteSettings settings) {
    final role = ref.read(currentUserProvider)?.role;
    if (!roleCanReachRoute(role, settings.name!)) return;
    if (_navigator.currentState?.canPop() == true) {
      _navigator.currentState!.popUntil((route) => route.isFirst);
    }
    setState(() {
      _selected = settings;
      // A deep-linked settings page or table is an explicit update. Routine
      // drawer navigation reuses its existing widget and local state.
      if (!_pages.containsKey(_pageKey) || settings.arguments != null) {
        _pages[_pageKey] =
            settings.arguments == null
                ? _buildPage(settings)
                : KeyedSubtree(key: UniqueKey(), child: _buildPage(settings));
      }
    });
    _revision.value++;
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final sessionId = user == null ? null : '${user.id}:${user.role}';
    final sessionChanged = _sessionId != sessionId;
    if (sessionChanged) {
      _pages.clear();
      _sessionId = sessionId;
      if (user != null && !roleCanReachRoute(user.role, _selected.name!)) {
        _selected = RouteSettings(name: Routes.landingFor(user.role));
      }
    }
    if (user == null) {
      return buildRoutePage(const RouteSettings(name: Routes.login));
    }
    _pages.putIfAbsent(_pageKey, () => _buildPage(_selected));
    if (sessionChanged) {
      _revision.value++;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _navigator.currentState?.canPop() == true) {
          _navigator.currentState!.popUntil((route) => route.isFirst);
        }
      });
    }
    return WorkspaceScope(
      navigate: _select,
      child: AppShell(
        primary: true,
        currentRoute: _selected.name!,
        body: WorkspaceNavigator(
          key: _navigator,
          onSelect: _select,
          onGenerateRoute:
              (settings) =>
                  settings.name == '/workspace-content'
                      ? MaterialPageRoute(
                        settings: settings,
                        builder:
                            (_) => ValueListenableBuilder<int>(
                              valueListenable: _revision,
                              builder: (context, value, child) {
                                final keys = _pages.keys.toList();
                                return IndexedStack(
                                  index: keys.indexOf(_pageKey),
                                  children: [
                                    for (final key in keys)
                                      TickerMode(
                                        key: ValueKey('$key:$_sessionId'),
                                        enabled: key == _pageKey,
                                        child: _pages[key]!,
                                      ),
                                  ],
                                );
                              },
                            ),
                      )
                      : MaterialPageRoute(
                        settings: settings,
                        builder: (_) => _buildPage(settings),
                      ),
        ),
      ),
    );
  }
}

class WorkspaceNavigator extends Navigator {
  const WorkspaceNavigator({
    super.key,
    required this.onSelect,
    required super.onGenerateRoute,
  }) : super(
         initialRoute: '/workspace-content',
         onGenerateInitialRoutes: _workspaceInitialRoutes,
       );
  final void Function(RouteSettings) onSelect;
  @override
  NavigatorState createState() => _WorkspaceNavigatorState();
}

class _WorkspaceNavigatorState extends NavigatorState {
  bool _select(String route, Object? arguments) {
    if (!workspaceRoutes.contains(route)) return false;
    (widget as WorkspaceNavigator).onSelect(
      RouteSettings(name: route, arguments: arguments),
    );
    return true;
  }

  @override
  Future<T?> pushReplacementNamed<T extends Object?, TO extends Object?>(
    String routeName, {
    TO? result,
    Object? arguments,
  }) {
    if (_select(routeName, arguments)) return Future<T?>.value();
    if (routeName == Routes.login) {
      return Navigator.of(
        context,
        rootNavigator: true,
      ).pushReplacementNamed<T, TO>(
        routeName,
        result: result,
        arguments: arguments,
      );
    }
    return super.pushReplacementNamed<T, TO>(
      routeName,
      result: result,
      arguments: arguments,
    );
  }

  @override
  Future<T?> pushNamed<T extends Object?>(
    String routeName, {
    Object? arguments,
  }) {
    if (_select(routeName, arguments)) return Future<T?>.value();
    return super
        .pushNamed<dynamic>(routeName, arguments: arguments)
        .then((result) => result as T?);
  }

  @override
  Future<T?> pushNamedAndRemoveUntil<T extends Object?>(
    String newRouteName,
    RoutePredicate predicate, {
    Object? arguments,
  }) {
    if (newRouteName == Routes.login) {
      return Navigator.of(
        context,
        rootNavigator: true,
      ).pushNamedAndRemoveUntil<T>(
        newRouteName,
        predicate,
        arguments: arguments,
      );
    }
    return super.pushNamedAndRemoveUntil<T>(
      newRouteName,
      predicate,
      arguments: arguments,
    );
  }
}

List<Route<dynamic>> _workspaceInitialRoutes(
  NavigatorState navigator,
  String initialRoute,
) => [navigator.widget.onGenerateRoute!(RouteSettings(name: initialRoute))!];
