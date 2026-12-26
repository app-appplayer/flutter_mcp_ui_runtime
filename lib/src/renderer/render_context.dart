import 'package:flutter/material.dart';
import 'renderer.dart';
import '../assets/asset_ref.dart';
import '../assets/asset_resolver.dart';
import '../capabilities/media_registry.dart';
import '../resources/resource_set.dart';
import '../capabilities/runtime_capabilities.dart';
import '../binding/binding_engine.dart';
import '../animations/animation_service.dart';
import '../routing/route_manager.dart';
import '../actions/action_handler.dart';
import '../channels/channel_manager.dart' show ChannelManager;
import '../events/event_tree.dart';
import '../form_factor/form_factor.dart';
import '../host/document_scope.dart';
import '../host/failure_reporter.dart';
import '../host/host_gate.dart';
import '../host/live_runs.dart';
import '../events/page_events.dart' show PageEventScope;
import '../routing/page_state_scope.dart' show MCPPageWidget;
import '../state/state_manager.dart';
import '../theme/theme_manager.dart';
import '../i18n/i18n_manager.dart';
import '../utils/mcp_logger.dart';

/// Render context that provides access to runtime services during widget rendering
class RenderContext {
  static final MCPLogger _logger = MCPLogger('RenderContext');
  final Renderer renderer;

  /// The state of the document this context draws.
  final StateManager _state;

  /// The state read and written here: the page's own where the page this
  /// context is in has one (01 §1.6.1), else the document's.
  StateManager get stateManager {
    final page = _documentScope?.state;
    return page != null && identical(page.application, _state) ? page : _state;
  }

  final BindingEngine bindingEngine;
  final ActionHandler actionHandler;
  final ThemeManager themeManager;

  /// The document's translations and active locale — the engine's own
  /// manager, so a binding reads the text of the document it belongs to.
  final I18nManager i18nManager;
  final String? parentId;
  final Map<String, dynamic> localVariables;
  final List<String> _idPath;
  final BuildContext? buildContext;

  /// The RuntimeEngine instance. Typed as dynamic to avoid circular import
  /// (RuntimeEngine imports render_context.dart). Use [runtimeEngine] getter
  /// for type-safe access.
  final dynamic engine;
  final bool Function(String action, String route, Map<String, dynamic> params)?
      navigationHandler;
  final Future<dynamic> Function(
          String resource, String method, String target, dynamic data)?
      resourceHandler;

  RenderContext({
    required this.renderer,
    required StateManager stateManager,
    required this.bindingEngine,
    required this.actionHandler,
    required this.themeManager,
    I18nManager? i18nManager,
    this.parentId,
    this.buildContext,
    this.engine,
    this.navigationHandler,
    this.resourceHandler,
    Map<String, dynamic>? localVariables,
    List<String>? idPath,
  })  : _state = stateManager,
        i18nManager = i18nManager ?? I18nManager.instance,
        localVariables = localVariables ?? {},
        _idPath = idPath ?? [];

  /// Type-safe access to the RuntimeEngine instance.
  /// Returns the engine cast to its actual type. Avoids circular import
  /// since RuntimeEngine imports render_context.dart.
  /// Usage: context.runtimeEngine (instead of context.engine)
  T getEngine<T>() => engine as T;

  /// Create a child context with additional local variables
  RenderContext createChildContext({
    String? id,
    Map<String, dynamic>? variables,
  }) {
    final childVars = Map<String, dynamic>.from(localVariables);
    if (variables != null) {
      childVars.addAll(variables);
    }

    final childPath = List<String>.from(_idPath);
    if (id != null) {
      childPath.add(id);
    }

    return RenderContext(
      renderer: renderer,
      stateManager: _state,
      bindingEngine: bindingEngine,
      actionHandler: actionHandler,
      themeManager: themeManager,
      i18nManager: i18nManager,
      parentId: id ?? parentId,
      buildContext: buildContext,
      engine: engine,
      navigationHandler: navigationHandler,
      resourceHandler: resourceHandler,
      localVariables: childVars,
      idPath: childPath,
    )
      ..definitionResolver = _definitionResolver
      .._documentScope = _documentScope
      .._eventNode = _eventNode
      .._group = _group
      ..embedPath = embedPath;
  }

