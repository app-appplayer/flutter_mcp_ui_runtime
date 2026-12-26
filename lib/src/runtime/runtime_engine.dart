import 'dart:async';

import 'host_surfaces.dart';
import '../i18n/i18n_manager.dart';
import '../assets/asset_resolver.dart';
import '../capabilities/media_registry.dart';
import '../capabilities/runtime_capabilities.dart';
import '../host/host_closing.dart';
import '../host/document_scope.dart';
import '../host/failure_reporter.dart';
import '../host/host_gate.dart';
import '../host/host_parts.dart';
import '../host/live_runs.dart';
import 'dart:convert';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' as core
    show DslRule, MCPUIDSLVersion, PermissionDeclarationProblem;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import '../renderer/render_context.dart';
import '../renderer/renderer.dart';
import 'lifecycle_manager.dart';
import 'service_registry.dart';
import 'cache_manager.dart';
import 'widget_registry.dart';
import 'default_widgets.dart';
import '../binding/binding_engine.dart';
import '../actions/action_handler.dart';
import '../state/state_manager.dart';
import '../entry/entry_context.dart';
import '../entry/entry_session.dart';
import '../services/navigation_service.dart';
import '../services/dialog_service.dart';
import '../services/notification_service.dart';
import '../notifications/notification_manager.dart';
import '../models/state_protection.dart';
import '../models/ui_definition.dart';
import '../models/app_metadata.dart';
import '../routing/route_manager.dart';
import 'background_service_manager.dart';
import '../theme/theme_manager.dart';
import '../utils/mcp_logger.dart';
import '../state/computed_manager.dart';
import '../channels/channel_manager.dart';
import '../channels/channel_wiring.dart';
import '../templates/template_registry.dart';
import '../responsive/responsive_resolver.dart';
import '../events/event_system.dart';
import '../offline/sync_manager.dart';
import '../offline/action_queue.dart';
import '../resources/resource_set.dart';
import '../offline/connectivity_manager.dart';
import '../offline/offline_queue.dart';
import '../plugins/plugin_system.dart';
import '../animations/animation_service.dart';
import '../permissions/permission_manager.dart';

/// The main runtime engine that manages the MCP UI Runtime lifecycle
/// and coordinates all runtime services.
class RuntimeEngine with ChangeNotifier {
  /// The navigator key for the `MaterialApp` this engine's document builds
  /// when it declares routes. One per engine — the key used to come from the
  /// `NavigationService` singleton, so two documents mounted at once put the
  /// same GlobalKey in two places and Flutter truncated the tree at the
  /// second: its page never appeared and the first was torn out of its
  /// parent. This is the collision the comment further down called "a
  /// separate refactor track"; it is what a second app on screen actually
  /// hits.
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  /// This engine's route observer — what feeds `onPause` / `onResume` for its
  /// pages. Per engine for the same reason as [navigatorKey], and one more:
  /// a `RouteObserver` may be attached to a single navigator at a time, so a
  /// shared one trips `observer.navigator == null` the moment a second
  /// document mounts.
  final RouteObserver<ModalRoute<void>> routeObserver =
      RouteObserver<ModalRoute<void>>();

  RuntimeEngine({
    this.enableDebugMode = kDebugMode,
    RenderInspector? widgetWrapper,
  })  : _widgetWrapper = widgetWrapper,
        _logger = MCPLogger('RuntimeEngine', enableLogging: enableDebugMode) {
    // Initialize core components in constructor so they're available immediately
    _initializeCoreComponents();
  }

  final bool enableDebugMode;
  final RenderInspector? _widgetWrapper;
  final MCPLogger _logger;

  // Core components
  late final LifecycleManager _lifecycleManager;
  late final ServiceRegistry _serviceRegistry;
  late final NotificationManager _notificationManager;
  late final CacheManager _cacheManager;
  late final BackgroundServiceManager _backgroundServiceManager;
  final ChannelManager _channelManager = ChannelManager();
  late final TemplateRegistry _templateRegistry;

  // v1.1 services
  late final ResponsiveResolver _responsiveResolver;
  late final EventBus _eventBus;
  late final ConnectivityManager _connectivityManager;
  late final OfflineQueue _offlineQueue;
  late final SyncManager _syncManager;
  late final ActionQueue _actionQueue;
  late final PluginManager _pluginManager;
  late final AnimationService _animationService;

  // Modern rendering system
  late final WidgetRegistry _widgetRegistry;
  late final BindingEngine _bindingEngine;
  late final ActionHandler _actionHandler;
  late final StateManager _stateManager;
  late final EntrySession _entrySession;

  /// Page an in-app open asked for, without the arrival an entry implies
  /// (so `entry.*` stays absent). Held across `_initializeV1Format`, which is where
  /// the route table finally exists.
  String? _launchRoute;
  late final Renderer _renderer;
  late final ThemeManager _themeManager;

  /// This document's translations and active locale (§12). The engine's own,
  /// not the process-wide `I18nManager.instance`: two documents open at once
  /// must not read each other's text or switch each other's language.
  final I18nManager _i18nManager = I18nManager.scoped();
  I18nManager get i18nManager => _i18nManager;

  /// Sets the active locale (§12.6). Every `{{i18n.*}}` binding re-resolves
  /// on the rebuild this triggers.
  void setLocale(String locale) => _i18nManager.setLocale(locale);

  /// The host's locale comes before every document's own choice, embedded
  /// documents included (§12.10) — the user's "use my language everywhere".
  void enforceHostLocale(bool enforce) =>
      _i18nManager.enforceHostLocale(enforce);

  /// The host's brightness comes before every document's mode, embedded
  /// documents included (05 §5.2.1) — the user's "use my brightness
  /// everywhere".
  void enforceHostBrightness(bool enforce) =>
      _themeManager.enforceHostBrightness(enforce);

  /// The active locale, in the document's spelling.
  String get locale => _i18nManager.currentLocale;

  /// Tear-off of [notifyListeners] registered on [_themeManager] in
  /// `initialize()` so ThemeManager mutations forward to engine
  /// listeners. Held here so `destroy()` can pass the exact same
  /// reference to `removeListener` — avoids the singleton-listener
  /// leak that would otherwise outlive a destroyed engine.
  VoidCallback? _themeListener;
  late final ComputedManager _computedManager;

  // Public getters for page rendering
  Renderer get renderer => _renderer;
  StateManager get stateManager => _stateManager;

  /// Entry and identity this runtime was opened under.
  /// Always present; empty until a host adopts an entry or an identity.
  EntrySession get entrySession => _entrySession;
  CacheManager get cacheManager => _cacheManager;
  BindingEngine get bindingEngine => _bindingEngine;
  ActionHandler get actionHandler => _actionHandler;
  ThemeManager get themeManager => _themeManager;
  ChannelManager get channelManager => _channelManager;
  TemplateRegistry get templateRegistry => _templateRegistry;
  LifecycleManager get lifecycle => _lifecycleManager;
  ResponsiveResolver get responsiveResolver => _responsiveResolver;
  EventBus get eventBus => _eventBus;
  ConnectivityManager get connectivityManager => _connectivityManager;
  OfflineQueue get offlineQueue => _offlineQueue;
  SyncManager get syncManager => _syncManager;

  /// The actions of the documents that wait for the network (15 §15.2).
  ActionQueue get actionQueue => _actionQueue;
  PluginManager get pluginManager => _pluginManager;
  AnimationService get animationService => _animationService;

  /// Permission manager for runtime permission checks
  PermissionManager? get permissionManager => _actionHandler.permissionManager;
  BackgroundServiceManager get backgroundServiceManager =>
      _backgroundServiceManager;
  ComputedManager get computedManager => _computedManager;

  // Runtime state
  bool _isInitialized = false;
  bool _isReady = false;
  Map<String, dynamic>? _runtimeConfig;
  Map<String, dynamic>? _uiDefinition;

  // Application support
  UIDefinition? _parsedUIDefinition;
  ApplicationDefinition? _applicationDefinition;
  RouteManager? _routeManager;
  Function(String)? _pageLoader;

  // App metadata: cached snapshot exposed as a ValueListenable.
  // Populated during `initialize` from the parsed ApplicationDefinition
  // and replaced when `ui://app/info` notifies a change.
  final ValueNotifier<DslAppMetadata?> _appMetadataNotifier =
      ValueNotifier<DslAppMetadata?>(null);

  // Resource handlers
  Function(String, String)? _onResourceSubscribe;
  Function(String)? _onResourceUnsubscribe;

  // Separate one-shot `read` / `list` callbacks. Optional;
  // when null, the runtime falls back to `_onResourceSubscribe` for
  // backward compatibility with existing host implementations.
  Function(String, String)? _onResourceRead;
  Function(String, String)? _onResourceList;

