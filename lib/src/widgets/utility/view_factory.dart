import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../actions/dispatch_origin.dart';
import '../../renderer/render_context.dart';
import '../../models/ui_definition.dart' show LifecycleDefinition;
import '../../routing/page_activity_scope.dart';
import '../../runtime/lifecycle_runner.dart';
import '../../state/state_manager.dart';
import '../../theme/theme_manager.dart';
import '../../utils/mcp_logger.dart';
import '../widget_factory.dart';

/// Resolves a qualified `DefinitionSource` to a UI definition.
///
/// Registered by the host via `MCPUIRuntime.registerDefinitionResolver`. The
/// runtime never learns how a connection is opened or what a `from` origin
/// physically is — establishing outbound connections is a host capability
/// alone, and this seam is the only thing the runtime needs.
///
/// Returns the parsed definition, or throws to signal that the source could not
/// be resolved (unknown origin, dead connection, missing resource, malformed
/// document). Throwing — never returning null-as-success — is what keeps
/// the no-fallback rule enforceable: a runtime must fail rather than silently fall
/// back to its own origin.
typedef DefinitionResolver = Future<Map<String, dynamic>> Function(
  String ref,
  Map<String, dynamic> origin,
);

/// `view` — embeds a definition sourced from anywhere, including another MCP
/// origin.
///
/// The consumer side of composition: `dashboard` says how an app presents
/// itself *when embedded*; `view` is how an app *embeds*.
///
/// Four `source` forms are accepted:
///   * inline definition — a map that is the definition itself
///   * `"ui://…"` — resource on the current origin
///   * `{ "$ref": …, "from": { "connection": … } }` — another origin
///   * `"{{binding}}"` — a definition already held in state
///
/// Resolution failure is LOCAL: the view renders `fallback` and fires
/// `onError`, while siblings and the embedding page keep rendering.
class ViewFactory extends WidgetFactory {
  /// The deepest a `view` may sit inside other views (06 §6.11.4). A host
  /// setting; a source past it fails to its `fallback` rather than recursing.
  static int maxDepth = 8;

  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final rawSource = definition['source'];
    if (rawSource == null) {
      return const SizedBox.shrink();
    }

    // Bindings resolve first: `source` may be `"{{sensors.tempUi}}"`, and a
    // qualified ref's `from.connection` is normally a binding too, since an app
    // stores connection ids in state after opening them in `lifecycle.onInit`.
    final source = context.resolve<dynamic>(rawSource);
    final rawRoute = definition['route'];
    final route = rawRoute == null ? null : context.resolve<dynamic>(rawRoute);

    // Unkeyed around the keyed view: the key is for this position alone, and
    // siblings may embed the same source (two tiles of one device) — keyed
    // directly, they collided and the whole row failed to build.
    return KeyedSubtree(
        child: _ViewWidget(
      // Keyed by what it renders, so a rebuild that produces an equal source
      // keeps the same State — and its already-resolved definition. Without
      // this an embedded application whose route is a uri built a fresh nested
      // view each frame, each one resolving from scratch: the tile flickered
      // between content and spinner and then stayed on the spinner.
      // The route is part of what it renders: one application shown as its
      // dashboard and as one of its pages are two views.
      key: ValueKey<String>(
          route == null ? _sourceKey(source) : '${_sourceKey(source)}#$route'),
      source: source,
      route: route,
      props: _asMap(definition['props']),
      fallback: definition['fallback'],
      loading: definition['loading'],
      onError: actionOf(definition['onError'], context),
      themeEmbedderFirst: definition['theme'] == 'inherit',
      i18nEmbedderFirst: definition['i18n'] == 'inherit',
      context: context,
    ));
  }

  /// Stable identity for a source: equal sources give equal keys.
  static String _sourceKey(dynamic source) {
    if (source is String) return source;
    try {
      return jsonEncode(source);
    } catch (_) {
      return '$source';
    }
  }

  static Map<String, dynamic>? _asMap(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : null;
}

class _ViewWidget extends StatefulWidget {
  const _ViewWidget({
    super.key,
    required this.source,
    required this.route,
    required this.props,
    required this.fallback,
    required this.loading,
    required this.onError,
    required this.themeEmbedderFirst,
    required this.i18nEmbedderFirst,
    required this.context,
  });

  final dynamic source;