  /// The widget this context draws, or draws the inside of, as events see it.
  /// Of a page's own content, the page.
  EventNode? get eventNode {
    if (_eventNode != null) return _eventNode;
    final context = liveBuildContext;
    final page = context == null ? null : PageEventScope.nodeOf(context);
    // An embedded definition inside the page is a document of its own.
    return page != null &&
            identical(page.context.stateManager.application,
                stateManager.application)
        ? page
        : null;
  }

  EventNode? _eventNode;

  LiveRun? _group;

  /// The group of actions under way that what runs here is part of
  /// (04 §4.15); null outside one, and once it is over.
  LiveRun? get actionGroup => (_group?.isLive ?? false) ? _group : null;

  /// The same context for the actions of [group].
  RenderContext withActionGroup(LiveRun group) =>
      _copy(buildContext, _documentScope).._group = group;

  /// The same context drawing [node]; null begins a path of its own.
  RenderContext withEventNode(EventNode? node) =>
      _copy(buildContext, _documentScope).._eventNode = node;

  /// Resolves a qualified `DefinitionSource` for the `view` widget
  /// (Composition Profile). Registered by the host via
  /// `MCPUIRuntime.registerDefinitionResolver`; `null` until a host wires one,
  /// which is how a runtime declares it does NOT implement the Composition
  /// Profile — `view` then fails closed instead of resolving a foreign `$ref`
  /// against this runtime's own origin.
  ///
  /// Falls back to the [renderer]'s resolver when this context was built
  /// without one.
  ///
  /// Every context already carries the renderer that owns the resolver, so
  /// reading through makes the profile reach the whole tree by construction.
  /// Requiring each construction site to copy the field instead meant a page
  /// rendered through the router — the path a bundle actually takes — got a
  /// context whose resolver was null, and `view` reported that the runtime does
  /// not implement the Composition Profile while the host had in fact claimed
  /// it. Two of the five construction sites had been missed.
  Future<Map<String, dynamic>> Function(
          String ref, Map<String, dynamic> origin)?
      get definitionResolver =>
          _definitionResolver ?? renderer.definitionResolver;

  set definitionResolver(
      Future<Map<String, dynamic>> Function(
              String ref, Map<String, dynamic> origin)?
          resolve) {
    _definitionResolver = resolve;
  }

  Future<Map<String, dynamic>> Function(
      String ref, Map<String, dynamic> origin)? _definitionResolver;

  /// Whose subtree this is: what every request made in it carries.
  ///
  /// The scope of the embedded definition where it is in one, and inherited
  /// by every descendant context; else that of the page around
  /// [buildContext]; else the application's.
  DocumentScope get documentScope {
    final own = _documentScope;
    if (own != null) return own;
    final context = liveBuildContext;
    return (context == null ? null : MCPPageWidget.scopeOf(context)) ??
        actionHandler.documentScope;
  }

  set documentScope(DocumentScope scope) => _documentScope = scope;

  DocumentScope? _documentScope;

  /// The MCP origin this subtree runs against; null for the app's own.
  ///
  /// Deliberately not read from the renderer: a resolver is a host capability
  /// that belongs to the whole tree, but an origin scopes a *subtree*. Reading
  /// it through would put one device's identity on its siblings.
  Map<String, dynamic>? get origin => documentScope.origin;

  /// Makes this subtree one of [origin]'s, which declares nothing.
  set origin(Map<String, dynamic>? origin) =>
      _documentScope = origin == null ? null : documentScope.embed(origin: origin);

  /// The embedded sources this subtree sits inside, outermost first — one
  /// entry per `view` level (06 §6.11.4). Its length is the embedding depth;
  /// an entry naming an origin and uri is what a cycle is checked against.
  /// Inherited by every descendant context, like [origin].
  List<String> embedPath = const <String>[];

  /// The channels of the document this subtree belongs to.
  ChannelManager? get channels => documentScope.channels;

  /// The declared resources this subtree reads (03 §3.5.6).
  ResourceSet? get resources => documentScope.resources;

  /// Calls [tool] against the origin this subtree is scoped to.
  ///
  /// Reads through to the renderer so the construction site does not have to
  /// carry it. Null when the host wired none — the tool action then takes its
  /// normal path, which is correct for an unscoped tree and visibly wrong for
  /// a scoped one, so the caller reports rather than silently calling the
  /// app's own server with another device's tool name.
  Future<dynamic> Function(Map<String, dynamic> origin, String tool,
          Map<String, dynamic> params)?
      get originToolCaller => renderer.originToolCaller;