  /// Permission handler for custom permission prompts
  Function? permissionHandler;

  // Resource subscription tracking
  final Map<String, String> _resourceSubscriptions = {}; // URI -> binding

  /// Where a resource action ran, by its `uri` and `binding`, when that is
  /// not the application's state: what the host reads for it is written
  /// there (04 §4.5).
  final Map<(String, String), StateManager> _resourcePlaces = {};

  /// Notes that the resource action on [uri] with [binding] ran in [state].
  void noteResourcePlace(String uri, String binding, StateManager state) {
    _resourcePlaces
        .removeWhere((_, place) => place is PageState && place.isGone);
    if (identical(state, _stateManager)) {
      _resourcePlaces.remove((uri, binding));
    } else {
      _resourcePlaces[(uri, binding)] = state;
    }
  }

  /// Writes what the host read of [uri] at [binding], in the place the
  /// action that asked for it ran in; a page that was unmounted since takes
  /// nothing.
  void writeResource(String uri, String binding, Object? value) =>
      (_resourcePlaces[(uri, binding)] ?? _stateManager)
          .write(binding, value, source: 'subscription');

  /// The DSL version of the place each subscription was made in.
  final Map<String, String?> _resourceVersions = {};

  /// Notes the DSL version of the document that subscribed to [uri].
  void noteResourceVersion(String uri, String? dslVersion) =>
      _resourceVersions[uri] = dslVersion;

  /// For a document below the version of `resourcePayloadOnly`
  /// (01 §1.7.5.1): a change of a subscribed resource adds one to
  /// `notificationCount` where state holds an integer of that name.
  void countResourceChange(String uri, [String? dslVersion]) {
    final version = dslVersion ??
        (_resourceVersions.containsKey(uri)
            ? _resourceVersions[uri]
            : _actionHandler.documentScope.dslVersion);
    if (core.DslRule.resourcePayloadOnly.holds(version)) return;
    final count = _stateManager.get<dynamic>('notificationCount');
    if (count is int) {
      _stateManager.set('notificationCount', count + 1,
          source: 'subscription');
    }
  }

  static const Object _notApplied = Object();

  /// What text content stands for (04 §4.5): the value its JSON holds where
  /// it parses, else the text itself. Text the server names JSON that does
  /// not parse is [_notApplied].
  static Object? _textContent(Object? text, Object? mimeType) {
    if (text is! String) return text;
    try {
      return jsonDecode(text);
    } on FormatException {
      return _namesJson(mimeType) ? _notApplied : text;
    }
  }

  static bool _namesJson(Object? mimeType) {
    if (mimeType is! String) return false;
    final type = mimeType.split(';').first.trim().toLowerCase();
    return type == 'application/json' || type.endsWith('+json');
  }

  StateManager _stateOf(String uri) =>
      _resourcePlaces[(uri, _resourceSubscriptions[uri] ?? '')] ??
      _stateManager;

  // Getters
  bool get isInitialized => _isInitialized;
  bool get isReady => _isReady;
  ServiceRegistry get services => _serviceRegistry;
  NotificationManager get notifications => _notificationManager;
  CacheManager get cache => _cacheManager;
  Map<String, dynamic>? get runtimeConfig => _runtimeConfig;
  Map<String, dynamic>? get uiDefinition => _uiDefinition;
  UIDefinition? get parsedUIDefinition => _parsedUIDefinition;
  ApplicationDefinition? get applicationDefinition => _applicationDefinition;
  RouteManager? get routeManager => _routeManager;
  bool get isApplication => _applicationDefinition != null;
  WidgetRegistry get widgetRegistry => _widgetRegistry;

  /// Observable snapshot of the current application metadata
  /// (bundle metadata). `value` is null before `initialize` completes and
  /// whenever the runtime holds a non-application (page-only) DSL.
  /// Listeners fire whenever the cache is replaced — for example
  /// when `ui://app/info` emits a resource-update notification.
  ValueListenable<DslAppMetadata?> get appMetadata => _appMetadataNotifier;

  // Resource handler getters
  Function(String, String)? get onResourceSubscribe => _onResourceSubscribe;
  Function(String)? get onResourceUnsubscribe => _onResourceUnsubscribe;

  /// Optional one-shot `read` callback. Null when the host did
  /// not register one; callers fall back to `onResourceSubscribe`.
  Function(String, String)? get onResourceRead => _onResourceRead;

  /// Asset resolution for every slot typed `AssetRef`.
  ///
  /// Defaults to [AssetResolver.builtin], which serves the forms needing no
  /// injected capability, so a host that wires nothing keeps the behaviour it
  /// had before this seam existed. A host wires `bundle://`, `client://`, and
  /// origin-served assets by supplying readers — and only then may the
  /// runtime declare those forms.
  AssetResolver assetResolver = AssetResolver.builtin;

  /// Behaviours this runtime can actually perform: sound, media
  /// decoding, a web engine, a tile source. Wired by the host exactly as
  /// [assetResolver] is. The default is [RuntimeCapabilities.none] — a runtime
  /// that performs none of them and says so, which is conformant; drawing a
  /// facsimile instead is not.
  RuntimeCapabilities get capabilities => _capabilities;
  set capabilities(RuntimeCapabilities value) {
    _capabilities = value;
    _followRevocations();
    _followDeviceFacts();
    if (_isInitialized) _followConnectivity();
    if (value.resources != null) _actionHandler.resources?.portSupplied();
  }

  Listenable? _followedFacts;

  /// Follows the changes the host's device facts report, so that what a
  /// document shows of `client.*` (08 §8.5) is what the host holds now.
  void _followDeviceFacts() {
    final changes = _capabilities.deviceFacts?.changes;
    if (identical(changes, _followedFacts)) return;
    final resolver = _bindingEngine.clientBindingResolver;
    _followedFacts?.removeListener(resolver.hostChanged);
    _followedFacts = changes;
    changes?.addListener(resolver.hostChanged);
    resolver.hostChanged();
  }

  void _unfollowDeviceFacts() {
    _followedFacts
        ?.removeListener(_bindingEngine.clientBindingResolver.hostChanged);
    _followedFacts = null;
    _bindingEngine.clientBindingResolver.forgetResults();
  }

  RuntimeCapabilities _capabilities = RuntimeCapabilities.none;

  PermissionPort? _revocationsOf;
  StreamSubscription<PermissionRevoked>? _revocations;

  /// Follows the revocations of the host's permission part from the moment
  /// the part is set, whether or not the document ever reads a status.
  void _followRevocations() {
    final port = _capabilities.permissions;
    if (identical(port, _revocationsOf)) return;
    _revocations?.cancel();
    _revocationsOf = port;
    _revocations = port?.revocations.listen(_onPermissionRevoked);
  }

  /// Not waited for: a teardown happens in the turn it is asked for.
  void _unfollowRevocations() {
    unawaited(_revocations?.cancel());
    _revocations = null;
    _revocationsOf = null;
  }

  /// Ends what runs under a revoked permission (08 §8.7). The
  /// signal is the host's, whoever revoked — the document's own action, the
  /// host's settings screen, another runtime of the same server — and it
  /// holds whether or not this document declares the category. A grant
  /// given afterwards for one target stops nothing.
  void _onPermissionRevoked(PermissionRevoked revoked) =>
      _actionHandler.runs.endRevoked(revoked);

  bool _channelsWait = false;

  /// Starts the document's own channels that start on their own, once. A
  /// host with a permission part hears of the page they start on first, so
  /// what the declaration asks for up front is asked before they need it
  /// (08 §8.4.4).
  void startDeclaredChannels() {
    if (!_channelsWait) return;
    _channelsWait = false;
    _channelManager
        .startDeclared(_parsedUIDefinition?.channels?.keys ?? const []);
  }

  /// Connectivity as `(status, type)` words for `{{client.network.*}}`: the
  /// host's connectivity part where there is one, else what the host
  /// reported to [connectivityManager]; null where nothing is known.
  /// Tells the host a page opened, with the declaration in effect on it
  /// (spec 06 §6.6.3), so a host that asks up front has its moment. The
  /// runtime does nothing with the declaration itself.
  void notifyPageOpened(DocumentScope page, BuildContext context) {
    capabilities.permissions?.pageOpened(HostGate.requestOf(HostOperation(
      'page.open',
      scope: page,
      surface: context,
      userInitiated: false,
      awaited: _actionHandler.runs.awaitedIn(page),
    )));
  }

  ValueListenable<ConnectivityState>? _followedConnectivity;