  /// `view.route`: the key in an application source's `routes` of the page
  /// shown as part of that application (§2.13.1). Null = what the source
  /// shows by itself.
  final dynamic route;
  final Map<String, dynamic>? props;
  final dynamic fallback;
  final dynamic loading;
  final Map<String, dynamic>? onError;

  /// `view.theme` / `view.i18n` = `"inherit"`: the embedder's values come
  /// first in this subtree (06 §6.11.5). The default, `"own"`, is false.
  final bool themeEmbedderFirst;
  final bool i18nEmbedderFirst;
  final RenderContext context;

  @override
  State<_ViewWidget> createState() => _ViewWidgetState();
}

class _ViewWidgetState extends State<_ViewWidget> {
  Map<String, dynamic>? _definition;

  /// The page `view.route` names, shown within [_definition] (an
  /// application); null without a route.
  Map<String, dynamic>? _page;
  Map<String, dynamic>? _origin;

  static final _log = MCPLogger('ViewFactory');

  /// The embedded definition's scope, held for the life of this mount.
  /// Cleared whenever the source changes, so a different origin never inherits
  /// the previous one's state.
  RenderContext? _scope;
  Object? _error;
  bool _resolving = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  /// Structural equality for a `DefinitionSource`.
  ///
  /// A source is plain JSON, so encoding it is both correct and cheap at the
  /// size these are; the alternative is a deep-equals helper that has to know
  /// every shape a source can take.
  // No `didUpdateWidget` re-resolve: the widget is keyed by the source
  // (`_sourceKey`), so a changed source remounts — fresh state, fresh scope,
  // one resolve. An in-place branch would be a second mechanism for the same
  // rule and could never run.

  /// This view's entry in the embedding path: origin and uri for a source
  /// that names a resource, empty for an inline one (06 §6.11.4).
  String _embedKey = '';

  Future<void> _resolve() async {
    final source = widget.source;

    final ref =
        source is Map ? source[r'$ref'] : (source is String ? source : null);
    if (ref is String) {
      final from = source is Map ? source['from'] : null;
      _embedKey = '${from == null ? '' : jsonEncode(from)}|$ref';
    }
    // Depth and cycles fail this view, never the page (06 §6.11.4).
    final path = widget.context.embedPath;
    if (path.length >= ViewFactory.maxDepth) {
      _fail(StateError('view: nested deeper than ${ViewFactory.maxDepth} '
          'levels — the source is not resolved'));
      return;
    }
    if (_embedKey.isNotEmpty && path.contains(_embedKey)) {
      _fail(StateError('view: $_embedKey embeds itself — the source is not '
          'resolved'));
      return;
    }

    // Inline definition — nothing to fetch.
    if (source is Map) {
      final map = Map<String, dynamic>.from(source);
      if (!map.containsKey(r'$ref')) {
        if (widget.route == null) {
          setState(() => _definition = map);
          return;
        }
        setState(() => _resolving = true);
        try {
          final page = await _routePage(map, null, widget.route);
          if (!mounted) return;
          setState(() {
            _definition = map;
            _page = page;
            _resolving = false;
          });
        } catch (e) {
          if (!mounted) return;
          _fail(e);
        }
        return;
      }
      await _resolveQualified(map);
      return;
    }

    if (source is String) {
      // A local `ui://` uri still needs the host to read it; the same resolver
      // handles it with an absent origin, which the host reads as "mine".
      await _resolveQualified(<String, dynamic>{r'$ref': source});
      return;
    }

    _fail(StateError('view.source must be a definition, a uri, or a binding'));
  }