  /// Watches a resource on the origin this subtree is scoped to. Reads through
  /// to the renderer for the same reason [originToolCaller] does.
  Future<void Function()> Function(
    Map<String, dynamic> origin,
    String uri,
    void Function(dynamic contents) onUpdate,
  )? get originResourceWatcher => renderer.originResourceWatcher;

  /// One-shot read on the origin this subtree is scoped to. Reads through to
  /// the renderer for the same reason the other origin hooks do.
  Future<Object?> Function(Map<String, dynamic> origin, String uri)?
      get originResourceReader => renderer.originResourceReader;

  /// Create the isolated scope an embedded definition renders in
  /// (own state and storage; never more permissions than its embedder).
  ///
  /// The embedded definition gets its own state tree — it never reads or writes
  /// the embedder's application-, page-, or widget-scope state. [props] is the
  /// single, explicit, one-way channel in: values are seeded at mount and
  /// mutations inside the embedded scope do not propagate back out.
  ///
  /// The embedded definition is a theme and language layer of its own
  /// (06 §6.11.5): [theme] / [i18n] are its `theme` and `i18n` blocks, and
  /// [themeEmbedderFirst] / [i18nEmbedderFirst] are `view.theme` /
  /// `view.i18n` set to `"inherit"`. The returned scope's [themeManager] and
  /// [i18nManager] are new layers below this context's; the caller detaches
  /// them when the view goes away. [embedKey] is appended to [embedPath].
  RenderContext createEmbeddedScope({
    Map<String, dynamic>? props,
    Map<String, dynamic>? theme,
    Map<String, dynamic>? i18n,
    bool themeEmbedderFirst = false,
    bool i18nEmbedderFirst = false,
    String embedKey = '',
    bool Function(String action, String route, Map<String, dynamic> params)?
        navigationHandler,
  }) {
    // A fresh StateManager is what makes the isolation real; sharing the
    // embedder's would let bindings on either side read the other's tree.
    final scopedState = StateManager();
    if (props != null && props.isNotEmpty) {
      scopedState.initialize(Map<String, dynamic>.from(props));
    }

    final embedded = RenderContext(
      renderer: renderer,
      stateManager: scopedState,
      bindingEngine: bindingEngine,
      actionHandler: actionHandler,
      themeManager: ThemeManager.embedded(
        parent: themeManager,
        theme: theme,
        embedderFirst: themeEmbedderFirst,
        stateManager: scopedState,
      ),
      i18nManager: I18nManager.embedded(
        parent: i18nManager,
        i18n: i18n,
        embedderFirst: i18nEmbedderFirst,
        stateManager: scopedState,
      ),
      parentId: parentId,
      buildContext: buildContext,
      engine: engine,
      // The embedded definition's own navigation (its view's routing), never
      // the embedder's: a move inside it must not move the screen around it.
      navigationHandler: navigationHandler,
      resourceHandler: resourceHandler,
      // Deliberately NOT inheriting localVariables: they are the embedder's.
      localVariables: const <String, dynamic>{},
      idPath: List<String>.from(_idPath),
    );
    embedded.definitionResolver = definitionResolver;
    embedded._documentScope = documentScope;
    embedded.embedPath = [...embedPath, embedKey];
    return embedded;
  }

  /// [buildContext] while its element is still in the tree, else null.
  ///
  /// A context is captured when a subtree is built, and a part that rebuilds
  /// on its own later (a state stream, an embedded view) may still hold it
  /// after that element was replaced. Reading `MediaQuery` through a dead
  /// element throws, so every reader of the build context goes through here.
  BuildContext? get liveBuildContext {
    final ctx = buildContext;
    return ctx != null && ctx.mounted ? ctx : null;
  }

  /// The same context drawn at [context] — same state, scope, variables and
  /// origin, only the element it reads the tree through is replaced.
  RenderContext withBuildContext(BuildContext context) =>
      identical(context, buildContext)
          ? this
          : _copy(context, _documentScope);