  /// Follows the host's connectivity part, where there is one, so the
  /// offline queue and sync see what the host sees (spec 15 §15.1).
  void _followConnectivity() {
    final state = capabilities.connectivity?.state;
    if (identical(state, _followedConnectivity)) return;
    _followedConnectivity?.removeListener(_onHostConnectivity);
    _followedConnectivity = state;
    if (state == null) return;
    state.addListener(_onHostConnectivity);
    _onHostConnectivity();
  }

  void _onHostConnectivity() {
    final state = _followedConnectivity?.value;
    if (state == null) return;
    _connectivityManager.updateStatus(
      !state.online
          ? NetworkStatus.offline
          : state.slow
              ? NetworkStatus.slow
              : NetworkStatus.online,
      type: switch (state.networkType) {
        'wifi' => NetworkType.wifi,
        'cellular' => NetworkType.cellular,
        'ethernet' => NetworkType.ethernet,
        'vpn' => NetworkType.vpn,
        'none' => NetworkType.none,
        _ => null,
      },
    );
  }

  /// The connectivity last told to the documents.
  (String, String)? _toldConnectivity;

  void _onConnectivity() {
    _bindingEngine.clientBindingResolver.hostChanged();
    _actionQueue.networkChanged();
    final before = _toldConnectivity;
    final now = _connectivityWords();
    _toldConnectivity = now;
    // The first report is where it stands, not a change.
    if (before == null || now == null || before == now) return;
    _actionHandler.events.announce(
        'connectivityChange', {'status': now.$1, 'type': now.$2});
  }

  (String, String)? _connectivityWords() {
    final port = capabilities.connectivity;
    if (port != null) {
      final state = port.state.value;
      return (
        !state.online ? 'offline' : (state.slow ? 'slow' : 'online'),
        state.networkType ?? (state.online ? 'unknown' : 'none'),
      );
    }
    return switch (_connectivityManager.status) {
      NetworkStatus.unknown => null,
      final status => (status.name, _connectivityManager.type.name),
    };
  }

  /// Mounted media players, addressed by the `id` their document gave them
  /// for media actions. Lives on the engine because a media action runs from the action
  /// handler, which has no widget to search from.
  final MediaRegistry mediaRegistry = MediaRegistry();

  /// Optional one-shot `list` callback. Null when the host did
  /// not register one; callers fall back to `onResourceSubscribe`.
  Function(String, String)? get onResourceList => _onResourceList;

  // Set resource handlers
  void setResourceHandlers({
    Function(String, String)? onResourceSubscribe,
    Function(String)? onResourceUnsubscribe,
    Function(String, String)? onResourceRead,
    Function(String, String)? onResourceList,
  }) {
    _onResourceSubscribe = onResourceSubscribe;
    _onResourceUnsubscribe = onResourceUnsubscribe;
    _onResourceRead = onResourceRead;
    _onResourceList = onResourceList;
  }

  // Register a resource subscription
  void registerResourceSubscription(String uri, String binding,
      {StateManager? state}) {
    _resourceSubscriptions[uri] = binding;
    // A host that registers what an action already registered names no
    // place, and the action's stands.
    if (state != null) noteResourcePlace(uri, binding, state);
    _logger.debug('Registered subscription: $uri -> $binding');
  }

  // Unregister a resource subscription
  void unregisterResourceSubscription(String uri) {
    final binding = _resourceSubscriptions.remove(uri);
    if (binding != null) _resourcePlaces.remove((uri, binding));
    if (binding != null) {
      _logger.debug('Unregistered subscription: $uri -> $binding');
    }
  }

  // Get binding for a URI
  String? getBindingForUri(String uri) {
    return _resourceSubscriptions[uri];
  }

  // Handle resource notification from MCP.
  //
  // The raw `content` payload is stored verbatim at the subscribed binding.
  // The previous heuristic that unwrapped `content[binding]` when the
  // content happened to contain a field matching the binding name was
  // outside the resource contract — it conflated authored payload shape with binding
  // path semantics. Hosts must shape the resource payload so the runtime
  // can store it as-is at the declared binding path.
  void handleResourceNotification(String uri, Map<String, dynamic> data) {
    _logger.debug('=== RUNTIME NOTIFICATION ===');
    _logger.debug('URI: $uri');
    _logger.debug('Subscriptions: $_resourceSubscriptions');

    // Find the binding for this URI
    final binding = getBindingForUri(uri);
    _logger.debug('Binding found: $binding');

    if (binding != null) {
      // Store the raw content at the subscribed binding.
      final content = data['content'];

      if (content != null) {
        _logger.debug('Updating state: $binding = $content');
        _stateOf(uri).write(binding, content, source: 'subscription');
        _logger.debug('State updated via StateManager listener');
      } else {
        _logger.warning('No content in notification data');
      }
    } else {
      _logger.warning('No binding found for URI: $uri');
    }
    _logger.debug('=== RUNTIME NOTIFICATION END ===');
  }

  /// Initializes the runtime engine with the provided configuration
  Future<void> initialize({
    required Map<String, dynamic> definition,
    RenderContext? context,
    bool useCache = true,
    Function(String)? pageLoader,
    EntryContext? entry,
    IdentityContext? identity,
    String? launchRoute,
  }) async {
    if (_isInitialized) {
      throw StateError('Runtime engine is already initialized');
    }

    try {
      if (enableDebugMode) {
        _logger.info('Initializing...');
      }

      // Try to load from cache if enabled
      Map<String, dynamic> finalDefinition = definition;
      if (useCache) {
        final cachedApp = await _tryLoadFromCache(definition);
        if (cachedApp != null) {
          finalDefinition = cachedApp;
        }
      }

      // Adopt the entry before anything reads it: the route manager below
      // takes its launch route from here, and bindings resolve against it.
      _followConnectivity();
      _followDeviceFacts();
      _launchRoute = launchRoute;
      if (entry != null) _entrySession.adoptEntry(entry);
      if (identity != null) _entrySession.adoptIdentity(identity);
      _entrySession.publish();

      // Store page loader if provided
      _pageLoader = pageLoader;

      // Initialize with the definition
      await _initializeWithDefinition(finalDefinition, context);

      // The cached state goes on TOP of the definition's initial state: what
      // the definition declares is where a first run starts, what the cache
      // holds is where this user actually was.
      final pending = _pendingCachedState;
      _pendingCachedState = null;
      if (pending != null) {
        pending.forEach(_stateManager.set);
      }

      // Cache the app after successful initialization
      if (useCache) {
        await _cacheApp(finalDefinition);
      }

      _isInitialized = true;

      if (enableDebugMode) {
        _logger.info('Initialization complete');
      }

      // onReady is fired from the mounting widget (MCPRuntimeWidget /
      // _DashboardHost) after resource / tool / brightness handlers are
      // registered. Firing here would run onReady's resource.subscribe
      // before handlers exist → silently dropped subscription.
    } catch (error, stackTrace) {
      if (enableDebugMode) {
        _logger.error('Initialization failed', error, stackTrace);
      }
      reportRejected(definition, error, stackTrace);
      rethrow;
    }
  }

  /// Initializes with the MCP runtime definition
  Future<void> _initializeWithDefinition(
    Map<String, dynamic> definition,
    RenderContext? context,
  ) async {
    // Check if this is a new v1.0 format (application or page)
    // Accept 'screen' as alias for 'page' per design spec
    if (definition['type'] == 'screen') {
      final normalized = Map<String, dynamic>.from(definition);
      normalized['type'] = 'page';
      await _initializeV1Format(normalized, context);
      return;
    }
    if (definition['type'] == 'application' || definition['type'] == 'page') {
      await _initializeV1Format(definition, context);
      return;
    }

    // v1.0 spec only supports application or page types
    throw ArgumentError('Definition must be a valid application or page type');
  }