  Future<void> _resolveQualified(Map<String, dynamic> ref) async {
    final resolver = widget.context.definitionResolver;
    if (resolver == null) {
      // No resolver wired = this runtime does not implement the Composition
      // Profile. Reject rather than resolve the ref against
      // our own origin, which would render a different server's UI in place of
      // the requested one.
      _fail(StateError(
          'view: no definition resolver registered — this runtime does not '
          'implement the Composition Profile'));
      return;
    }

    final target = ref[r'$ref'];
    if (target is! String) {
      _fail(StateError(r'view.source.$ref must be a string uri'));
      return;
    }

    final origin = ref['from'];
    if (origin != null && origin is! Map) {
      _fail(StateError('view.source.from must be an Origin object'));
      return;
    }

    setState(() => _resolving = true);
    try {
      final resolved = await resolver(
        target,
        origin == null
            ? const <String, dynamic>{}
            : Map<String, dynamic>.from(origin as Map),
      );
      if (!mounted) return;
      final originMap =
          origin == null ? null : Map<String, dynamic>.from(origin as Map);
      final page = widget.route == null
          ? null
          : await _routePage(resolved, originMap, widget.route);
      if (!mounted) return;
      setState(() {
        // A different definition means a different scope: reusing it would let
        // one origin's state show up under another's identity.
        // The outgoing definition releases what it started before the new
        // one mounts — otherwise switching source leaves the old
        // subscription running against a scope nobody reads.
        _disposeDefinitionLifecycle();
        _releaseScope();
        _definition = resolved;
        _page = page;
        _history.clear();
        // Held for the embedded scope: rendering the definition is half the
        // job — everything inside it (tool calls, reads, subscriptions) belongs
        // to the origin it came from, not to the app's own server.
        _origin = originMap;
        _resolving = false;
      });
    } catch (e) {
      if (!mounted) return;
      _fail(e);
    }
  }

  /// The page `view.route` names in the application [app] (§2.13.1).
  ///
  /// A route value is an inline page or a uri; a uri is read from the
  /// application's own origin, since the route belongs to the application
  /// that declared it. Throws — failing the view to its fallback — for a
  /// source that is not an application or a key its `routes` does not hold.
  Future<Map<String, dynamic>> _routePage(
    Map<String, dynamic> app,
    Map<String, dynamic>? origin,
    dynamic route,
  ) async {
    if (route is! String) {
      throw StateError('view.route must be a string');
    }
    if (app['type'] != 'application') {
      throw StateError('view.route "$route" needs an application source');
    }
    final routes = app['routes'];
    if (routes is! Map || !routes.containsKey(route)) {
      throw StateError('view.route "$route" is not a route of the application');
    }
    final value = routes[route];
    if (value is Map && !value.containsKey(r'$ref')) {
      return Map<String, dynamic>.from(value);
    }
    final ref = value is Map ? value[r'$ref'] : value;
    if (ref is! String) {
      throw StateError('view.route "$route" has no page');
    }
    final resolver = widget.context.definitionResolver;
    if (resolver == null) {
      throw StateError('view: no definition resolver registered — the page '
          'of route "$route" cannot be read');
    }
    final from = value is Map && value['from'] is Map
        ? Map<String, dynamic>.from(value['from'] as Map)
        : (origin ?? const <String, dynamic>{});
    return resolver(ref, from);
  }