  /// The same context in [scope], for what runs after its element is gone:
  /// [documentScope] is then no longer found through the tree.
  RenderContext withScope(DocumentScope scope) => _copy(buildContext, scope);

  RenderContext _copy(BuildContext? context, DocumentScope? scope) {
    return RenderContext(
      renderer: renderer,
      stateManager: _state,
      bindingEngine: bindingEngine,
      actionHandler: actionHandler,
      themeManager: themeManager,
      i18nManager: i18nManager,
      parentId: parentId,
      buildContext: context,
      engine: engine,
      navigationHandler: navigationHandler,
      resourceHandler: resourceHandler,
      localVariables: localVariables,
      idPath: _idPath,
    )
      ..definitionResolver = _definitionResolver
      .._documentScope = scope
      .._eventNode = _eventNode
      .._group = _group
      ..embedPath = embedPath;
  }

  /// The active form-factor label (§14.1.3), or null with no live context.
  String? get formFactorName {
    final ctx = liveBuildContext;
    return ctx == null ? null : FormFactor.of(ctx).name;
  }

  /// Whether the device has no network. What reads it while it is drawn is
  /// drawn again when that changes.
  bool get isOffline =>
      resolve<dynamic>('{{runtime.networkStatus}}') == 'offline';

  /// `portrait` or `landscape` (14 §14.4), or null with no live context.
  String? get orientationName {
    final ctx = liveBuildContext;
    return ctx == null ? null : MediaQuery.maybeOrientationOf(ctx)?.name;
  }

  /// Generate a unique ID for the current context
  String get contextId => _idPath.join('.');

  /// Resolve a value that might contain bindings
  T resolve<T>(dynamic value) {
    if (value == null) return null as T;

    // A responsive object (§14.2.2) is picked only when the caller asked for
    // a scalar — a number, string or boolean. A map can only stand in for a
    // scalar by being a responsive object, while a caller asking for a map or
    // for `dynamic` may be reading configuration keyed by the same labels
    // (`theme.breakpoints: {compact: 0, medium: 600, …}`), which must keep
    // every entry. Readers that ask for `dynamic` pick through
    // `readScalar` in widget_factory.dart.
    if (value is Map && _wantsScalar<T>()) {
      final picked = pickResponsive(value);
      if (picked != null) return resolve<T>(picked);
    }

    // Handle different value types
    if (value is Map<String, dynamic>) {
      // Check if it's an action definition (has 'type' property)
      // Action objects should not be resolved even if they have a 'binding' property
      if (value.containsKey('type')) {
        // This is likely an action or widget definition, not a binding
        // Don't try to resolve it as a binding
        return value as T;
      }

      // Check if it's a binding definition
      if (value.containsKey('binding')) {
        return bindingEngine.resolve<T>(value['binding'], this);
      }
      // Otherwise resolve each value in the map
      final resolved = <String, dynamic>{};
      for (final entry in value.entries) {
        resolved[entry.key] = resolve(entry.value);
      }
      return resolved as T;
    } else if (value is List) {
      // Resolve each item in the list
      return value.map((item) => resolve(item)).toList() as T;
    } else if (value is String) {
      // Check for i18n strings first
      if (value.startsWith('i18n:')) {
        final translated = i18nManager.resolveI18nString(value);
        return (translated ?? value) as T;
      }
      // Check if it contains any binding expressions
      if (value.contains('{{') && value.contains('}}')) {
        return bindingEngine.resolve<T>(value, this);
      }
    }

    return value as T;
  }

  /// Build a child widget
  Widget buildWidget(Map<String, dynamic> definition) {
    return renderer.renderWidget(definition, this);
  }

  /// Handle an action
  Future<void> handleAction(Map<String, dynamic>? action) async {
    if (action == null) return;

    // Resolve any bindings in the action
    final resolvedAction = resolve<Map<String, dynamic>>(action);
    await actionHandler.execute(resolvedAction, this);
  }

  /// Get current theme
  ThemeData get theme => themeManager.currentTheme;

  /// Get a value from state (handles local.* and app.* prefixes per v1.0 spec)
  T? getState<T>(String path) {
    // Handle v1.0 state prefixes
    if (path.startsWith('local.')) {
      // Page-local state (stored in localVariables)
      final localPath = path.substring(6);
      return localVariables[localPath] as T?;
    }
    // `app.`, `page.` and `state.` name their scope; a bare name is the
    // first scope that holds it (03 §3.4).
    return stateManager.read<T>(path);
  }