  /// Initializes with v1.0 format (application or page)
  Future<void> _initializeV1Format(
    Map<String, dynamic> definition,
    RenderContext? context,
  ) async {
    // Parse UI definition
    _parsedUIDefinition = UIDefinition.fromJson(definition);
    _actionHandler.dslVersion = _parsedUIDefinition!.dslVersion;
    _actionHandler.clientHandler.stateProtection =
        StateProtection.of(definition['security']);
    reportDeclarationProblems(_parsedUIDefinition!.permissionProblems);

    // A declared `version` that is not a DSL version is reported, never
    // rejected (spec §1.7.1 · §1.7.5); the document opens as `1.0`.
    final declared = definition['version'];
    if (declared != null &&
        (declared is! String ||
            !core.MCPUIDSLVersion.isCompatible(declared.trim()))) {
      _logger.warning(
          'version "$declared" is not a DSL version this runtime implements; '
          'resolved as ${_parsedUIDefinition!.dslVersion} (spec §1.7.1). '
          'An application release number belongs in ui://app/info.');
    }

    // Store the appropriate UI definition based on type
    if (_parsedUIDefinition!.type == UIDefinitionType.page) {
      // For page type, store the full definition but extract content for rendering
      _uiDefinition = definition;
    } else {
      // For application type and others, store the raw definition
      _uiDefinition = definition;
    }

    // Apply sandbox configuration from definition if present
    final sandboxConfig = definition['sandbox'] as Map<String, dynamic>?;
    if (sandboxConfig != null) {
      _bindingEngine.sandbox = ExpressionSandbox.fromJson(sandboxConfig);
    }

    // Set the state manager in theme manager for custom theme values
    _themeManager.setStateManager(_stateManager);
    // A bound `i18n.locale` (`{{app.language}}`) reads the same state.
    _i18nManager.setStateManager(_stateManager);

    // Set up state change forwarding to trigger UI rebuilds
    _stateManager.addListener(() {
      _logger.debug('StateManager change detected, forwarding to UI...');
      notifyListeners(); // Forward state changes to UI
    });

    // Forward ThemeManager mutations to engine listeners so the
    // outer `AnimatedBuilder(animation: engine)` in `MCPRuntimeWidget`
    // rebuilds whenever `setTheme` / `setThemeDefinition` /
    // `setThemeMode` / `setHostBrightness` / `applyOverride` fire.
    // The document must re-render on
    // theme change; this wire is the engine's contribution. Hosts that
    // want to suppress / gate the propagation can do so on their own
    // side (e.g. active-tab gate in the host shell) — the package
    // ships the spec-conformant default and the host decides whether
    // to consume it. The named tear-off (`_themeListener =
    // notifyListeners`) is held on the engine so `destroy()` can
    // `removeListener` cleanly; ThemeManager is process-singleton, so
    // an unreleased listener would outlive a destroyed engine and
    // fire `notifyListeners` on a disposed receiver. The cross-tab
    // render thrash that motivated a brief disable
    // earlier
    // is rooted in `NavigationService` singleton + multi-instance
    // `MaterialApp(navigatorKey: …)` collision — a separate refactor
    // (removing the runtime singletons,
    // not this forwarder). Suppressing this forwarder is the wrong fix; doing so
    // breaks `setHostBrightness` mode toggles (host bridge alone has
    // no path to engine.notifyListeners), which is far more critical
    // than a tab-swap thrash window.
    _themeListener = notifyListeners;
    _themeManager.addListener(_themeListener!);

    // A locale change re-renders the document (§12.6). The manager is this
    // engine's own, so the listener goes with it on destroy.
    _i18nManager.addListener(notifyListeners);

    // Register all default widgets
    DefaultWidgets.registerAll(_widgetRegistry);

    // Register DSL-supplied templates so the `use` widget can resolve
    // `{ "type": "use", "template": "<name>" }` references at render
    // time. Application-root definitions land in TemplateScope.application
    // (visible to every page), standalone page definitions land in
    // TemplateScope.screen (cleared on page switch).
    //
    // Per the DSL spec a template entry MUST carry a `content` widget tree;
    // entries without it are malformed and skipped (no legacy aliases).
    final templatesBlock = definition['templates'];
    if (templatesBlock is Map) {
      final scope = _parsedUIDefinition!.type == UIDefinitionType.page
          ? TemplateScope.screen
          : TemplateScope.application;
      templatesBlock.forEach((name, entry) {
        if (name is! String ||
            entry is! Map<String, dynamic> ||
            entry['content'] is! Map<String, dynamic>) {
          return;
        }
        _templateRegistry.registerScoped(name, entry, scope: scope);
      });
    }

    // Create modern renderer
    _renderer = Renderer(
      widgetRegistry: _widgetRegistry,
      bindingEngine: _bindingEngine,
      actionHandler: _actionHandler,
      stateManager: _stateManager,
      engine: this,
      widgetWrapper: _widgetWrapper,
    )
      ..i18nManager = _i18nManager
      ..themeManager = _themeManager;

    // Register core services
    await _registerCoreServices();

    // Wire ChannelManager to ActionHandler unconditionally. Channels may
    // be declared either at application root or at page scope; either way
    // the dispatch path (ChannelActionExecutor.channelManager) needs the
    // manager reference, so the wire-up is a one-time infrastructure step
    // rather than a feature-gated concern.
    _actionHandler.setChannelManager(_channelManager);
    _bindingEngine.channelBindingResolver.setChannelManager(_channelManager);
    _channelManager.onChanged = () => _bindingEngine.changed('channels');

    // A channel that reaches outside the runtime starts through a host part
    // (06 §6.6.3).
    _channelManager.capabilitiesSource = () => capabilities;

    // `{{permissions.<name>.status}}` is the host's word (08 §8.4.5): the
    // runtime hands the host the declaration in effect and reads the status
    // back. With no permission part the status is `unavailable`.
    _bindingEngine.permissionBindingResolver.statusSource =
        (permission, scope) =>
            _actionHandler.permissionPort?.statusOf(permission, scope) ??
            'unavailable';

    // A status that changes outside a state write — a grant given in a
    // prompt, a decision read back from the store — redraws what shows it.
    _actionHandler.permissionStatusRevision
      ..removeListener(_onPermissionStatusChanged)
      ..addListener(_onPermissionStatusChanged);
    _followRevocations();

    // v1.1: Wire permissions config to ActionHandler for client actions
    if (_parsedUIDefinition!.permissions != null) {
      _actionHandler.setPermissionsConfig(_parsedUIDefinition!.permissions);

      // Wire system.info permission to ClientBindingResolver for env bindings
      _bindingEngine.clientBindingResolver.setSystemInfoPermission(
        _parsedUIDefinition!.permissions!.systemInfo == true,
      );
    }

    // Channels may be declared on the application or on a page; both are
    // looked up in the manager, so both report the same way.
    wireChannels(_channelManager, () => _renderer.createRootContext(null));

    // They are there from here on. They start once the state they read is
    // seeded and the host has heard of the page ([startDeclaredChannels]).
    _channelManager.declareChannels(_parsedUIDefinition!.channels);
    _channelsWait = true;

    // Set up lifecycle manager with action handler and render context
    final rootContext = _renderer.createRootContext(null);
    _lifecycleManager.setActionHandler(_actionHandler, rootContext);

    // Handle application type
    if (_parsedUIDefinition!.type == UIDefinitionType.application) {
      if (_pageLoader == null) {
        throw ArgumentError('Page loader is required for application type');
      }

      _applicationDefinition =
          ApplicationDefinition.fromUIDefinition(_parsedUIDefinition!);

      // Seed the metadata cache from the DSL root.
      if (_applicationDefinition!.metadata != null) {
        _appMetadataNotifier.value = _applicationDefinition!.metadata;
      }

      // Create route manager. The entry's route (when it named one) becomes
      // this runtime's initial route — that is what puts a scan on the page it
      // asked for instead of the app's home.
      _routeManager = RouteManager(
        appDefinition: _applicationDefinition!,
        pageLoader: _pageLoader!,
        runtimeEngine: this,
        // An entry's route and a plain launch route are the same request —
        // "open on this page". They differ only in where they came from, and
        // an entry that names one wins because it is the more specific fact.
        launchRoute: _entrySession.entry?.route ?? _launchRoute,
      );

      // The document's `i18n` block (§12.1). The host's languages, in its
      // order of preference, choose the first locale when the document
      // carries one of them (§12.6); otherwise `defaultLocale` does.
      final i18n = definition['i18n'];
      if (i18n is Map) {
        await _i18nManager.loadDefinition(
          Map<String, dynamic>.from(i18n),
          preferredLocales: WidgetsBinding.instance.platformDispatcher.locales
              .map((locale) => locale.toLanguageTag())
              .toList(),
        );
      }

      // Initialize theme from application definition
      if (_applicationDefinition!.theme != null) {
        _themeManager.setTheme(_applicationDefinition!.theme!);
      }

      // Check for theme in runtime.services.theme (MCP UI DSL standard location)
      final runtimeServices = definition['runtime']?['services'];
      if (runtimeServices != null && runtimeServices['theme'] != null) {
        _logger.debug('Setting theme from runtime.services.theme');
        _themeManager
            .setTheme(runtimeServices['theme'] as Map<String, dynamic>);
      }

      // Initialize global app state
      if (_applicationDefinition!.initialState != null) {
        _stateManager.setState(_applicationDefinition!.initialState!);
        _logger.debug(
            'Initialized app state in StateManager with ${_applicationDefinition!.initialState!.length} keys');
      }

      _initializeDeclaredStateExtras(_parsedUIDefinition!.state);

      // Initialize services from application definition
      if (_applicationDefinition!.servicesDefinition != null) {
        await _initializeServicesV1(
            _applicationDefinition!.servicesDefinition!);

        // Start background services
        if (_applicationDefinition!.servicesDefinition!.backgroundServices !=
            null) {
          await _startBackgroundServices(
              _applicationDefinition!.servicesDefinition!.backgroundServices!);
        }
      }

      _actionQueue.config =
          SyncConfig.fromJson(_parsedUIDefinition!.properties['sync']);

      // Set runtime config for lifecycle compatibility
      _runtimeConfig = {
        'lifecycle': _applicationDefinition!.lifecycleDefinition != null
            ? _lifecycleToJson(_applicationDefinition!.lifecycleDefinition!)
            : null,
        'services': _applicationDefinition!.servicesDefinition != null
            ? _servicesToJson(_applicationDefinition!.servicesDefinition!)
            : null,
      };
    } else {
      // Handle page type
      final pageDefinition =
          PageDefinition.fromUIDefinition(_parsedUIDefinition!);

      // Initialize state from page definition (state.initial format)
      if (pageDefinition.initialState != null &&
          pageDefinition.initialState!.isNotEmpty) {
        _stateManager.initialize(pageDefinition.initialState!);
        _logger.debug('Page state initialized from state.initial');
      }

      _initializeDeclaredStateExtras(_parsedUIDefinition!.state);

      // Initialize services from page runtime definition if present
      final runtimeServices =
          definition['runtime']?['services'] as Map<String, dynamic>?;
      if (runtimeServices != null) {
        // Initialize state if present (overrides state.initial)
        final stateConfig = runtimeServices['state'] as Map<String, dynamic>?;
        if (stateConfig != null && stateConfig['initialState'] != null) {
          final initialState =
              stateConfig['initialState'] as Map<String, dynamic>;

          // Initialize StateManager directly (this is what the renderer uses)
          _stateManager.initialize(initialState);

          _logger.debug('Page state initialized from runtime services');
        }
      }

      // Set runtime config for lifecycle compatibility
      _runtimeConfig = {
        'lifecycle': pageDefinition.lifecycleDefinition != null
            ? _lifecycleToJson(pageDefinition.lifecycleDefinition!)
            : null,
        'services': runtimeServices,
      };
    }

    // A host with no permission part hears of no page.
    if (capabilities.permissions == null) startDeclaredChannels();

    // Execute lifecycle hooks
    final lifecycle = _parsedUIDefinition!.type == UIDefinitionType.application
        ? _applicationDefinition?.lifecycleDefinition
        : (_parsedUIDefinition!.type == UIDefinitionType.page
            ? PageDefinition.fromUIDefinition(_parsedUIDefinition!)
                .lifecycleDefinition
            : null);

    if (lifecycle != null && lifecycle.onInit != null) {
      await _lifecycleManager.executeLifecycleHooks(
        LifecycleEvent.initialize,
        lifecycle.onInit!,
      );
    }
  }