  void _fail(Object error) {
    setState(() {
      _error = error;
      _resolving = false;
    });
    final onError = widget.onError;
    if (onError == null) return;
    // Fire once, off the build phase.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final eventContext = widget.context.createChildContext(
        variables: <String, dynamic>{
          'event': <String, dynamic>{'error': error.toString()},
        },
      );
      DispatchOrigin.run(DispatchOrigin.runtime,
          () => widget.context.actionHandler.execute(onError, eventContext));
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      if (widget.fallback != null) {
        try {
          return widget.context.renderer
              .renderWidget(widget.fallback, widget.context);
        } catch (_) {
          // A fallback that itself fails must not escalate into a page-level
          // failure — that is the whole point of per-view containment.
        }
      }
      return const _UnavailableIndicator();
    }

    if (_definition == null || _resolving) {
      if (widget.loading != null) {
        return widget.context.renderer
            .renderWidget(widget.loading, widget.context);
      }
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    // The embedded definition renders in its OWN scope: its own state tree,
    // seeded only by `props`. `props` is the single,
    // explicit, one-way channel in — the embedded definition never reads the
    // embedder's state.
    // Created ONCE per mounted view, not per build. The scope owns a fresh
    // StateManager, so rebuilding it discarded everything the embedded
    // definition had put there — a subscription would write the device's value,
    // that write would trigger a rebuild, and the rebuild would throw the value
    // away. The reading rendered its label and never a number, forever.
    final def = _definition!;
    final embedded = _scope ??= _createScope(def);

    // An application with a route shows that page; an application shows its
    // dashboard, else its initial route; a page or widget renders directly.
    final page = _page;
    final content = page != null
        ? page['content']
        : def['type'] == 'application'
            ? _embeddedApplicationContent(def)
            : (def['type'] == 'page' || def['type'] == 'screen')
                ? def['content']
                : def;

    if (content == null) return const _UnavailableIndicator();

    // What the application declared for its dashboard (11 §11.9.3) holds
    // where the dashboard is shown, here as on a host's dashboard screen.
    final dashboard = page == null && def['type'] == 'application'
        ? _dashboardShown(def)
        : null;
    _syncRefresh(dashboard?['refreshInterval']);

    // The embedded definition's own lifecycle runs, once per mount.
    //
    // A definition is the lifecycle-aware entity, and mounting one
    // without firing its hooks changes what the document does: a device whose
    // `onReady` subscribes to its own live reading rendered a value that never
    // arrived, and the only way to get it was a control the author had put
    // there as a manual override. `state.initial` is seeded for the same
    // reason — it is what the definition shows before the first push.
    _runDefinitionLifecycle(def, embedded);

    // Rebuilt when the embedded scope's own state changes.
    //
    // A page gets this from its route scope; an embedded subtree had nothing,
    // so its bindings were evaluated once at mount and never again. A device's
    // value would arrive, land in the scope, and never reach the screen — the
    // reading rendered its label and no number while every layer underneath
    // reported success.
    // Drawn through the scope's own element. The scope is kept for the life
    // of the view, but the element it was first built under is not: reading
    // the tree through a replaced one throws, and every later update of the
    // tile threw with it.
    final onTap = dashboard?['onTap'];
    final shown = _EmbeddedStateScope(
      state: embedded.stateManager,
      build: (ctx) {
        final scoped = embedded.withBuildContext(ctx);
        var tree = widget.context.renderer.renderWidget(content, scoped);
        // The whole card's tap, when the application declared one. Parts it
        // coded to answer a tap of their own still take that tap; the card
        // answers everywhere else. None declared, nothing is added.
        if (onTap is Map) {
          final action = Map<String, dynamic>.from(onTap);
          tree = GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => embedded.actionHandler.execute(action, scoped),
            child: tree,
          );
        }
        return _presented(ctx, embedded, tree);
      },
    );
    // Back goes through the pages this view moved to before it leaves.
    if (_history.isEmpty) return shown;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _popPage();
      },
      child: shown,
    );
  }

  /// The embedded definition's scope: its own state, and its own theme and
  /// language layer below the embedder's (06 §6.11.3, §6.11.5).
  RenderContext _createScope(Map<String, dynamic> def) {
    Map<String, dynamic>? block(String key) {
      final value = def[key];
      return value is Map ? Map<String, dynamic>.from(value) : null;
    }

    final scope = widget.context.createEmbeddedScope(
      props: widget.props,
      theme: _layerTheme(def),
      i18n: block('i18n'),
      themeEmbedderFirst: widget.themeEmbedderFirst,
      i18nEmbedderFirst: widget.i18nEmbedderFirst,
      embedKey: _embedKey,
      navigationHandler: _navigate,
    )..origin = _origin;
    scope.themeManager.addListener(_onPresentationChanged);
    scope.i18nManager.addListener(_onPresentationChanged);
    return scope;
  }

  /// The application's `dashboard`, when it is what this view shows: its
  /// `content` is drawn (see [_embeddedApplicationContent]).
  static Map<String, dynamic>? _dashboardShown(Map<String, dynamic> app) {
    final dashboard = app['dashboard'];
    if (dashboard is! Map || dashboard['content'] == null) return null;
    return Map<String, dynamic>.from(dashboard);
  }

  Timer? _refreshTimer;
  int? _refreshMs;

  /// `dashboard.refreshInterval`: the dashboard's bindings are re-evaluated
  /// at that interval while it is shown, and not otherwise.
  void _syncRefresh(dynamic interval) {
    final ms = interval is num && interval > 0 ? interval.toInt() : null;
    if (ms == _refreshMs) return;
    _refreshMs = ms;
    _refreshTimer?.cancel();
    _refreshTimer = ms == null
        ? null
        : Timer.periodic(Duration(milliseconds: ms), (_) {
            if (mounted) setState(() {});
          });
  }

  /// The layer's theme: the definition's, and over it the `theme` of the
  /// page an application shows (06 §6.11.5).
  Map<String, dynamic>? _layerTheme(Map<String, dynamic> def) {
    final value = def['theme'];
    final app = value is Map ? Map<String, dynamic>.from(value) : null;
    final own = _page?['theme'];
    if (own is! Map) return app;
    final over = Map<String, dynamic>.from(own);
    return app == null ? over : _merge(app, over);
  }

  /// Seeds a page shown within its application and returns its lifecycle,
  /// not yet mounted: as when the application runs on its own, the page's
  /// initial state fills only keys the application's state does not hold.
  LifecycleRunner _seedPage(Map<String, dynamic> page, RenderContext scope) {
    final initial = (page['state'] as Map?)?['initial'] ?? page['initialState'];
    if (initial is Map) {
      initial.forEach((k, v) {
        if (scope.stateManager.get('$k') == null) scope.setValue('$k', v);
      });
    }
    final hooks = LifecycleDefinition.fromDefinition(page);
    for (final w in hooks.aliasWarnings) {
      _log.warning('embedded page: $w');
    }
    return LifecycleRunner(
      lifecycle: hooks,
      label: 'embedded page',
      execute: (action, hook) => scope.actionHandler.execute(action, scope),
    );
  }

  /// What was shown under the current page, most recent last: the page (null
  /// = what the source shows by itself) and its paused lifecycle.
  final List<({Map<String, dynamic>? page, LifecycleRunner? runner})> _history =
      [];

  /// Navigation from inside the embedded definition (02 §2.13.1).
  ///
  /// An embedded application moves within this view, among its own routes —
  /// the screen around it stays where it is. `false` = not this view's move
  /// (a definition that is not an application, a key its `routes` does not
  /// hold, `pop` from what the view started on); the action executor then
  /// reports it rather than moving the embedder, except `pop`, which leaves.
  bool _navigate(String action, String route, Map<String, dynamic> params) {
    final app = _definition;
    final scope = _scope;
    if (app == null || scope == null || app['type'] != 'application') {
      return false;
    }
    switch (action) {
      case 'pop':
        if (_history.isEmpty) return false;
        _popPage();
        return true;
      case 'popToRoot':
        while (_history.isNotEmpty) {
          _popPage();
        }
        return true;
      case 'push':
      case 'replace':
      case 'pushAndClear':
        final routes = app['routes'];
        if (routes is! Map || !routes.containsKey(route)) return false;
        unawaited(_openPage(action, route, app, scope));
        return true;
    }
    return false;
  }

  Future<void> _openPage(String action, String route, Map<String, dynamic> app,
      RenderContext scope) async {
    final Map<String, dynamic> page;
    try {
      page = await _routePage(app, _origin, route);
    } catch (e) {
      _log.warning('view: navigation.$action to "$route" failed: $e');
      return;
    }
    if (!mounted || !identical(_scope, scope)) return;
    final current = _pageRunner;
    switch (action) {
      case 'push':
        if (current != null) unawaited(current.pause());
        _history.add((page: _page, runner: current));
      case 'replace':
        if (current != null) unawaited(current.unmount());
      default: // pushAndClear
        if (current != null) unawaited(current.unmount());
        for (final entry in _history.reversed) {
          final below = entry.runner;
          if (below != null) unawaited(below.unmount());
        }
        _history.clear();
    }
    final runner = _seedPage(page, scope);
    setState(() {
      _page = page;
      _pageRunner = runner;
    });
    scope.themeManager.setLayerTheme(_layerTheme(_definition!));
    await runner.mount();
  }

  void _popPage() {
    final scope = _scope;
    if (scope == null || _history.isEmpty) return;
    final current = _pageRunner;
    if (current != null) unawaited(current.unmount());
    final previous = _history.removeLast();
    setState(() {
      _page = previous.page;
      _pageRunner = previous.runner;
    });
    scope.themeManager.setLayerTheme(_layerTheme(_definition!));
    final runner = previous.runner;
    if (runner != null) unawaited(runner.resume());
  }

  static Map<String, dynamic> _merge(
      Map<String, dynamic> base, Map<String, dynamic> over) {
    final result = Map<String, dynamic>.from(base);
    over.forEach((key, value) {
      final current = result[key];
      result[key] = value is Map && current is Map
          ? _merge(Map<String, dynamic>.from(current),
              Map<String, dynamic>.from(value))
          : value;
    });
    return result;
  }

  /// A layer above changed its theme or language (a host brightness or
  /// locale switch, a reloaded embedder).
  void _onPresentationChanged() {
    if (mounted) setState(() {});
  }

  /// Lets go of the scope's theme and language layers.
  void _releaseScope() {
    final scope = _scope;
    _scope = null;
    if (scope == null) return;
    scope.themeManager
      ..removeListener(_onPresentationChanged)
      ..detach();
    scope.i18nManager
      ..removeListener(_onPresentationChanged)
      ..detach();
  }

  ThemeData? _theme;
  String? _themeKey;

  /// [child] drawn with the embedded layer's resolved theme and text
  /// direction, so widgets reading the ambient scheme agree with
  /// `{{theme.*}}` (05 §5.2.1). A layer that declares no theme resolves to
  /// its embedder's exactly and keeps the ambient one.
  Widget _presented(BuildContext ctx, RenderContext scope, Widget child) {
    var result = child;
    final direction = scope.i18nManager.textDirection;
    if (scope.i18nManager.hasDefinition &&
        Directionality.maybeOf(ctx) != direction) {
      result = Directionality(textDirection: direction, child: result);
    }
    final ThemeManager theme = scope.themeManager;
    if (!theme.declaresOwnTheme) return result;
    final key = theme.fingerprint;
    if (_themeKey != key || _theme == null) {
      _themeKey = key;
      _theme = theme.toFlutterTheme();
    }
    return Theme(data: _theme!, child: result);
  }

  /// Seeds `state.initial` and runs the embedded definition's lifecycle
  /// hooks, through the same [LifecycleRunner] a routed page uses.
  ///
  /// Guarded per mount — the scope is created once, so this is too, and a
  /// rebuild must not re-subscribe.
  void _runDefinitionLifecycle(Map<String, dynamic> def, RenderContext scope) {
    if (_runner != null) return;

    final initial = (def['state'] as Map?)?['initial'];
    if (initial is Map) {
      initial.forEach((k, v) => scope.setValue('$k', v));
    }

    // Both allowed placements are read by the parser, so the embedded
    // definition is treated exactly like the same document opened on its own.
    final hooks = LifecycleDefinition.fromDefinition(def);
    for (final w in hooks.aliasWarnings) {
      _log.warning('embedded definition: $w');
    }

    _runner = LifecycleRunner(
      lifecycle: hooks,
      label: 'embedded definition',
      execute: (action, hook) => scope.actionHandler.execute(action, scope),
    );

    // A page shown within its application starts as it does when the
    // application runs on its own: its initial state fills only keys the
    // application's state does not hold, and its own lifecycle runs after the
    // application's (§2.13.1).
    final page = _page;
    if (page != null) _pageRunner = _seedPage(page, scope);

    // Scheduled as a microtask, not a post-frame callback.
    //
    // A hook must not run during build (it writes state), but waiting for the
    // frame to be painted is later than it needs to be: a subscription that
    // starts a frame late is a value that arrives a frame late, and in a test
    // that settles on the first frame it never arrives at all.
    scheduleMicrotask(() async {
      if (!mounted) return;
      await _runner!.mount();
      if (!mounted) return;
      await _pageRunner?.mount();
    });
  }

  /// Releases what the mount started. Without this a tile that scrolled away
  /// or a screen that closed left its subscription running, so the node kept
  /// streaming to a view that no longer exists.
  void _disposeDefinitionLifecycle() {
    final page = _pageRunner;
    _pageRunner = null;
    if (page != null) unawaited(page.unmount());
    for (final entry in _history.reversed) {
      final below = entry.runner;
      if (below != null) unawaited(below.unmount());
    }
    _history.clear();
    final runner = _runner;
    if (runner == null) return;
    _runner = null;
    unawaited(runner.unmount());
  }

  LifecycleRunner? _runner;

  /// The lifecycle of the page `view.route` names, beside the application's.
  LifecycleRunner? _pageRunner;
  ValueListenable<bool>? _pageActive;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // An embedded definition follows the page it is embedded in. Its own
    // `onPause`/`onResume` mean the same thing they mean for a page,
    // and a paused page leaves it mounted — so without this a tile on an
    // unselected tab keeps its subscriptions running and never hears the
    // resume its document declares.
    final active = PageActivityScope.of(context);
    if (identical(active, _pageActive)) return;
    _pageActive?.removeListener(_onPageActivityChanged);
    _pageActive = active?..addListener(_onPageActivityChanged);
  }

  void _onPageActivityChanged() {
    final runner = _runner;
    if (runner == null) return;
    final active = _pageActive?.value ?? true;
    unawaited(active ? runner.resume() : runner.pause());
    final page = _pageRunner;
    if (page != null) unawaited(active ? page.resume() : page.pause());
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _pageActive?.removeListener(_onPageActivityChanged);
    // The view had no dispose at all, which is why an embedded definition
    // could start a subscription and never release it: the tile went away and
    // the node kept streaming to a scope nobody was reading.
    _disposeDefinitionLifecycle();
    _releaseScope();
    super.dispose();
  }

  /// Pulls the page an embedded ApplicationDefinition opens on. An inline route
  /// value renders directly; a uri route value needs another resolver round,
  /// which is deferred to the resolver by handing it back as a nested `view`.
  /// What an embedded application shows.
  ///
  /// `dashboard.content` first: `dashboard` is the application's
  /// account of itself *when embedded*, which is exactly this position, and
  /// `view` embeds `ui://app` on that basis. Only `routes` was read here, so
  /// an application that presented itself through `dashboard` — the shape the
  /// spec asks for — rendered as Unavailable.
  dynamic _embeddedApplicationContent(Map<String, dynamic> app) {
    final dashboard = app['dashboard'];
    if (dashboard is Map) {
      final content = dashboard['content'];
      if (content != null) return content;
    }
    return _initialRouteContent(app);
  }

  dynamic _initialRouteContent(Map<String, dynamic> app) {
    final routes = app['routes'];
    if (routes is! Map || routes.isEmpty) return null;
    final initial = app['initialRoute'] as String?;
    final value = (initial != null && routes.containsKey(initial))
        ? routes[initial]
        : routes.values.first;
    if (value is Map && value['type'] != null) {
      return value['content'] ?? value;
    }
    // Route value is a uri (or a qualified ref): re-enter through `view` so the
    // same resolution + containment rules apply one level down.
    //
    // A bare uri carries no origin, so it MUST inherit this view's — the route
    // belongs to the application that declared it, and reading it against the
    // embedder instead means an embedded device app whose routes are uris
    // (rather than inline pages) renders nothing at all. Observed exactly that:
    // one board inlined its page and appeared, the other used a uri route and
    // showed only "Unavailable".
    final source = (value is String && _origin != null)
        ? <String, dynamic>{r'$ref': value, 'from': _origin}
        : value;
    return <String, dynamic>{'type': 'view', 'source': source};
  }
}