  /// Set a value in state (handles local.* and app.* prefixes per v1.0 spec).
  ///
  /// [source] tags the resulting [StateChangeEvent].
  /// Callers that originate from a `state` action should pass `'action'`;
  /// the default `null` causes the underlying [StateManager.set] to leave
  /// the source unset (treated as `system` downstream).
  void setState(String path, dynamic value, {String? source}) {
    // Handle v1.0 state prefixes
    if (path.startsWith('local.')) {
      // Page-local state (stored in localVariables) — no change event.
      final localPath = path.substring(6);
      localVariables[localPath] = value;
      _logger.debug('setState local.$localPath: $value');
    } else {
      stateManager.write(path, value, source: source);
    }
  }

  /// Update state
  void updateState(Map<String, dynamic> updates) {
    stateManager.updateAll(updates);
  }

  /// Get a value from state (alias for getState)
  T? getValue<T>(String path) {
    // Check local variables first (including nested paths)
    if (path.contains('.')) {
      final parts = path.split('.');
      final firstPart = parts[0];

      // Check if the first part is in local variables
      if (localVariables.containsKey(firstPart)) {
        dynamic current = localVariables[firstPart];

        // Navigate the rest of the path
        for (int i = 1; i < parts.length; i++) {
          if (current is Map<String, dynamic>) {
            current = current[parts[i]];
          } else {
            return null;
          }
        }

        return current as T?;
      }
    } else if (localVariables.containsKey(path)) {
      return localVariables[path] as T?;
    }

    // Check for complex paths like items[index].name
    if (path.contains('[') && path.contains(']')) {
      // Parse the path
      final match = RegExp(r'(\w+)\[(\w+)\](?:\.(.+))?').firstMatch(path);
      if (match != null) {
        final arrayName = match.group(1)!;
        final indexName = match.group(2)!;
        final propertyPath = match.group(3);

        // Get the index value from local variables
        final indexValue = localVariables[indexName];
        if (indexValue is int) {
          // Get the array from state
          final array = getState<List<dynamic>>(arrayName);
          if (array != null && indexValue < array.length) {
            final item = array[indexValue];
            if (propertyPath != null && item is Map<String, dynamic>) {
              // Navigate the property path
              dynamic current = item;
              for (final part in propertyPath.split('.')) {
                if (current is Map<String, dynamic>) {
                  current = current[part];
                } else {
                  return null;
                }
              }
              return current as T?;
            } else {
              return item as T?;
            }
          }
        }
      }
    }

    return getState<T>(path);
  }

  /// Set a value in state (alias for setState).
  ///
  /// [source] forwards to [setState] for source tagging.
  void setValue(String path, dynamic value, {String? source}) {
    setState(path, value, source: source);
  }

  /// Get a local variable
  T? getLocal<T>(String key) {
    return localVariables[key] as T?;
  }

  /// Set a local variable
  void setLocal(String key, dynamic value) {
    localVariables[key] = value;
  }

  /// Get the current list item (from list/grid context)
  dynamic get item => getLocal<dynamic>('item');

  /// Get the current list index
  int? get index => getLocal<int>('index');

  /// Check if this is the first item in the list
  bool? get isFirst => getLocal<bool>('isFirst');

  /// Check if this is the last item in the list
  bool? get isLast => getLocal<bool>('isLast');

  /// Check if this item is at an even index
  bool? get isEven => getLocal<bool>('isEven');

  /// Check if this item is at an odd index
  bool? get isOdd => getLocal<bool>('isOdd');

  /// Create a child context with list item data
  RenderContext withItem(dynamic item, int index, int total) {
    return createChildContext(variables: {
      'item': item,
      'index': index,
      'isFirst': index == 0,
      'isLast': index == total - 1,
      'isEven': index.isEven,
      'isOdd': index.isOdd,
    });
  }

