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

    return _ViewWidget(
      // Keyed by what it renders, so a rebuild that produces an equal source
      // keeps the same State — and its already-resolved definition. Without
      // this an embedded application whose route is a uri built a fresh nested
      // view each frame, each one resolving from scratch: the tile flickered
      // between content and spinner and then stayed on the spinner.
      key: ValueKey<String>(_sourceKey(source)),
      source: source,
      props: _asMap(definition['props']),
      fallback: definition['fallback'],
      loading: definition['loading'],
      onError: actionOf(definition['onError'], context),
      themeEmbedderFirst: definition['theme'] == 'inherit',
      i18nEmbedderFirst: definition['i18n'] == 'inherit',
      context: context,
    );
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
    required this.props,
    required this.fallback,
    required this.loading,
    required this.onError,
    required this.themeEmbedderFirst,
    required this.i18nEmbedderFirst,
    required this.context,
  });

  final dynamic source;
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
        setState(() => _definition = map);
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
      setState(() {
        // A different definition means a different scope: reusing it would let
        // one origin's state show up under another's identity.
        // The outgoing definition releases what it started before the new
        // one mounts — otherwise switching source leaves the old
        // subscription running against a scope nobody reads.
        _disposeDefinitionLifecycle();
        _releaseScope();
        _definition = resolved;
        // Held for the embedded scope: rendering the definition is half the
        // job — everything inside it (tool calls, reads, subscriptions) belongs
        // to the origin it came from, not to the app's own server.
        _origin =
            origin == null ? null : Map<String, dynamic>.from(origin as Map);
        _resolving = false;
      });
    } catch (e) {
      if (!mounted) return;
      _fail(e);
    }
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

    // An embedded application definition renders its initial route; an embedded
    // page or widget renders directly.
    final content = def['type'] == 'application'
        ? _embeddedApplicationContent(def)
        : (def['type'] == 'page' || def['type'] == 'screen')
            ? def['content']
            : def;

    if (content == null) return const _UnavailableIndicator();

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
    return _EmbeddedStateScope(
      state: embedded.stateManager,
      build: (ctx) => _presented(
        ctx,
        embedded,
        widget.context.renderer
            .renderWidget(content, embedded.withBuildContext(ctx)),
      ),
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
      theme: block('theme'),
      i18n: block('i18n'),
      themeEmbedderFirst: widget.themeEmbedderFirst,
      i18nEmbedderFirst: widget.i18nEmbedderFirst,
      embedKey: _embedKey,
    )..origin = _origin;
    scope.themeManager.addListener(_onPresentationChanged);
    scope.i18nManager.addListener(_onPresentationChanged);
    return scope;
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

    // Scheduled as a microtask, not a post-frame callback.
    //
    // A hook must not run during build (it writes state), but waiting for the
    // frame to be painted is later than it needs to be: a subscription that
    // starts a frame late is a value that arrives a frame late, and in a test
    // that settles on the first frame it never arrives at all.
    scheduleMicrotask(() async {
      if (!mounted) return;
      await _runner!.mount();
    });
  }

  /// Releases what the mount started. Without this a tile that scrolled away
  /// or a screen that closed left its subscription running, so the node kept
  /// streaming to a view that no longer exists.
  void _disposeDefinitionLifecycle() {
    final runner = _runner;
    if (runner == null) return;
    _runner = null;
    unawaited(runner.unmount());
  }

  LifecycleRunner? _runner;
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
    unawaited((_pageActive?.value ?? true) ? runner.resume() : runner.pause());
  }

  @override
  void dispose() {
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
