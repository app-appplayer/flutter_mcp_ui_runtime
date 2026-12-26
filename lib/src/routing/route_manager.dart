import 'package:flutter/material.dart';
import 'route_value.dart';
import '../host/failure_reporter.dart';
import '../models/ui_definition.dart';
import '../runtime/runtime_engine.dart';
import 'page_state_scope.dart';
import 'transition_route.dart';

/// Manages application routing based on MCP UI DSL spec
class RouteManager {
  final ApplicationDefinition appDefinition;
  final Map<String, PageDefinition> _loadedPages = {};
  final Function(String uri) pageLoader;
  final RuntimeEngine runtimeEngine;

  /// Page stack for tracking push/pop navigation and page pause/resume
  final List<String> _pageStack = [];

  RouteManager({
    required this.appDefinition,
    required this.pageLoader,
    required this.runtimeEngine,
    this.launchRoute,
  });

  /// Route requested by whatever opened this runtime — a scan entry, a deep
  /// link, an app-to-app open.
  ///
  /// It overrides the document's own `initialRoute`, and only when the
  /// document actually declares it: an entry that names a route the app no
  /// longer has MUST NOT be honoured silently, because a stale binding would
  /// then look exactly like a working one. [launchRouteMissing] reports that
  /// case so the host can disclose it.
  final String? launchRoute;

  /// Generate Flutter routes from application definition
  Map<String, WidgetBuilder> generateRoutes(BuildContext context) {
    final routes = <String, WidgetBuilder>{};

    for (final entry in appDefinition.routes.entries) {
      routes[entry.key] = _pageBuilder(entry.value, entry.key);
    }

    return routes;
  }

  /// The transition the next route is pushed with, in place of the one it
  /// declares. Taken by the route it is meant for: a navigator asks for the
  /// route within the push itself.
  RouteTransition? _nextTransition;

  /// Runs [push] with the `transition` its action declares (16 §16.3); null
  /// leaves the route its own.
  R withTransition<R>(RouteTransition? transition, R Function() push) {
    _nextTransition = transition;
    try {
      return push();
    } finally {
      _nextTransition = null;
    }
  }

  /// The route [settings] names: one the application declares, or one that
  /// fills in a declared pattern (`/users/42` for `/users/:id`).
  ///
  /// Returns null for a name that matches no declared pattern, which leaves
  /// Flutter's own unknown-route handling in charge rather than inventing a
  /// destination.
  Route<dynamic>? onGenerateRoute(RouteSettings settings) {
    final name = settings.name;
    if (name == null) return null;

    final dynamic value;
    final String path;
    if (appDefinition.routes.containsKey(name)) {
      value = appDefinition.routes[name];
      path = name;
    } else {
      try {
        final info = parseRoute(name);
        value = info.pageUri;
        path = info.route;
      } on ArgumentError {
        return null;
      }
    }

    final builder = _pageBuilder(value, path);
    final transition = _nextTransition ?? RouteTransition.ofRoute(value);
    return transition == null
        ? MaterialPageRoute<dynamic>(settings: settings, builder: builder)
        : TransitionPageRoute<dynamic>(
            settings: settings, builder: builder, transition: transition);
  }

  WidgetBuilder _pageBuilder(dynamic pageUri, String routePath) {
    return (context) => FutureBuilder<PageDefinition>(
          future: _loadPage(pageUri, routePath: routePath),
          builder: (context, snapshot) {
            if (snapshot.hasData) {
              return _buildPageWidget(snapshot.data!, routePath);
            } else if (snapshot.hasError) {
              return _buildErrorPage();
            } else {
              return _buildLoadingPage();
            }
          },
        );
  }

  /// Get initial route — the launch route when one was requested and the
  /// document declares it, the document's own initial route otherwise.
  String get initialRoute {
    final requested = launchRoute;
    if (requested != null && appDefinition.routes.containsKey(requested)) {
      return requested;
    }
    return appDefinition.initialRoute;
  }

  /// True when a launch route was requested but this document has no such
  /// route. The host discloses it rather than pretending the request landed.
  bool get launchRouteMissing {
    final requested = launchRoute;
    return requested != null && !appDefinition.routes.containsKey(requested);
  }

  /// Navigate to a route with parameters
  ///
  /// The covered page's `onPause` and the outgoing page's teardown both belong
  /// to the page widget: it subscribes to the navigator through `RouteAware`
  /// (`MCPPageWidget.didPushNext` / `didPopNext`) and tears down in `dispose`.
  /// This method only moves the Navigator and keeps the stack it needs for
  /// [popToRoot].
  ///
  /// It used to fire `onPause` here as well. That fired the hook twice for
  /// every page after the first — the same double-fire already recorded for
  /// the replace branch — and never at all for the first, because the launch
  /// route is not pushed and so was never on this stack. One owner, and it is
  /// the widget that can see the route change.
  Future<T?> navigateTo<T>(
    BuildContext context,
    String route, {
    Map<String, dynamic>? params,
    bool replace = false,
  }) async {
    final routeWithParams = _buildRouteWithParams(route, params);

    if (replace) {
      if (_pageStack.isNotEmpty) _pageStack.removeLast();
      _pageStack.add(routeWithParams);
      return Navigator.pushReplacementNamed<T, T>(
        context,
        routeWithParams,
        arguments: params,
      );
    } else {
      _pageStack.add(routeWithParams);
      return Navigator.pushNamed<T>(
        context,
        routeWithParams,
        arguments: params,
      );
    }
  }