  /// Check if a condition is true
  bool checkCondition(dynamic condition) {
    if (condition == null) return true;
    if (condition is bool) return condition;
    if (condition is String) {
      final resolved = resolve<dynamic>(condition);
      if (resolved is bool) return resolved;
      if (resolved is String) {
        // Handle string conditions
        return resolved.isNotEmpty && resolved.toLowerCase() != 'false';
      }
      return resolved != null;
    }
    if (condition is Map<String, dynamic>) {
      // Handle complex conditions
      return _evaluateComplexCondition(condition);
    }
    return true;
  }

  bool _evaluateComplexCondition(Map<String, dynamic> condition) {
    final operator = condition['operator'] as String?;
    final left = resolve<dynamic>(condition['left']);
    final right = resolve<dynamic>(condition['right']);

    switch (operator) {
      case '==':
      case 'equals':
        return left == right;
      case '!=':
      case 'notEquals':
        return left != right;
      case '>':
      case 'greaterThan':
        return _compareNumeric(left, right) > 0;
      case '>=':
      case 'greaterThanOrEquals':
        return _compareNumeric(left, right) >= 0;
      case '<':
      case 'lessThan':
        return _compareNumeric(left, right) < 0;
      case '<=':
      case 'lessThanOrEquals':
        return _compareNumeric(left, right) <= 0;
      case 'contains':
        if (left is String && right is String) return left.contains(right);
        if (left is List) return left.contains(right);
        if (left is Map) return left.containsKey(right);
        return false;
      case 'startsWith':
        if (left is String && right is String) return left.startsWith(right);
        return false;
      case 'endsWith':
        if (left is String && right is String) return left.endsWith(right);
        return false;
      case 'matches':
        if (left is String && right is String) {
          try {
            return RegExp(right).hasMatch(left);
          } catch (e) {
            return false;
          }
        }
        return false;
      case 'and':
      case '&&':
        final conditions = condition['conditions'] as List?;
        if (conditions != null) {
          return conditions.every((c) => checkCondition(c));
        }
        return checkCondition(left) && checkCondition(right);
      case 'or':
      case '||':
        final conditions = condition['conditions'] as List?;
        if (conditions != null) {
          return conditions.any((c) => checkCondition(c));
        }
        return checkCondition(left) || checkCondition(right);
      case 'not':
      case '!':
        return !checkCondition(left ?? condition['condition']);
      default:
        return true;
    }
  }

  int _compareNumeric(dynamic a, dynamic b) {
    final numA = _toNumber(a);
    final numB = _toNumber(b);
    if (numA == null || numB == null) return 0;
    return numA.compareTo(numB);
  }

  num? _toNumber(dynamic value) {
    if (value is num) return value;
    if (value is String) return num.tryParse(value);
    return null;
  }

  /// Asset resolution for every slot typed `AssetRef`.
  ///
  /// Read from the engine so a host wires it once. Falls back to
  /// [AssetResolver.builtin], which resolves the forms needing no injected
  /// capability — so a host that wires nothing keeps exactly the behaviour it
  /// had before this seam existed.
  AssetResolver get assetResolver {
    // `engine` is dynamic to avoid a circular import, so a host object without
    // this member would throw NoSuchMethodError from inside a build — the
    // widget then vanishes from the tree instead of rendering. Fail soft to
    // the builtin set, which is the honest answer for a host that wired none.
    var resolver = AssetResolver.builtin;
    try {
      final fromEngine = engine?.assetResolver;
      if (fromEngine is AssetResolver) resolver = fromEngine;
    } catch (_) {
      // Host exposes no resolver — builtin forms only.
    }
    // Where the host supplies a fetch part, `http(s)` assets go through it.
    return resolver.withFetch(capabilities.fetch,
        serverId: actionHandler.serverId);
  }

  /// An image at [url] — an `http(s)` address or any other asset form —
  /// through [assetResolver]; null where it cannot be resolved.
  ImageProvider? imageAt(String url) {
    final ref = AssetRef.parse(url);
    return ref == null ? null : assetResolver.imageProviderFor(ref);
  }

  /// Behaviours the host wired. Same shape as [assetResolver]:
  /// read from the engine, and a host that wired nothing gets
  /// [RuntimeCapabilities.none] — every affected widget then reports the
  /// capability absent instead of drawing something that looks like it works.
  RuntimeCapabilities get capabilities {
    try {
      final fromEngine = engine?.capabilities;
      if (fromEngine is RuntimeCapabilities) return fromEngine;
    } catch (_) {
      // Host predates this seam.
    }
    // With no engine, what the action handler was given stands.
    return actionHandler.capabilitiesSource();
  }