class _UnavailableIndicator extends StatelessWidget {
  const _UnavailableIndicator();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      alignment: Alignment.center,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.link_off, size: 16, color: cs.outline),
          const SizedBox(width: 8),
          Text('Unavailable', style: TextStyle(color: cs.outline)),
        ],
      ),
    );
  }
}

/// Rebuilds [build] whenever the embedded scope's state changes.
///
/// Scoped deliberately to the embedded StateManager: the embedder's changes are
/// not this subtree's business, and listening to both would rebuild
/// every tile whenever any of them moved.
class _EmbeddedStateScope extends StatefulWidget {
  const _EmbeddedStateScope({required this.state, required this.build});

  final StateManager state;
  final Widget Function(BuildContext context) build;

  @override
  State<_EmbeddedStateScope> createState() => _EmbeddedStateScopeState();
}

class _EmbeddedStateScopeState extends State<_EmbeddedStateScope> {
  static final _log = MCPLogger('EmbeddedView');
  StreamSubscription<dynamic>? _sub;

  /// The last tree that rendered, kept on screen while a later render fails.
  Widget? _lastRendered;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(_EmbeddedStateScope old) {
    super.didUpdateWidget(old);
    if (!identical(old.state, widget.state)) _listen();
  }

  void _listen() {
    _sub?.cancel();
    _sub = widget.state.stream.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // One failed render must not end the tile: the state subscription stays,
    // the last good tree stays on screen, and the next update renders again.
    try {
      return _lastRendered = widget.build(context);
    } catch (e, stack) {
      _log.error(
          'embedded view render failed; keeping the last frame', e, stack);
      return _lastRendered ?? const _UnavailableIndicator();
    }
  }
}