  /// Navigate back
  ///
  /// The outgoing page tears itself down from its widget's `dispose`, and the
  /// page underneath resumes through `MCPPageWidget.didPopNext` — the same
  /// single owner as the pause on the way in. This only pops.
  void navigateBack<T>(BuildContext context, [T? result]) {
    if (_pageStack.isNotEmpty) {
      _pageStack.removeLast();
    }

    Navigator.pop(context, result);
  }

  /// Pop to root
  void popToRoot(BuildContext context) {
    // Clear page stack except first
    if (_pageStack.length > 1) {
      _pageStack.removeRange(1, _pageStack.length);
    }
    Navigator.popUntil(context, (route) => route.isFirst);
  }

  /// Load a page definition for any `RouteValue`.
  ///
  /// A plain resource URI goes through the host's [pageLoader] as before.
  /// Every other form — inline page, transition wrapper, qualified `$ref` to
  /// another origin, or a binding — is normalised locally by
  /// [routeValueToPageJson]; the origin-carrying forms become a page whose
  /// content is a single `view`, so route-level and widget-level composition
  /// share one implementation.
  Future<PageDefinition> _loadPage(dynamic routeValue,
      {String routePath = ''}) async {
    final cacheKey = routeValueCacheKey(routePath, routeValue);
    if (_loadedPages.containsKey(cacheKey)) {
      return _loadedPages[cacheKey]!;
    }

    try {
      final local = routeValueToPageJson(routeValue);
      final pageJson = local ?? await pageLoader(routeValue as String);
      final uiDef = UIDefinition.fromJson(pageJson as Map<String, dynamic>);
      final pageDef = PageDefinition.fromUIDefinition(uiDef);

      _loadedPages[cacheKey] = pageDef;
      return pageDef;
    } catch (e, stack) {
      // A page that does not load goes to the host's failure part, once per
      // route: the route builder asks again on every rebuild, and the host
      // hears of one failure, not of one per frame.
      if (_reportedLoadFailures.add(cacheKey)) {
        FailureReporter(() => runtimeEngine.capabilities).report(
          runtimeEngine.actionHandler.documentScope.page(route: routePath),
          'Failed to load page "$routePath": $e',
          action: 'page.load',
          error: e,
          stackTrace: stack,
        );
      }
      rethrow;
    }
  }

  /// Routes whose load failure the host has been told of.
  final Set<String> _reportedLoadFailures = <String>{};

  /// Build route with parameters
  String _buildRouteWithParams(String route, Map<String, dynamic>? params) {
    if (params == null || params.isEmpty) {
      return route;
    }

    // Replace route parameters like /user/:id with actual values
    var finalRoute = route;
    params.forEach((key, value) {
      finalRoute = finalRoute.replaceAll(':$key', value.toString());
    });

    return finalRoute;
  }

  /// Build loading page
  Widget _buildLoadingPage() {
    return const Scaffold(
      body: Center(
        child: CircularProgressIndicator(),
      ),
    );
  }

  /// The page of a route that did not load: an empty page surface. What the
  /// runtime could not do is not drawn (spec 12 §12.11); [_loadPage] hands
  /// the failure to the host, which decides what the person sees.
  Widget _buildErrorPage() {
    return const Scaffold(body: SizedBox.shrink());
  }

  /// Build widget for a page
  Widget _buildPageWidget(PageDefinition pageDef, String routePath) {
    // Create a page-specific state scope
    return PageStateScope(
      pageDefinition: pageDef,
      routePath: routePath,
      runtimeEngine: runtimeEngine,
      child: Builder(
        builder: (context) {
          return MCPPageWidget(
            pageDefinition: pageDef,
            runtimeEngine: runtimeEngine,
            routePath: routePath,
          );
        },
      ),
    );
  }

  /// Parse route and extract parameters
  RouteInfo parseRoute(String route) {
    // Extract path and query parameters
    final uri = Uri.parse(route);
    final path = uri.path;
    final queryParams = uri.queryParameters;

    // Match against application routes
    for (final appRoute in appDefinition.routes.keys) {
      final regex = _createRouteRegex(appRoute);
      final match = regex.firstMatch(path);

      if (match != null) {
        final pathParams = <String, String>{};

        // Extract path parameters
        final paramNames = _extractParamNames(appRoute);
        for (var i = 0; i < paramNames.length; i++) {
          if (i + 1 <= match.groupCount) {
            pathParams[paramNames[i]] = match.group(i + 1)!;
          }
        }

        return RouteInfo(
          route: appRoute,
          pathParams: pathParams,
          queryParams: queryParams,
          pageUri: appDefinition.routes[appRoute],
        );
      }
    }

    throw ArgumentError('No matching route found for: $route');
  }

  /// Create regex for route matching
  RegExp _createRouteRegex(String route) {
    var pattern = route;

    // Replace :param with regex capture group
    pattern = pattern.replaceAllMapped(
      RegExp(r':(\w+)'),
      (match) => r'(\w+)',
    );

    return RegExp('^$pattern\$');
  }

  /// Extract parameter names from route
  List<String> _extractParamNames(String route) {
    final matches = RegExp(r':(\w+)').allMatches(route);
    return matches.map((m) => m.group(1)!).toList();
  }
}

/// Route information
class RouteInfo {
  final String route;
  final Map<String, String> pathParams;
  final Map<String, String> queryParams;

  /// The route's raw `RouteValue`. Typed `dynamic` because a
  /// route may be a resource URI string, an inline page, a transition wrapper,
  /// a qualified `{ $ref, from }` reference to another origin, or a binding.
  /// Casting this to `String` would throw on every composed route.
  final dynamic pageUri;

  RouteInfo({
    required this.route,
    required this.pathParams,
    required this.queryParams,
    required this.pageUri,
  });

  Map<String, dynamic> get allParams => {
        ...pathParams,
        ...queryParams,
      };
}