  /// The way from this subtree to the host's parts.
  HostGate get hostGate =>
      HostGate(() => capabilities, actionHandler.runs);

  /// A word the document did not supply (spec 12 §12.11): [property] — the
  /// widget property naming the string — where the document gave one, else
  /// the host's words part asked by [key] and the active locale, else the
  /// empty string. The runtime carries no words of its own.
  String word(String key, {Object? property}) {
    if (property != null) {
      final given = resolve<dynamic>(property)?.toString();
      if (given != null && given.isNotEmpty) return given;
    }
    final words = capabilities.words;
    if (words == null) return '';
    return words.word(key, i18nManager.wordsLocale) ?? '';
  }

  /// [word], or null where there is none: for a tooltip or a semantic label,
  /// which is left off rather than set empty.
  String? wordOrNull(String key, {Object? property}) {
    final found = word(key, property: property);
    return found.isEmpty ? null : found;
  }

  /// Reports a failure to the host (spec 06 §6.6): every failure goes to the
  /// host whether or not the document handled it. With no failure part
  /// nothing happens; the runtime shows nothing either way.
  void reportFailure(
    String message, {
    String? code,
    String? action,
    bool handledByDocument = false,
    Object? error,
    StackTrace? stackTrace,
  }) {
    FailureReporter(() => capabilities).report(
      documentScope,
      message,
      code: code,
      action: action,
      handledByDocument: handledByDocument,
      error: error,
      stackTrace: stackTrace,
    );
  }

  /// What the `animation` action reaches the widgets on screen through; null
  /// where no engine draws them.
  AnimationService? get animations {
    try {
      final fromEngine = engine?.animationService;
      if (fromEngine is AnimationService) return fromEngine;
    } catch (_) {
      // An engine from outside this package keeps none.
    }
    return null;
  }

  /// The declared routes of the application; null outside one.
  RouteManager? get routes {
    try {
      final fromEngine = engine?.routeManager;
      if (fromEngine is RouteManager) return fromEngine;
    } catch (_) {
      // An engine from outside this package keeps none.
    }
    return null;
  }

  /// Mounted media players. Same read path as [capabilities].
  MediaRegistry? get mediaRegistry {
    try {
      final fromEngine = engine?.mediaRegistry;
      if (fromEngine is MediaRegistry) return fromEngine;
    } catch (_) {
      // Host predates this seam.
    }
    return null;
  }

  /// Resolves a raw DSL value to an [ImageProvider], or `null` when the value
  /// is absent, malformed, or names a form this runtime does not support.
  ///
  /// Bindings resolve **before** scheme dispatch: a slot that
  /// dispatches on the literal `"{{item.picture}}"` finds no scheme and fails
  /// on a document that is correct.
  ImageProvider? resolveAssetImage(dynamic raw) {
    final resolvedValue = raw is String ? resolve<String>(raw) : raw;
    final ref = AssetRef.parse(resolvedValue);
    if (ref == null) return null;
    return assetResolver.imageProviderFor(ref);
  }

  /// Get resource subscribe handler
  Function(String, String)? get onResourceSubscribe =>
      engine?.onResourceSubscribe as Function(String, String)?;

  /// Get resource unsubscribe handler
  Function(String)? get onResourceUnsubscribe =>
      engine?.onResourceUnsubscribe as Function(String)?;

  /// Optional host-supplied callback for the resource `read` sub-action.
  /// Hosts that want `read` to behave as a true one-shot fetch — rather
  /// than re-using `subscribe` semantics — register this callback. It
  /// returns the resource payload directly; the runtime stores it at the
  /// declared binding without subscribing.
  Function(String uri, String binding)? get onResourceRead =>
      engine?.onResourceRead as Function(String, String)?;

  /// Optional host-supplied callback for the resource `list` sub-action.
  /// Hosts that want `list` to behave as a true directory query — rather
  /// than re-using `subscribe` semantics — register this callback. It
  /// returns a list of resource descriptors; the runtime stores the list
  /// at the declared binding without subscribing.
  Function(String uri, String binding)? get onResourceList =>
      engine?.onResourceList as Function(String, String)?;