  /// Initialize services for v1.0 format
  Future<void> _initializeServicesV1(ServicesDefinition services) async {
    // Initialize state
    if (services.state != null) {
      final initialState =
          services.state!['initialState'] as Map<String, dynamic>?;
      if (initialState != null) {
        _stateManager.setState(initialState);
        _logger.debug('Initialized service state in StateManager');
      }

      // Set up computed properties
      final computed = services.state!['computed'] as Map<String, dynamic>?;
      if (computed != null) {
        _initializeComputedProperties(computed);
      }

      // Set up watchers
      final watchers = services.state!['watchers'] as List<dynamic>?;
      if (watchers != null) {
        _initializeWatchers(watchers);
      }
    }

    // Initialize navigation service
    if (services.navigation != null) {
      final navService = _serviceRegistry.get<NavigationService>('navigation');
      if (navService != null) {
        // TODO: Configure navigation service
      }
    }

    // Initialize other services...
  }

  /// Start background services
  Future<void> _startBackgroundServices(
      Map<String, dynamic> servicesConfig) async {
    final services = <String, BackgroundServiceDefinition>{};

    for (final entry in servicesConfig.entries) {
      final serviceId = entry.key;
      final serviceConfig = entry.value as Map<String, dynamic>;

      try {
        final serviceDef =
            BackgroundServiceDefinition.fromJson(serviceId, serviceConfig);
        services[serviceId] = serviceDef;
      } catch (error) {
        if (enableDebugMode) {
          _logger.error('Error parsing background service "$serviceId"', error);
        }
      }
    }

    if (services.isNotEmpty) {
      await _backgroundServiceManager.startServices(services);
    }
  }

  /// Public getter for NavigationService
  NavigationService? get navigationService =>
      _serviceRegistry.get<NavigationService>('navigation');

  /// Loads a page by route using the registered page loader.
  ///
  /// Executes lifecycle hooks in the correct order:
  /// 1. onLeave hooks of the current page
  /// 2. onDestroy hooks of the current page
  /// 3. Load the new page
  /// 4. Initialize page state
  /// 5. onEnter hooks of the new page
  /// 6. onInit hooks of the new page
  Future<void> loadPage(String route) async {
    if (_pageLoader == null) {
      throw StateError('No page loader registered. Cannot load page: $route');
    }

    _logger.debug('Loading page for route: $route');

    // Teardown of the outgoing page is NOT done here.
    //
    // The widget that mounted the page owns its unmount: it fires
    // onUnmount → onDestroy from `dispose`, which is the moment the page
    // actually leaves the tree. Running them here as well fired the same
    // hooks two and three times over — an unsubscribe hook then tried to
    // release a subscription that was already gone. (These used to be the
    // separate `onLeave` hook, which is why the overlap was invisible until
    // it was folded onto `onUnmount`, its spec name.)

    // Load the new page
    await _pageLoader!(route);

    // Step 4-6: State initialization, onEnter and onInit hooks are executed
    // by the page loader callback (which calls initialize on the new page)
    // onEnter is wired in page_state_scope.dart _initializePage()
  }

  /// Handles MCP notification for resource updates
  void handleNotification(String uri, Map<String, dynamic> data) {
    _logger.debug(
        'RuntimeEngine handling notification for URI: $uri with data: $data');

    // Forward to notification manager for additional processing
    // Notification manager is initialized during runtime setup

    // Update state based on notification (source = 'subscription').
    final binding = data['binding'] as String?;
    if (binding != null) {
      final value = data['value'];
      _logger.debug('Updating binding $binding with value: $value');
      _stateOf(uri).write(binding, value, source: 'subscription');
    }
  }

  /// Handles MCP notification with automatic mode detection
  /// Supports both standard (URI only) and extended (URI + content) modes
  Future<void> handleMCPNotification(
    Map<String, dynamic> params, {
    Function(String)? resourceReader,
  }) async {
    _logger.debug('=== MCP NOTIFICATION ===');
    _logger.debug('Params: $params');

    final uri = params['uri'] as String?;
    if (uri == null) {
      _logger.warning('No URI in notification params');
      return;
    }

    // Well-known `ui://app/info` updates feed the appMetadata cache
    // (same shape as the metadata block). Handled independently of DSL-declared bindings so
    // embedders see new icon / publisher / timestamps without the
    // author having to declare the resource in the page.
    if (uri == 'ui://app/info') {
      await _refreshDslAppMetadataFromNotification(params,
          resourceReader: resourceReader);
      return;
    }

    // Find binding for this URI
    final binding = getBindingForUri(uri);
    if (binding == null) {
      _logger.warning('No binding found for URI: $uri');
      return;
    }

    _logger.debug('Binding found: $binding');

    // Store the resource payload at the subscribed binding as-is.
    // The previous heuristic that unwrapped `content[binding]` when the
    // content happened to contain a field matching the binding name was
    // outside the resource contract. Hosts must shape the resource payload so the
    // runtime can store it as-is at the declared binding path.

    // Check if content is included (extended mode)
    if (params.containsKey('content')) {
      // Extended mode: content included in notification
      _logger.debug('Extended mode detected - using content from notification');

      final contentData = params['content'];
      _logger.debug('Content data type: ${contentData.runtimeType}');
      _logger.debug('Content data: $contentData');

      if (contentData is Map<String, dynamic>) {
        // ResourceContentInfo wrapper: `{ text: <json>, ... }`. Parse the
        // inner JSON and store the parsed value at the binding.
        if (contentData.containsKey('text')) {
          final text = contentData['text'] as String?;
          if (text != null) {
            final payload = _textContent(text, contentData['mimeType']);
            if (!identical(payload, _notApplied)) {
              _logger.debug('Updating state: $binding = $payload');
              _stateOf(uri).write(binding, payload, source: 'subscription');
            }
          }
        } else {
          // Direct content (no text wrapper) — store as-is.
          _logger.debug('Updating state: $binding = $contentData');
          _stateOf(uri).write(binding, contentData, source: 'subscription');
        }

        countResourceChange(uri);

        notifyListeners();
      }
    } else {
      // Standard mode: need to read resource
      _logger.debug('Standard mode detected - reading resource');

      if (resourceReader != null) {
        try {
          final resourceContent = await resourceReader(uri);
          final data = _textContent(resourceContent, null);

          _logger.debug('Updating state: $binding = $data');
          _stateOf(uri).write(binding, data, source: 'subscription');

          countResourceChange(uri);

          notifyListeners();
        } catch (e) {
          _logger.error('Failed to read resource: $e');
        }
      } else {
        _logger.warning('Standard mode but no resource reader provided');
      }
    }

    _logger.debug('=== MCP NOTIFICATION END ===');
  }