  /// Format a value using a formatter
  String format(dynamic value, String? formatter) {
    if (formatter == null) return value.toString();

    // Handle common formatters
    switch (formatter) {
      case 'uppercase':
        return value.toString().toUpperCase();
      case 'lowercase':
        return value.toString().toLowerCase();
      case 'capitalize':
        final str = value.toString();
        if (str.isEmpty) return str;
        return str[0].toUpperCase() + str.substring(1).toLowerCase();
      case 'trim':
        return value.toString().trim();
      case 'currency':
        if (value is num) {
          return '\$${value.toStringAsFixed(2)}';
        }
        break;
      case 'percent':
        if (value is num) {
          return '${(value * 100).toStringAsFixed(1)}%';
        }
        break;
      case 'date':
        if (value is DateTime) {
          return '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
        }
        break;
      case 'time':
        if (value is DateTime) {
          return '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
        }
        break;
      case 'datetime':
        if (value is DateTime) {
          return '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')} '
              '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
        }
        break;
    }

    return value.toString();
  }

  /// Pick the form-factor-specific entry from a responsive map, or
  /// return null when [value] is not a responsive map. A map qualifies
  /// when **every** key is one of the canonical FormFactor labels
  /// (`compact` / `medium` / `expanded` / `large` / `extraLarge` /
  /// `embedded`) plus the optional `default`. Falls back to a smaller
  /// class when the active one is missing (extraLarge → large → expanded
  /// → medium → compact → default).
  ///
  /// **Opt-in**: factories that accept per-form-factor overrides should
  /// call this BEFORE other parsing. [resolve] does not auto-call it —
  /// theme tables (notably `theme.breakpoints`) share the same key
  /// shape and must not be collapsed.
  dynamic pickResponsive(Map value) => _pickResponsive(value);

  static bool _wantsScalar<T>() =>
      <T>[] is List<num?> || <T>[] is List<String?> || <T>[] is List<bool?>;

  dynamic _pickResponsive(Map value) {
    const ffKeys = {
      'compact',
      'medium',
      'expanded',
      'large',
      'extraLarge',
      'embedded',
    };
    // Strict detection: only treat as a responsive override map when
    // EVERY key is a FormFactor label (plus the optional `default`).
    // A map that mixes FF-shaped keys with arbitrary other fields (e.g.
    // a widget definition that happens to use `medium` as a value
    // somewhere) must not be auto-picked — that broke rendering before.
    final allowedKeys = {...ffKeys, 'default'};
    if (value.isEmpty) return null;
    final hasFf = value.keys.any((k) => ffKeys.contains(k));
    // `{default: 3}` alone is a responsive value too: §14.2.1 step 3 uses
    // `default` when no class key is present, which is every class here.
    final onlyDefault = value.length == 1 && value.containsKey('default');
    if (!hasFf && !onlyDefault) return null;
    final allKeysAllowed = value.keys.every((k) => allowedKeys.contains(k));
    if (!allKeysAllowed) return null;
    final ctx = liveBuildContext;
    final activeKey = ctx == null ? 'compact' : _formFactorKey(ctx);
    if (activeKey == 'embedded') {
      if (value.containsKey('embedded')) return value['embedded'];
      if (value.containsKey('compact')) return value['compact'];
      if (value.containsKey('default')) return value['default'];
      return null;
    }
    const order = ['extraLarge', 'large', 'expanded', 'medium', 'compact'];
    final start = order.indexOf(activeKey);
    if (start < 0) return value['default'];
    for (var i = start; i < order.length; i++) {
      final k = order[i];
      if (value.containsKey(k)) return value[k];
    }
    if (value.containsKey('default')) return value['default'];
    return null;
  }

  /// The form-factor label a responsive map is picked by.
  ///
  /// Through [FormFactor.of], which is the same answer the widgets use — so a
  /// `FormFactorScope` counts here too. Reading `MediaQuery` directly (what
  /// this used to do) meant the two disagreed: a host that pinned a view mode,
  /// or a player that flags `embedded`, changed how the widgets laid out while
  /// every `{compact: …, expanded: …}` value in the document went on being
  /// picked by the physical window width. `embedded` in particular could never
  /// be picked at all, because width alone never says it.
  String _formFactorKey(BuildContext context) => FormFactor.of(context).name;
}