  /// Handle `notifications/resources/updated` for `ui://app/info`.
  ///
  /// Supports both Standard mode (URI only → runtime re-reads) and
  /// Extended mode (content included in the notification payload).
  /// New metadata is published through the [appMetadata]
  /// notifier; equal snapshots are suppressed to avoid needless
  /// listener churn.
  Future<void> _refreshDslAppMetadataFromNotification(
    Map<String, dynamic> params, {
    Function(String)? resourceReader,
  }) async {
    Map<String, dynamic>? payload;

    if (params.containsKey('content')) {
      final content = params['content'];
      if (content is Map<String, dynamic>) {
        if (content['text'] is String) {
          try {
            final decoded = jsonDecode(content['text'] as String);
            if (decoded is Map<String, dynamic>) {
              payload = decoded;
            }
          } catch (e) {
            _logger.error('Failed to decode ui://app/info content: $e');
          }
        } else {
          payload = content;
        }
      }
    } else if (resourceReader != null) {
      try {
        final raw = await resourceReader('ui://app/info');
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          payload = decoded;
        }
      } catch (e) {
        _logger.error('Failed to re-read ui://app/info: $e');
      }
    } else {
      _logger.warning('ui://app/info updated but no resource reader available');
      return;
    }

    if (payload == null) return;
    final next = DslAppMetadata.fromJson(payload);
    if (_appMetadataNotifier.value == next) return;
    _appMetadataNotifier.value = next;
  }

  /// Hooks of the top-level definition, whichever kind it is.
  LifecycleDefinition? _definitionLifecycle() =>
      _parsedUIDefinition?.type == UIDefinitionType.application
          ? _applicationDefinition?.lifecycleDefinition
          : (_parsedUIDefinition?.type == UIDefinitionType.page
              ? PageDefinition.fromUIDefinition(_parsedUIDefinition!)
                  .lifecycleDefinition
              : null);

  /// Marks the runtime as ready and executes onReady lifecycle hooks
  Future<void> markReady() async {
    if (!_isInitialized) {
      throw StateError(
          'Runtime engine must be initialized before marking ready');
    }

    if (_isReady) return;

    _isReady = true;

    // A page document is its own page, and no other opens after it.
    if (_parsedUIDefinition?.type == UIDefinitionType.page) {
      startDeclaredChannels();
    }

    if (enableDebugMode) {
      _logger.info('Marked as ready');
    }

    // Execute onReady lifecycle hooks
    final lifecycle = _parsedUIDefinition?.type == UIDefinitionType.application
        ? _applicationDefinition?.lifecycleDefinition
        : (_parsedUIDefinition?.type == UIDefinitionType.page
            ? PageDefinition.fromUIDefinition(_parsedUIDefinition!)
                .lifecycleDefinition
            : null);

    // The order is onInit → onMount → onReady. onInit ran at initialize;
    // onMount used to be skipped entirely on this path, so an application that
    // declared it saw the hook silently ignored.
    _isMounted = true;
    if (lifecycle != null && lifecycle.onMount != null) {
      await _lifecycleManager.executeLifecycleHooks(
        LifecycleEvent.mount,
        lifecycle.onMount!,
      );
    }
    if (lifecycle != null && lifecycle.onReady != null) {
      await _lifecycleManager.executeLifecycleHooks(
        LifecycleEvent.ready,
        lifecycle.onReady!,
      );
    }

    notifyListeners();
  }

  /// Handles application pause events
  Future<void> pause() async {
    if (!_isReady) return;

    if (enableDebugMode) {
      _logger.info('Paused');
    }

    // Execute onPause lifecycle hooks.
    //
    // The parsed definition comes first: this used to read ONLY the legacy
    // runtime config, so `onPause` written in an application document was
    // never run.
    final pauseHooks = _definitionLifecycle()?.onPause;
    if (pauseHooks != null) {
      await _lifecycleManager.executeLifecycleHooks(
        LifecycleEvent.pause,
        pauseHooks,
      );
    }
  }

  /// Handles application resume events
  Future<void> resume() async {
    if (!_isReady) return;

    if (enableDebugMode) {
      _logger.info('Resumed');
    }

    // Execute onResume lifecycle hooks (see [pause] on the ordering).
    final resumeHooks = _definitionLifecycle()?.onResume;
    if (resumeHooks != null) {
      await _lifecycleManager.executeLifecycleHooks(
        LifecycleEvent.resume,
        resumeHooks,
      );
    }
  }

  /// Whether `onMount` of the definition ran with no `onUnmount` after it.
  bool _isMounted = false;

  /// The widgets of the host that show the definition.
  int _shownBy = 0;

  /// The host's widgets that show this runtime.
  late final HostSurfaces surfaces = HostSurfaces(
      themeManager: () => _themeManager, isAlive: () => _isInitialized);

  /// What each page that is not on the screen held, by route. A page's state lasts as long as its application runs (01
  /// §1.6.1): what a page holds is the result of what was done on it, so a
  /// page opened again has it, however it went off the screen.
  final Map<String, Map<String, dynamic>> _pageStateKept = {};

  /// Whether the application runs: it was opened and is not being ended.
  bool get isRunning => _isInitialized && _destroying == null;

  /// Keeps [state] for the page at [route] until it is opened again.
  void keepPageState(String route, Map<String, dynamic> state) =>
      _pageStateKept[route] = state;

  /// Whether what the page at [route] held is still waiting for the page.
  bool keepsPageState(String route) => _pageStateKept.containsKey(route);

  /// What the page at [route] held when it went off the screen; it is
  /// handed over once.
  Map<String, dynamic>? takePageState(String route) =>
      _pageStateKept.remove(route);

  /// What each definition shown in a `view` that is not on the screen held,
  /// by the view's place: its state and the state of its pages. It lasts as
  /// long as the application that shows it (01 §1.6.1).
  final Map<String, Map<String, dynamic>> _viewStateKept = {};

  /// Keeps what the definition shown by the view at [place] held.
  void keepViewState(String place, Map<String, dynamic> held) =>
      _viewStateKept[place] = held;

  /// Whether what the view at [place] held is still waiting for the view.
  bool keepsViewState(String place) => _viewStateKept.containsKey(place);

  /// What the view at [place] held when it went off the screen; it is handed
  /// over once.
  Map<String, dynamic>? takeViewState(String place) =>
      _viewStateKept.remove(place);

  /// The pages and views on the screen, each handing in what it holds now.
  final Set<void Function()> _handIns = {};

  /// [handIn] keeps what a page or a view on the screen holds, when asked.
  void addStateHolder(void Function() handIn) => _handIns.add(handIn);

  void removeStateHolder(void Function() handIn) => _handIns.remove(handIn);

  /// Everything the application holds now: its own state, the state of each
  /// of its pages by route, and what each definition shown in a `view`
  /// holds. A host that opens the application on another runtime hands it to
  /// [restoreState] there, and the application goes on with what it held.
  Map<String, dynamic> snapshotState() {
    for (final handIn in _handIns.toList()) {
      handIn();
    }
    return _copy({
      'app': _stateManager.getState(),
      'pages': _pageStateKept,
      'views': _viewStateKept,
    }) as Map<String, dynamic>;
  }

  /// Starts the application from what [snapshot] holds ([snapshotState]):
  /// called after [initialize], before the application is shown.
  void restoreState(Map<String, dynamic> snapshot) {
    final held = _copy(snapshot) as Map<String, dynamic>;
    final app = held['app'];
    if (app is Map<String, dynamic>) _stateManager.setState(app);
    for (final (key, into) in [
      ('pages', _pageStateKept),
      ('views', _viewStateKept),
    ]) {
      final from = held[key];
      if (from is! Map<String, dynamic>) continue;
      from.forEach((name, value) {
        if (value is Map<String, dynamic>) into[name] = value;
      });
    }
  }

  /// A copy that shares no map or list with [value].
  static dynamic _copy(dynamic value) => switch (value) {
        final Map<dynamic, dynamic> map => <String, dynamic>{
            for (final entry in map.entries) '${entry.key}': _copy(entry.value),
          },
        final List<dynamic> list => [for (final item in list) _copy(item)],
        _ => value,
      };

  /// A widget of the host shows the definition. Its first `onMount` is
  /// [markReady]'s; one that was removed and is shown again is mounted again.
  void definitionShown() {
    _shownBy++;
    if (!_isReady || _isMounted || _destroying != null) return;
    _isMounted = true;
    _actionHandler.runs.leaving(Future.microtask(() => _runDefinitionHooks(
        LifecycleEvent.mount, _definitionLifecycle()?.onMount)));
  }

  /// A widget of the host that showed the definition is gone. With the last
  /// of them the definition is out of the tree (01 §1.5.1); it lives on until
  /// [destroy].
  ///
  /// Its hook comes after those of the pages that went with it (06 §6.8.3).
  /// Shown again while they run, the definition was never out of the tree.
  void definitionLeft() {
    _shownBy--;
    // A runtime being destroyed unmounts the definition itself, after the
    // pages (06 §6.8).
    if (_shownBy > 0 || !_isMounted || _destroying != null) return;
    final runs = _actionHandler.runs;
    final pages = runs.left;
    if (pages == null) {
      _isMounted = false;
      runs.leaving(Future.microtask(_unmountDefinition));
      return;
    }
    runs.leaving(hostClosed(pages).then((_) async {
      if (_shownBy > 0 || !_isMounted || _destroying != null) return;
      _isMounted = false;
      await _unmountDefinition();
    }));
  }

  Future<void> _unmountDefinition() => LiveRuns.whileEnding(() =>
      _runDefinitionHooks(
          LifecycleEvent.unmount, _definitionLifecycle()?.onUnmount));

  Future<void> _runDefinitionHooks(
      LifecycleEvent event, List<Map<String, dynamic>>? hooks) async {
    if (hooks == null || !_isInitialized) return;
    await _lifecycleManager.executeLifecycleHooks(event, hooks);
  }

  void _onPermissionStatusChanged() => _bindingEngine.changed('permissions');

  /// Draws the document again: something it read from the host, a channel or
  /// the runtime itself has changed.
  void _draw() {
    if (!_isInitialized) return;
    // A cached widget was built from the value as it was.
    _renderer.clearCache();
    _stateManager.touch();
  }

  /// Destroys the runtime and cleans up resources.
  ///
  /// Everything still shown is unmounted first. What a hook or the host is
  /// asked for on the way is waited for, five seconds in all at most; an
  /// answer that comes later is dropped.
  Future<void> destroy() =>
      _destroying ??= _destroy().whenComplete(() => _destroying = null);

  Future<void>? _destroying;

  Future<void> _destroy() async {
    _unfollowDeviceFacts();
    // Followed from the moment the part is set, so let go whether or not a
    // document was ever opened.
    if (!_isInitialized) {
      _unfollowRevocations();
      return;
    }

    _actionHandler.permissionStatusRevision
        .removeListener(_onPermissionStatusChanged);

    if (enableDebugMode) {
      _logger.info('Destroying...');
    }

    final time = ReleaseTime();
    try {
      await _releaseWithin(time);
    } finally {
      time.end();
    }
    _lifecycleManager.dispose();

    // Cleanup v1.1 services
    _renderer.lockOrientation(null);
    _actionQueue.release();
    _syncManager.dispose();
    _followedConnectivity?.removeListener(_onHostConnectivity);
    _followedConnectivity = null;
    _connectivityManager.dispose();
    _eventBus.dispose();
    _animationService.dispose();

    // Detach the ThemeManager forward — process-singleton, so a
    // leaked listener would fire `notifyListeners` on a disposed
    // engine on the next theme mutation.
    final tl = _themeListener;
    if (tl != null) {
      _themeManager.removeListener(tl);
      _themeListener = null;
    }
    _i18nManager.removeListener(notifyListeners);
    _i18nManager.clear();

    _isInitialized = false;
    _isReady = false;
    _runtimeConfig = null;
    _uiDefinition = null;
    _pageStateKept.clear();
    _viewStateKept.clear();
    _appMetadataNotifier.value = null;

    if (enableDebugMode) {
      _logger.info('Destroyed');
    }

    notifyListeners();
  }

  Future<void> _releaseWithin(ReleaseTime time) async {
    // What leaves the tree finishes its hooks first, and what is still shown
    // is unmounted before it is destroyed (01 §1.5.2): the pages and views,
    // then the definition they belong to.
    final runs = _actionHandler.runs..unmountAll();
    for (var left = runs.left; left != null && !time.isOver;) {
      await time.wait(left);
      // One hook may have removed what has hooks of its own.
      left = runs.left;
    }
    if (_isMounted) {
      _isMounted = false;
      await time.wait(_unmountDefinition());
    }

    // Unsubscribe from all active resource subscriptions before destroying
    final unsubscribe = _onResourceUnsubscribe;
    if (_resourceSubscriptions.isNotEmpty && unsubscribe != null) {
      final uris = List<String>.from(_resourceSubscriptions.keys);
      _resourceSubscriptions.clear();
      _logger.debug('Unsubscribing from ${uris.length} active resources');
      await time.wait(Future.wait(uris.map((uri) async {
        try {
          await unsubscribe(uri);
        } catch (e) {
          _logger.warning('Failed to unsubscribe from $uri: $e');
        }
      })));
    }

    // Execute onDestroy lifecycle hooks
    final onDestroy = _runtimeConfig?['lifecycle']?['onDestroy'];
    if (onDestroy != null) {
      await time.wait(_lifecycleManager.executeLifecycleHooks(
          LifecycleEvent.destroy, onDestroy as List<dynamic>));
    }

    // Cleanup services
    // A revocation counts for as long as the channels run.
    final channels = _channelManager.dispose();
    _actionHandler.resourceSets.endAll();
    _actionHandler.releaseHeldResources();
    _unfollowRevocations();
    // Nothing acts from here on, and no answer is taken any more.
    runs.release();
    await time.wait(channels);
    await time.wait(_backgroundServiceManager.dispose());
    await time.wait(_serviceRegistry.dispose());
    await time.wait(_notificationManager.dispose());
  }

  /// Registers core runtime services
  Future<void> _registerCoreServices() async {
    // Note: StateService is no longer registered as we use StateManager directly
    // This is kept for backward compatibility with services that might expect it
    // TODO: Remove this comment after verifying no services depend on StateService

    // Register NavigationService
    _serviceRegistry.register(
      'navigation',
      NavigationService(enableDebugMode: enableDebugMode),
    );

    // Register DialogService
    _serviceRegistry.register(
      'dialogs',
      DialogService(enableDebugMode: enableDebugMode),
    );

    // Register NotificationService
    _serviceRegistry.register(
      'notifications',
      NotificationService(
        notificationManager: _notificationManager,
        enableDebugMode: enableDebugMode,
      )..words = _hostWord,
    );
  }

  /// Tells the host that [definition] was not opened (06 §6.9), beside the
  /// error its caller gets.
  void reportRejected(Map<String, dynamic> definition, Object error,
      [StackTrace? stackTrace]) {
    FailureReporter(() => capabilities).report(
      DocumentScope.application(
        serverId: _actionHandler.serverId,
        dslVersion: core.MCPUIDSLVersion.resolve(definition['version']),
      ),
      'The definition was rejected: $error',
      code: HostErrorCodes.invalidParams,
      action: 'definition.load',
      error: error,
      stackTrace: stackTrace,
    );
  }

  final Set<core.PermissionDeclarationProblem> _reportedDeclarationProblems =
      Set.identity();

  /// Tells the host what a `permissions` declaration carries that is not
  /// read. The entry declares nothing and its actions are refused as
  /// undeclared; this is where the author learns why. Nothing is drawn.
  void reportDeclarationProblems(
      List<core.PermissionDeclarationProblem> problems,
      {DocumentScope? scope}) {
    for (final problem in problems) {
      // Once for a declaration: a page reports when it opens, and it opens
      // more than once.
      if (!_reportedDeclarationProblems.add(problem)) continue;
      _logger.warning('$problem');
      FailureReporter(() => capabilities).report(
        scope ?? _actionHandler.documentScope,
        '$problem',
        code: HostErrorCodes.invalidParams,
        action: 'permissions.declaration',
      );
    }
  }

  /// The host's word for [key] in the active locale (spec 12 §12.11), or
  /// null where the host wired no words part or has no word for it. For the
  /// parts of the runtime that have no render context to ask.
  String? _hostWord(String key) {
    return capabilities.words?.word(key, _i18nManager.wordsLocale);
  }

  /// State recovered from the cache, applied once the definition has been
  /// initialised (see [initialize]).
  Map<String, dynamic>? _pendingCachedState;

  /// Tries to load app from cache
  Future<Map<String, dynamic>?> _tryLoadFromCache(
      Map<String, dynamic> definition) async {
    try {
      // v1.0 format: application type has properties at top level
      if (definition['type'] == 'application') {
        final domain = definition['domain'] as String?;
        final id = definition['id'] as String?;
        // The definition carries no release number of its own: its root
        // `version` is the DSL version (spec §11.6.2 · §11.6.3).
        const version = '';

        if (domain == null || id == null) {
          return null;
        }

        final cachedApp = _cacheManager.getCachedApp(domain, id);
        if (cachedApp != null) {
          // Check if we need to update
          if (_cacheManager.isUpdateAvailable(domain, id, version)) {
            if (enableDebugMode) {
              _logger.info('Update available for $domain:$id');
            }
            // Still use cached version but mark for update
            // In production, you might want to trigger an update check
          }

          // Load cached state if available
          final appKey = '$domain:$id';
          // Load persisted state first
          await _cacheManager.loadPersistedState(appKey);
          final cachedState = _cacheManager.getCachedState(appKey);
          if (cachedState != null) {
            // Held, not applied. This used to write the cached state here —
            // BEFORE the definition was initialised — and initialising a
            // definition replaces the whole state map, so every cached value
            // was discarded a moment after being loaded. A host priming the
            // cache to resume where the user left off got nothing, with a
            // debug line saying the state had been loaded.
            _pendingCachedState = cachedState;
            _logger.debug('Cached state held for after initialization');
          }

          return cachedApp.definition;
        }
      }
    } catch (error) {
      if (enableDebugMode) {
        _logger.error('Error loading from cache', error);
      }
    }

    return null;
  }

  /// Caches the app definition
  Future<void> _cacheApp(Map<String, dynamic> definition) async {
    try {
      final cachedApp = CachedApp.fromDefinition(definition);
      await _cacheManager.cacheApp(cachedApp);

      // Also cache the current state
      final appKey = '${cachedApp.domain}:${cachedApp.id}';
      await _cacheManager.cacheState(appKey, _stateManager.getState());
      _logger.debug('Cached current state from StateManager');
    } catch (error) {
      if (enableDebugMode) {
        _logger.error('Error caching app', error);
      }
    }
  }

  @override
  void dispose() {
    if (_isInitialized) {
      destroy().catchError((error) {
        // Ignore errors during disposal
        if (enableDebugMode) {
          _logger.error('Error during disposal', error);
        }
      });
    }
    super.dispose();
  }

  /// Convert LifecycleDefinition to JSON
  Map<String, dynamic> _lifecycleToJson(LifecycleDefinition lifecycle) {
    return {
      if (lifecycle.onInit != null) 'onInitialize': lifecycle.onInitialize,
      if (lifecycle.onReady != null) 'onReady': lifecycle.onReady,
      if (lifecycle.onMount != null) 'onMount': lifecycle.onMount,
      if (lifecycle.onUnmount != null) 'onUnmount': lifecycle.onUnmount,
      if (lifecycle.onDestroy != null) 'onDestroy': lifecycle.onDestroy,
      if (lifecycle.onResume != null) 'onResume': lifecycle.onResume,
      if (lifecycle.onPause != null) 'onPause': lifecycle.onPause,
    };
  }

  /// Convert ServicesDefinition to JSON
  Map<String, dynamic> _servicesToJson(ServicesDefinition services) {
    return {
      if (services.state != null) 'state': services.state,
      if (services.navigation != null) 'navigation': services.navigation,
      if (services.dialog != null) 'dialog': services.dialog,
      if (services.notification != null) 'notification': services.notification,
      if (services.backgroundServices != null)
        'backgroundServices': services.backgroundServices,
    };
  }

  void _initializeComputedProperties(Map<String, dynamic> computed) =>
      _computedManager.declareComputed({'computed': computed});

  /// Wire `state.computed` and `state.watchers` of the application, or of
  /// the page a runtime holds alone. A page of an application wires its own
  /// where it is mounted.
  void _initializeDeclaredStateExtras(Map<String, dynamic>? stateBlock) {
    _computedManager
      ..declareComputed(stateBlock)
      ..declareWatchers(stateBlock,
          contextOf: () => renderer.createRootContext(null));
    // The definition's declared resources are read for as long as the
    // runtime holds it (03 §3.5.6).
    _actionHandler.resources?.dispose();
    _actionHandler.resources = ResourceSet(
      _parsedUIDefinition?.resources,
      contextOf: () => renderer.createRootContext(null),
      serverId: _actionHandler.serverId,
      within: _actionHandler.resourceSets,
    )..mount();
  }

  void _initializeWatchers(List<dynamic> watchers) =>
      _computedManager.declareWatchers({'watchers': watchers},
          contextOf: () => renderer.createRootContext(null));

  /// Initialize core components that need to be available immediately
  void _initializeCoreComponents() {
    // Initialize these components so they're available before initialize() is called
    _lifecycleManager = LifecycleManager(
      enableDebugMode: enableDebugMode,
    );

    _serviceRegistry = ServiceRegistry(
      enableDebugMode: enableDebugMode,
    );

    _widgetRegistry = WidgetRegistry();
    _bindingEngine = BindingEngine();
    _actionHandler = ActionHandler()
      ..navigatorKey = navigatorKey
      ..capabilitiesSource = () => capabilities;
    _stateManager = StateManager();
    _entrySession = EntrySession(stateManager: _stateManager);
    _themeManager = ThemeManager.scoped()
      // Font files resolve like every other AssetRef, through the resolver
      // the host wires (read at load time, so a later assignment counts).
      ..fontAssetSource = (() => assetResolver.withFetch(capabilities.fetch,
          serverId: _actionHandler.serverId));
    _computedManager = ComputedManager(
      stateManager: _stateManager,
      bindingEngine: _bindingEngine,
      themeManager: _themeManager,
    );

    // Device facts and connectivity are the host's (spec 06 §6.6): read
    // through its parts at resolve time, so a later assignment counts.
    _bindingEngine.clientBindingResolver
      ..hostFact =
          ((name, scope) => capabilities.deviceFacts?.fact(name, scope))
      ..hostConnectivity = _connectivityWords;
    _bindingEngine.addDrawer(_draw);

    _i18nManager.fetchSource = () => capabilities.fetch;

    _templateRegistry = TemplateRegistry();

    // v1.1 services
    _responsiveResolver = ResponsiveResolver();
    _eventBus = EventBus();
    _connectivityManager = ConnectivityManager()
      ..onUpdated = _onConnectivity;
    _actionHandler.offline = _actionQueue = ActionQueue(
      isOffline: () => _connectivityWords()?.$1 == 'offline',
      onChanged: () => _bindingEngine.changed('sync'),
    );
    _offlineQueue = OfflineQueue();
    _syncManager = SyncManager(_offlineQueue, _connectivityManager);
    // `{{sync.*}}`: the offline sync status, read-only.
    _bindingEngine.syncBindingResolver
      ..queue = _actionQueue
      ..setSyncManager(_syncManager
      ..onChanged = () => _bindingEngine.changed('sync'));
    _pluginManager = PluginManager.instance;
    _animationService = AnimationService();

    // Register template widgets (v1.1 TM-01)
    DefaultWidgets.registerTemplateWidgets(_widgetRegistry, _templateRegistry);

    _notificationManager = NotificationManager(
      enableDebugMode: enableDebugMode,
    );

    _cacheManager = CacheManager(
      enableDebugMode: enableDebugMode,
    )..storageSource = () => capabilities.storage;

    _backgroundServiceManager = BackgroundServiceManager(
      enableDebugMode: enableDebugMode,
      actionHandler: _actionHandler,
      stateManager: _stateManager,
      paramsResolver: (params) =>
          _resolveBindingsDeep(params) as Map<String, dynamic>,
    );
  }

  /// Resolves `{{…}}` bindings in [value] (strings, maps and lists, nested)
  /// against the root context.
  dynamic _resolveBindingsDeep(dynamic value) {
    if (value is String) {
      return _renderer.createRootContext(null).resolve(value);
    }
    if (value is Map) {
      return <String, dynamic>{
        for (final e in value.entries)
          e.key.toString(): _resolveBindingsDeep(e.value),
      };
    }
    if (value is List) return [for (final e in value) _resolveBindingsDeep(e)];
    return value;
  }
}
