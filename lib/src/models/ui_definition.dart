library ui_definition;

import '../form_factor/form_factor.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' as core;
import 'app_metadata.dart';

/// Core models for MCP UI DSL.
///
/// This file defines the data structures used by the runtime to parse
/// application / page definitions. The root `version` declares the DSL
/// contract a document targets (spec §1.7), resolved via
/// [core.MCPUIDSLVersion]; it is not the application's release number,
/// which comes from `ui://app/info` or the bundle manifest (§11.6.2).
/// Feature availability is decided by the presence of the relevant block
/// (e.g. `channels`, `permissions`).

/// Type of UI definition
enum UIDefinitionType {
  /// Complete application with routing
  application,

  /// Single page definition
  page,
}

/// Main UI definition that can be either an application or a page
class UIDefinition {
  final UIDefinitionType type;
  final Map<String, dynamic> properties;
  final Map<String, dynamic>? routes;
  final Map<String, dynamic>? state;
  final Map<String, dynamic>? navigation;
  final Map<String, dynamic>? lifecycle;

  /// Parsed definition-level hooks, read from BOTH allowed placements —
  /// top-level fields on the definition and a grouped `lifecycle` object.
  /// [lifecycle] above is the raw grouped map only, kept for callers that
  /// still read it; it cannot see the top-level placement.
  final LifecycleDefinition? lifecycleHooks;

  /// Hooks to use. Prefers the merged set parsed from the whole definition;
  /// falls back to the raw grouped map for a [UIDefinition] built directly
  /// rather than through [fromJson].
  LifecycleDefinition? get effectiveLifecycle =>
      lifecycleHooks ??
      (lifecycle != null
          ? LifecycleDefinition.fromDefinition(
              <String, dynamic>{'lifecycle': lifecycle!})
          : null);
  final Map<String, dynamic>? services;
  final Map<String, dynamic>? content;

  /// DSL version the document declares in its root `"version"`, resolved by
  /// [core.MCPUIDSLVersion.resolve] (spec §1.7.1): a supported version is
  /// kept, a missing or unrecognised one is `1.0`. A definition built in code
  /// rather than parsed targets [core.MCPUIDSLVersion.current].
  final String dslVersion;

  /// Permission configuration for client actions.
  final PermissionsConfig? permissions;

  /// Channel definitions for bidirectional communication.
  final Map<String, ChannelConfig>? channels;

  UIDefinition({
    required this.type,
    required this.properties,
    this.routes,
    this.state,
    this.navigation,
    this.lifecycle,
    this.lifecycleHooks,
    this.services,
    this.content,
    this.dslVersion = core.MCPUIDSLVersion.current,
    this.permissions,
    this.channels,
  });

  factory UIDefinition.fromJson(Map<String, dynamic> json) {
    final typeStr = json['type'] as String?;
    UIDefinitionType type;

    if (typeStr == 'application') {
      type = UIDefinitionType.application;
    } else if (typeStr == 'page') {
      type = UIDefinitionType.page;
    } else {
      // Default to page for backward compatibility
      type = UIDefinitionType.page;
    }

    // For application type, extract top-level properties
    final properties = <String, dynamic>{};
    if (type == UIDefinitionType.application) {
      // Add application-specific properties
      if (json['title'] != null) properties['title'] = json['title'];
      if (json['version'] != null) properties['version'] = json['version'];
      if (json['initialRoute'] != null) {
        properties['initialRoute'] = json['initialRoute'];
      }
      if (json['theme'] != null) properties['theme'] = json['theme'];
      // Bundle metadata + dashboard + templates —
      // passed through verbatim so ApplicationDefinition can materialise
      // DslAppMetadata / DashboardConfig snapshots.
      const passthroughKeys = <String>[
        'id',
        'description',
        'icon',
        'category',
        'publisher',
        'timestamps',
        'screenshots',
        'splash',
        'dashboard',
        'templates',
        'responsive',
        'breakpoints',
      ];
      for (final k in passthroughKeys) {
        if (json[k] != null) properties[k] = json[k];
      }
    } else if (type == UIDefinitionType.page) {
      // Add page-specific properties
      if (json['title'] != null) properties['title'] = json['title'];
      if (json['route'] != null) properties['route'] = json['route'];
      if (json['themeOverride'] != null) {
        properties['themeOverride'] = json['themeOverride'];
      }
      if (json['responsive'] != null) {
        properties['responsive'] = json['responsive'];
      }
    }

    // Merge with explicit properties if any
    if (json['properties'] != null) {
      properties.addAll(Map<String, dynamic>.from(json['properties'] as Map));
    }

    // Parse v1.1 channels
    Map<String, ChannelConfig>? channels;
    if (json['channels'] != null) {
      channels = {};
      final channelsJson = json['channels'] as Map<String, dynamic>;
      for (final entry in channelsJson.entries) {
        channels[entry.key] =
            ChannelConfig.fromJson(entry.value as Map<String, dynamic>);
      }
    }

    return UIDefinition(
      type: type,
      properties: properties,
      routes: json['routes'] != null
          ? Map<String, dynamic>.from(json['routes'] as Map)
          : null,
      state: json['state'] != null
          ? Map<String, dynamic>.from(json['state'] as Map)
          : (json['initialState'] != null
              ? {
                  'initial':
                      Map<String, dynamic>.from(json['initialState'] as Map)
                }
              : null),
      navigation: json['navigation'] != null
          ? Map<String, dynamic>.from(json['navigation'] as Map)
          : null,
      lifecycle: json['lifecycle'] != null
          ? Map<String, dynamic>.from(json['lifecycle'] as Map)
          : null,
      lifecycleHooks: LifecycleDefinition.fromDefinition(json),
      services: json['services'] != null
          ? Map<String, dynamic>.from(json['services'] as Map)
          : null,
      content: json['content'] != null
          ? Map<String, dynamic>.from(json['content'] as Map)
          : null,
      dslVersion: core.MCPUIDSLVersion.resolve(json['version']),
      permissions: json['permissions'] != null
          ? PermissionsConfig.fromJson(
              json['permissions'] as Map<String, dynamic>)
          : null,
      channels: channels,
    );
  }

  Map<String, dynamic> toJson() {
    Map<String, dynamic>? channelsJson;
    if (channels != null) {
      channelsJson = {};
      for (final entry in channels!.entries) {
        channelsJson[entry.key] = entry.value.toJson();
      }
    }

    return {
      'type': type == UIDefinitionType.application ? 'application' : 'page',
      'version': dslVersion,
      'properties': properties,
      if (routes != null) 'routes': routes,
      if (state != null) 'state': state,
      if (navigation != null) 'navigation': navigation,
      if (lifecycle != null) 'lifecycle': lifecycle,
      if (services != null) 'services': services,
      if (content != null) 'content': content,
      if (permissions != null) 'permissions': permissions!.toJson(),
      if (channelsJson != null) 'channels': channelsJson,
    };
  }
}

/// Application definition according to spec
// Legacy-form adapter: it reads the deprecated inline fields precisely so
// bundles that still carry them keep working. The replacement path
// (BundleResources / ui/) is the sibling branch — deliberate, not deferred.
// ignore: deprecated_member_use
class ApplicationDefinition extends core.ApplicationConfig {
  final NavigationDefinition? navigationDef;
  final LifecycleDefinition? lifecycleDef;
  final ServicesDefinition? servicesDef;

  /// Bundle metadata: icon, description, publisher, etc.
  /// Parsed from the DSL root — null when none of the optional metadata
  /// fields are present.
  final DslAppMetadata? metadata;

  /// Dashboard rendering configuration. Null when the app
  /// does not declare a compact dashboard view; embedders should fall
  /// back to a default card from [metadata].
  final core.DashboardConfig? dashboard;

  /// Templates declared at the application root
  /// kept as raw JSON so the renderer's template resolver can read them
  /// during both full and dashboard rendering modes.
  final Map<String, dynamic>? templates;

  /// `responsive.formFactor` (§14.1.3); null for `auto` or absent.
  final FormFactor? formFactorPin;

  /// Application-level `breakpoints` (§14.1.2); wins per boundary over
  /// `theme.breakpoints`.
  final Map<String, dynamic>? breakpoints;

  ApplicationDefinition({
    required super.title,
    required super.version,
    required super.initialRoute,
    required super.routes,
    super.theme,
    Map<String, dynamic>? initialState,
    this.navigationDef,
    this.lifecycleDef,
    this.servicesDef,
    this.metadata,
    this.dashboard,
    this.templates,
    this.formFactorPin,
    this.breakpoints,
  }) : super(
          state: initialState != null ? {'initial': initialState} : null,
          navigation: navigationDef?.toJson(),
          lifecycle: lifecycleDef?.toJson(),
          services: servicesDef?.toJson(),
        );

  factory ApplicationDefinition.fromUIDefinition(UIDefinition definition) {
    if (definition.type != UIDefinitionType.application) {
      throw ArgumentError('UI definition is not an application type');
    }

    final props = definition.properties;
    final routes = definition.routes;

    if (routes == null || routes.isEmpty) {
      throw ArgumentError('Application must have routes defined');
    }

    return ApplicationDefinition(
      title: props['title'] as String? ?? 'MCP Application',
      // DSL version as declared; omitted means 1.0 (spec §1.7.1).
      version: props['version'] as String? ?? core.MCPUIDSLVersion.minimum,
      initialRoute: props['initialRoute'] as String? ?? '/',
      // NOT Map<String, String>: since v1.4 a route value may be a
      // DefinitionSource object (`{$ref, from}`) naming another origin, not
      // only a `ui://` string. Narrowing here threw before the application
      // could open at all — a composed app failed as "cannot open", with
      // nothing pointing at its routes.
      routes: Map<String, dynamic>.from(routes),
      theme: props['theme'] as Map<String, dynamic>?,
      initialState: definition.state?['initial'] != null
          ? Map<String, dynamic>.from(definition.state!['initial'] as Map)
          : null,
      navigationDef: definition.navigation != null
          ? NavigationDefinition.fromJson(definition.navigation!)
          : null,
      lifecycleDef: definition.effectiveLifecycle,
      servicesDef: definition.services != null
          ? ServicesDefinition.fromJson(definition.services!)
          : null,
      metadata: _parseMetadata(props),
      dashboard: props['dashboard'] is Map<String, dynamic>
          ? core.DashboardConfig.fromJson(
              props['dashboard'] as Map<String, dynamic>)
          : null,
      templates: props['templates'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(props['templates'] as Map)
          : null,
      formFactorPin: FormFactor.pinOf(props['responsive']),
      breakpoints: props['breakpoints'] is Map
          ? Map<String, dynamic>.from(props['breakpoints'] as Map)
          : null,
    );
  }

  /// Picks the bundle metadata fields off the DSL root. Returns null when
  /// no metadata-bearing field is present so embedders can distinguish
  /// "no metadata declared" from "empty metadata".
  static DslAppMetadata? _parseMetadata(Map<String, dynamic> props) {
    const metadataKeys = <String>{
      'id',
      'description',
      'icon',
      'category',
      'publisher',
      'timestamps',
      'screenshots',
      'splash',
    };
    final hasAny = metadataKeys.any(props.containsKey);
    if (!hasAny) return null;
    // The root `version` is the DSL version (spec §1.7), not the
    // application's release number, so it never becomes metadata `version`
    // (§11.6.2). The release number arrives with `ui://app/info`.
    return DslAppMetadata.fromJson(
        Map<String, dynamic>.from(props)..remove('version'));
  }

  NavigationDefinition? get navigationDefinition => navigationDef;
  LifecycleDefinition? get lifecycleDefinition => lifecycleDef;
  ServicesDefinition? get servicesDefinition => servicesDef;

  @override
  Map<String, dynamic>? get initialState => state?['initial'] != null
      ? Map<String, dynamic>.from(state!['initial'] as Map)
      : null;
}

/// Page definition according to spec
// Legacy-form adapter: it reads the deprecated inline fields precisely so
// bundles that still carry them keep working. The replacement path
// (BundleResources / ui/) is the sibling branch — deliberate, not deferred.
// ignore: deprecated_member_use
class PageDefinition extends core.PageConfig {
  final LifecycleDefinition? lifecycleDef;

  /// Channels declared at page scope.
  /// Populated by [fromUIDefinition]; registered into the runtime's
  /// channel manager when the page becomes active and disposed when it
  /// unmounts (if `autoDispose` is true).
  final Map<String, ChannelConfig>? channels;

  /// `responsive.formFactor` (§14.1.3); null for `auto` or absent.
  final FormFactor? formFactorPin;

  /// The page's own permission declaration (§8.4.2); null when it declares
  /// none. It governs the client actions fired from this page.
  final PermissionsConfig? permissions;

  PageDefinition({
    super.title,
    super.route,
    required super.content,
    super.themeOverride,
    Map<String, dynamic>? initialState,
    this.lifecycleDef,
    this.channels,
    this.formFactorPin,
    this.permissions,
  }) : super(
          state: initialState != null ? {'initial': initialState} : null,
          lifecycle: lifecycleDef?.toJson(),
        );

  factory PageDefinition.fromUIDefinition(UIDefinition definition) {
    if (definition.type != UIDefinitionType.page) {
      throw ArgumentError('UI definition is not a page type');
    }

    final props = definition.properties;
    final content = definition.content;

    if (content == null || content.isEmpty) {
      throw ArgumentError('Page must have content defined');
    }

    return PageDefinition(
      title: props['title'] as String?,
      route: props['route'] as String?,
      content: content,
      themeOverride: props['themeOverride'] as Map<String, dynamic>?,
      initialState: definition.state?['initial'] != null
          ? Map<String, dynamic>.from(definition.state!['initial'] as Map)
          : null,
      lifecycleDef: definition.effectiveLifecycle,
      channels: definition.channels,
      formFactorPin: FormFactor.pinOf(props['responsive']),
      permissions: definition.permissions,
    );
  }

  LifecycleDefinition? get lifecycleDefinition => lifecycleDef;

  @override
  Map<String, dynamic>? get initialState => state?['initial'] != null
      ? Map<String, dynamic>.from(state!['initial'] as Map)
      : null;
}

/// Navigation definition
class NavigationDefinition {
  final String type; // drawer, tabs, bottom
  final List<NavigationItem> items;

  NavigationDefinition({
    required this.type,
    required this.items,
  });

  factory NavigationDefinition.fromJson(Map<String, dynamic> json) {
    // Support both 'items' and 'tabs' for backward compatibility
    final itemsList =
        json['items'] as List<dynamic>? ?? json['tabs'] as List<dynamic>? ?? [];

    return NavigationDefinition(
      type: json['type'] as String? ?? 'drawer',
      items: itemsList
          .map((item) => NavigationItem.fromJson(item as Map<String, dynamic>))
          .toList(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'type': type,
      'items': items.map((item) => item.toJson()).toList(),
    };
  }
}

/// Navigation item
class NavigationItem {
  final String title;
  final String route;
  final String? icon;

  NavigationItem({
    required this.title,
    required this.route,
    this.icon,
  });

  factory NavigationItem.fromJson(Map<String, dynamic> json) {
    return NavigationItem(
      title: (json['title'] ?? json['label']) as String,
      route: json['route'] as String,
      icon: json['icon'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'title': title,
      'route': route,
      if (icon != null) 'icon': icon,
    };
  }
}

/// Lifecycle definition
/// Definition-level lifecycle hooks.
///
/// Canonical hook names are these seven: `onInit`, `onMount`,
/// `onReady`, `onPause`, `onResume`, `onUnmount`, `onDestroy`.
///
/// Two things this parser accepts that the spec allows and the previous one
/// silently dropped — each was a hook that never ran, with nothing in any log
/// to say so:
///
///  - **Both placements.** Hooks may be top-level fields on the
///    definition OR grouped under `lifecycle`, and the two sets merge. Only the
///    grouped form used to be read, so a page written the documented way
///    parsed as a page with no hooks at all.
///  - **A single Action.** A hook value is "a single Action or an
///    Action array". Only arrays used to be read.
///
/// Aliases are accepted for one release and warned about (see [aliasWarnings]):
/// `onInitialize` → `onInit`, and the route-only `onEnter` / `onLeave` →
/// `onMount` / `onUnmount`. `onEnter`/`onLeave` are not DSL hooks; navigation
/// already routes a page through `onMount`/`onUnmount` on navigation, so they
/// name a moment that already has a name.
class LifecycleDefinition {
  final List<Map<String, dynamic>>? onInit;
  final List<Map<String, dynamic>>? onReady;
  final List<Map<String, dynamic>>? onMount;
  final List<Map<String, dynamic>>? onUnmount;
  final List<Map<String, dynamic>>? onDestroy;
  final List<Map<String, dynamic>>? onResume;
  final List<Map<String, dynamic>>? onPause;

  /// Non-fatal problems found while parsing — deprecated aliases, and a hook
  /// named in both placements. Surfaced so a host can log them; the DSL makes
  /// the duplicate case an error, which becomes a rejection in a future
  /// breaking release alongside the other announced removals.
  final List<String> aliasWarnings;

  const LifecycleDefinition({
    this.onInit,
    this.onReady,
    this.onMount,
    this.onUnmount,
    this.onDestroy,
    this.onResume,
    this.onPause,
    this.aliasWarnings = const <String>[],
  });

  /// DEPRECATED — the spec name is `onInit`. Kept so existing callers
  /// keep compiling; removed in a future breaking release.
  @Deprecated(
      'Use onInit — the spec hook name. Will be removed in a future breaking release.')
  List<Map<String, dynamic>>? get onInitialize => onInit;

  /// Canonical entry point: reads the WHOLE definition, so top-level hook
  /// fields and a grouped `lifecycle` object are both seen.
  factory LifecycleDefinition.fromDefinition(Map<String, dynamic> definition) {
    final warnings = <String>[];
    final grouped = definition['lifecycle'];
    final groupedMap = grouped is Map
        ? Map<String, dynamic>.from(grouped)
        : const <String, dynamic>{};

    List<Map<String, dynamic>>? pick(String canonical, List<String> aliases) {
      final names = <String>[canonical, ...aliases];
      // Grouped placement is canonical when a name appears in both (the DSL
      // makes that an error; for now it is a warning and the grouped value
      // wins, so a document that used to load still loads).
      final seen = <String>[];
      dynamic value;
      for (final n in names) {
        if (groupedMap[n] != null) {
          seen.add('lifecycle.$n');
          value ??= groupedMap[n];
        }
      }
      for (final n in names) {
        if (definition[n] != null) {
          seen.add(n);
          value ??= definition[n];
        }
      }
      if (seen.length > 1) {
        warnings.add(
            'lifecycle hook "$canonical" declared more than once (${seen.join(", ")}); '
            'using ${seen.first}.');
      }
      for (final n in names.skip(1)) {
        if (groupedMap[n] != null || definition[n] != null) {
          warnings.add('lifecycle hook "$n" is deprecated; use "$canonical".');
        }
      }
      return _parseActions(value);
    }

    return LifecycleDefinition(
      onInit: pick('onInit', const ['onInitialize']),
      onReady: pick('onReady', const []),
      onMount: pick('onMount', const ['onEnter']),
      onUnmount: pick('onUnmount', const ['onLeave']),
      onDestroy: pick('onDestroy', const []),
      onResume: pick('onResume', const []),
      onPause: pick('onPause', const []),
      aliasWarnings: List<String>.unmodifiable(warnings),
    );
  }

  /// DEPRECATED — reads only the grouped `lifecycle` object, so it cannot see
  /// the top-level placement. Use [fromDefinition]. Removed in
  /// a future breaking release.
  @Deprecated(
      'Use LifecycleDefinition.fromDefinition. Will be removed in a future breaking release.')
  factory LifecycleDefinition.fromJson(Map<String, dynamic> json) =>
      LifecycleDefinition.fromDefinition(<String, dynamic>{'lifecycle': json});

  /// A hook value is "a single Action or an Action array". A bare
  /// Action used to return null here, which is a hook that never runs.
  static List<Map<String, dynamic>>? _parseActions(dynamic actions) {
    if (actions == null) return null;
    if (actions is Map) {
      return <Map<String, dynamic>>[Map<String, dynamic>.from(actions)];
    }
    if (actions is List) {
      final out = <Map<String, dynamic>>[];
      for (final a in actions) {
        if (a is Map) out.add(Map<String, dynamic>.from(a));
      }
      return out.isEmpty ? null : out;
    }
    return null;
  }

  /// True when no hook is declared — lets callers skip the runner entirely.
  bool get isEmpty =>
      onInit == null &&
      onReady == null &&
      onMount == null &&
      onUnmount == null &&
      onDestroy == null &&
      onResume == null &&
      onPause == null;

  Map<String, dynamic> toJson() {
    return {
      if (onInit != null) 'onInit': onInit,
      if (onReady != null) 'onReady': onReady,
      if (onMount != null) 'onMount': onMount,
      if (onUnmount != null) 'onUnmount': onUnmount,
      if (onDestroy != null) 'onDestroy': onDestroy,
      if (onResume != null) 'onResume': onResume,
      if (onPause != null) 'onPause': onPause,
    };
  }
}

/// Services definition
class ServicesDefinition {
  final Map<String, dynamic>? state;
  final Map<String, dynamic>? navigation;
  final Map<String, dynamic>? dialog;
  final Map<String, dynamic>? notification;
  final Map<String, dynamic>? backgroundServices;

  ServicesDefinition({
    this.state,
    this.navigation,
    this.dialog,
    this.notification,
    this.backgroundServices,
  });

  factory ServicesDefinition.fromJson(Map<String, dynamic> json) {
    return ServicesDefinition(
      state: json['state'] as Map<String, dynamic>?,
      navigation: json['navigation'] as Map<String, dynamic>?,
      dialog: json['dialog'] as Map<String, dynamic>?,
      notification: json['notification'] as Map<String, dynamic>?,
      backgroundServices: json['backgroundServices'] as Map<String, dynamic>?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (state != null) 'state': state,
      if (navigation != null) 'navigation': navigation,
      if (dialog != null) 'dialog': dialog,
      if (notification != null) 'notification': notification,
      if (backgroundServices != null) 'backgroundServices': backgroundServices,
    };
  }
}

/// Background service definition
class BackgroundServiceDefinition {
  final String id;
  final BackgroundServiceType type;
  final String tool;
  final Map<String, dynamic>? params;
  final int? interval; // for periodic
  final String? schedule; // for scheduled
  final List<String>? events; // for event-based
  final String? event; // single event pattern for event-based
  final Map<String, dynamic>? constraints;
  final bool runInBackground;
  final String priority;
  final String? resultPath; // path to store result in state
  final bool? retryOnError; // retry on error
  final int? retryDelay; // delay between retries in ms
  final bool? stopOnError; // stop service on persistent error

  BackgroundServiceDefinition({
    required this.id,
    required this.type,
    required this.tool,
    this.params,
    this.interval,
    this.schedule,
    this.events,
    this.event,
    this.constraints,
    this.runInBackground = true,
    this.priority = 'normal',
    this.resultPath,
    this.retryOnError,
    this.retryDelay,
    this.stopOnError,
  });

  factory BackgroundServiceDefinition.fromJson(
      String id, Map<String, dynamic> json) {
    // ServiceDefinition uses `kind` with values
    // `polling` / `subscription`. The runtime keeps its richer
    // `type` enum (`periodic` / `scheduled` / `continuous` /
    // `event` / `oneoff`) and accepts either field — kind takes
    // priority because it is the spec-canonical name.
    final kindStr = json['kind'] as String?;
    final typeStr = (kindStr ?? json['type']) as String;
    BackgroundServiceType type;

    switch (typeStr) {
      case 'periodic':
      case 'polling':
        type = BackgroundServiceType.periodic;
        break;
      case 'scheduled':
        type = BackgroundServiceType.scheduled;
        break;
      case 'continuous':
      case 'subscription':
        type = BackgroundServiceType.continuous;
        break;
      case 'event':
        type = BackgroundServiceType.event;
        break;
      case 'oneoff':
        type = BackgroundServiceType.oneoff;
        break;
      default:
        throw ArgumentError('Unknown background service kind/type: $typeStr');
    }

    return BackgroundServiceDefinition(
      id: id,
      type: type,
      tool: json['tool'] as String,
      params: json['params'] as Map<String, dynamic>?,
      interval: json['interval'] as int?,
      schedule: json['schedule'] as String?,
      events: (json['events'] as List<dynamic>?)?.cast<String>(),
      event: json['event'] as String?,
      constraints: json['constraints'] as Map<String, dynamic>?,
      runInBackground: json['runInBackground'] as bool? ?? true,
      priority: json['priority'] as String? ?? 'normal',
      // Spec 01 §1.2.1 names the result target `binding`; `resultPath` is the
      // runtime's older spelling.
      resultPath: (json['resultPath'] ?? json['binding']) as String?,
      retryOnError: json['retryOnError'] as bool?,
      retryDelay: json['retryDelay'] as int?,
      stopOnError: json['stopOnError'] as bool?,
    );
  }
}

/// Types of background services
enum BackgroundServiceType {
  periodic, // Runs at regular intervals
  scheduled, // Runs at specific times (cron-like)
  continuous, // Runs continuously
  event, // Triggered by events
  oneoff, // Runs once after delay
}

// ============================================================================
// v1.1 Definitions
// ============================================================================

/// v1.1: Permission configuration for client actions
class PermissionsConfig {
  /// File read permission settings
  final FilePermissionConfig? fileRead;

  /// File write permission settings
  final FilePermissionConfig? fileWrite;

  /// HTTP permission settings
  final HttpPermissionConfig? http;

  /// WebSocket permission settings: the hosts a `client.websocket` channel
  /// may reach (`network.websocket`).
  final HttpPermissionConfig? websocket;

  /// Shell execution permission settings
  final ShellPermissionConfig? shell;

  /// Clipboard permission settings
  final bool? clipboard;

  /// Notification permission settings
  final bool? notification;

  /// System info permission settings
  final bool? systemInfo;

  /// The items a `system.info` declaration lists (`["platform", "memory"]`):
  /// only these are handed back. Null when the declaration names no items,
  /// which covers every item.
  final List<String>? systemInfoItems;

  PermissionsConfig({
    this.fileRead,
    this.fileWrite,
    this.http,
    this.websocket,
    this.shell,
    this.clipboard,
    this.notification,
    this.systemInfo,
    this.systemInfoItems,
  });

  /// The declaration in effect on a page: each category the [page] declares
  /// is the page's, and each one it leaves out is the [application]'s
  /// (§8.4.2). Null when neither declares anything.
  static PermissionsConfig? inEffect(
    PermissionsConfig? application,
    PermissionsConfig? page,
  ) {
    if (page == null || identical(page, application)) return application;
    if (application == null) return page;
    final pageInfo = page.systemInfo != null;
    return PermissionsConfig(
      fileRead: page.fileRead ?? application.fileRead,
      fileWrite: page.fileWrite ?? application.fileWrite,
      http: page.http ?? application.http,
      websocket: page.websocket ?? application.websocket,
      shell: page.shell ?? application.shell,
      clipboard: page.clipboard ?? application.clipboard,
      notification: page.notification ?? application.notification,
      systemInfo: pageInfo ? page.systemInfo : application.systemInfo,
      systemInfoItems:
          pageInfo ? page.systemInfoItems : application.systemInfoItems,
    );
  }

  /// Reads a declaration in any of its three spellings: the nested form of
  /// the specification (`{"file": {"read": {...}}}`, §8.4.2), the dotted
  /// category name (`"file.read"`, §8.4.1) and the short name (`fileRead`).
  factory PermissionsConfig.fromJson(Map<String, dynamic> json) {
    final fileRead = _category(json, 'file', 'read', 'fileRead');
    final fileWrite = _category(json, 'file', 'write', 'fileWrite');
    final http = _category(json, 'network', 'http', 'http');
    final websocket = _category(json, 'network', 'websocket', 'websocket');
    final shell = _category(json, 'system', 'exec', 'shell');
    final info = _category(json, 'system', 'info', 'systemInfo');
    return PermissionsConfig(
      fileRead: fileRead is Map
          ? FilePermissionConfig.fromJson(Map<String, dynamic>.from(fileRead))
          : null,
      fileWrite: fileWrite is Map
          ? FilePermissionConfig.fromJson(Map<String, dynamic>.from(fileWrite))
          : null,
      http: http is Map
          ? HttpPermissionConfig.fromJson(Map<String, dynamic>.from(http))
          : null,
      websocket: websocket is Map
          ? HttpPermissionConfig.fromJson(Map<String, dynamic>.from(websocket))
          : null,
      shell: shell is Map
          ? ShellPermissionConfig.fromJson(Map<String, dynamic>.from(shell))
          : null,
      clipboard: _declared(_category(json, 'system', 'clipboard', 'clipboard')),
      notification:
          _declared(_category(json, 'system', 'notification', 'notification')),
      systemInfo: _declared(info),
      systemInfoItems: info is List && info.isNotEmpty ? _strings(info) : null,
    );
  }

  /// The declaration of `<group>.<name>`, whichever spelling carries it.
  static dynamic _category(
    Map<String, dynamic> json,
    String group,
    String name,
    String shortName,
  ) {
    final dotted = json['$group.$name'];
    if (dotted != null) return dotted;
    final nested = json[group];
    if (nested is Map && nested[name] != null) return nested[name];
    return json[shortName];
  }

  /// Whether a category without settings of its own is declared: `true`, a
  /// non-empty list of the items it covers, or an object.
  static bool? _declared(dynamic value) {
    if (value == null) return null;
    if (value is bool) return value;
    if (value is List) return value.isNotEmpty;
    return value is Map;
  }

  Map<String, dynamic> toJson() {
    return {
      if (fileRead != null) 'file.read': fileRead!.toJson(),
      if (fileWrite != null) 'file.write': fileWrite!.toJson(),
      if (http != null) 'http': http!.toJson(),
      if (websocket != null) 'network.websocket': websocket!.toJson(),
      if (shell != null) 'shell': shell!.toJson(),
      if (clipboard != null) 'clipboard': clipboard,
      if (notification != null) 'notification': notification,
      if (systemInfo != null) 'systemInfo': systemInfoItems ?? systemInfo,
    };
  }
}

/// File permission configuration
class FilePermissionConfig {
  /// Allowed paths for file access
  final List<String>? allowedPaths;

  /// Allowed file extensions
  final List<String>? allowedExtensions;

  /// Maximum file size in bytes (for write)
  final int? maxSize;

  /// Whether to require user confirmation
  final bool? requireConfirmation;

  FilePermissionConfig({
    this.allowedPaths,
    this.allowedExtensions,
    this.maxSize,
    this.requireConfirmation,
  });

  factory FilePermissionConfig.fromJson(Map<String, dynamic> json) {
    return FilePermissionConfig(
      allowedPaths: _strings(json['allowedPaths'] ?? json['paths']),
      allowedExtensions:
          _strings(json['allowedExtensions'] ?? json['extensions']),
      maxSize: parseByteSize(json['maxSize']),
      requireConfirmation: json['requireConfirmation'] as bool?,
    );
  }

  /// A size in bytes from a number or from text with a unit — `"10MB"`,
  /// `"512 KB"`, `"1.5GB"`. Units are powers of 1024; text without a unit is
  /// bytes. Null when [value] is absent. A value that is not a size throws
  /// a [FormatException]: a limit that cannot be read is not read as no limit.
  static int? parseByteSize(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toInt();
    if (value is! String) {
      throw FormatException('maxSize is not a size', value);
    }
    final match = RegExp(r'^\s*(\d+(?:\.\d+)?)\s*([kmgt]?)(?:i?b)?\s*$',
            caseSensitive: false)
        .firstMatch(value);
    if (match == null) {
      throw FormatException('maxSize is not a size', value);
    }
    const powers = {'': 0, 'k': 1, 'm': 2, 'g': 3, 't': 4};
    var bytes = double.parse(match.group(1)!);
    for (var i = powers[match.group(2)!.toLowerCase()]!; i > 0; i--) {
      bytes *= 1024;
    }
    return bytes.round();
  }

  Map<String, dynamic> toJson() {
    return {
      if (allowedPaths != null) 'allowedPaths': allowedPaths,
      if (allowedExtensions != null) 'allowedExtensions': allowedExtensions,
      if (maxSize != null) 'maxSize': maxSize,
      if (requireConfirmation != null)
        'requireConfirmation': requireConfirmation,
    };
  }
}

/// HTTP permission configuration
class HttpPermissionConfig {
  /// Allowed domains for HTTP requests
  final List<String>? allowedDomains;

  /// Blocked domains
  final List<String>? blockedDomains;

  /// Allowed HTTP methods
  final List<String>? allowedMethods;

  /// Whether to block localhost by default
  final bool blockLocalhost;

  HttpPermissionConfig({
    this.allowedDomains,
    this.blockedDomains,
    this.allowedMethods,
    this.blockLocalhost = true,
  });

  factory HttpPermissionConfig.fromJson(Map<String, dynamic> json) {
    return HttpPermissionConfig(
      allowedDomains: _strings(json['allowedDomains'] ?? json['domains']),
      blockedDomains: _strings(json['blockedDomains']),
      allowedMethods: _strings(json['allowedMethods'] ?? json['methods']),
      blockLocalhost: json['blockLocalhost'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (allowedDomains != null) 'allowedDomains': allowedDomains,
      if (blockedDomains != null) 'blockedDomains': blockedDomains,
      if (allowedMethods != null) 'allowedMethods': allowedMethods,
      'blockLocalhost': blockLocalhost,
    };
  }
}

/// Shell execution permission configuration
class ShellPermissionConfig {
  /// Allowed commands (exact match or prefix)
  final List<String>? allowedCommands;

  /// Allowed working directories
  final List<String>? allowedWorkingDirs;

  /// Maximum execution timeout in milliseconds
  final int? timeout;

  /// Whether to require user confirmation
  final bool requireConfirmation;

  /// Denied argument values (PM-13)
  final List<String>? denyArgs;

  /// Allowed argument regex patterns (PM-13)
  final List<String>? allowArgPatterns;

  ShellPermissionConfig({
    this.allowedCommands,
    this.allowedWorkingDirs,
    this.timeout,
    this.requireConfirmation = true,
    this.denyArgs,
    this.allowArgPatterns,
  });

  factory ShellPermissionConfig.fromJson(Map<String, dynamic> json) {
    // Support nested args config: { "args": { "deny": [...], "allowPatterns": [...] } }
    final argsConfig = json['args'] as Map<String, dynamic>?;

    return ShellPermissionConfig(
      allowedCommands: _strings(json['allowedCommands'] ?? json['commands']),
      allowedWorkingDirs:
          (json['allowedWorkingDirs'] as List<dynamic>?)?.cast<String>(),
      timeout: json['timeout'] as int?,
      requireConfirmation: json['requireConfirmation'] as bool? ?? true,
      denyArgs: (argsConfig?['deny'] as List<dynamic>?)?.cast<String>() ??
          (json['denyArgs'] as List<dynamic>?)?.cast<String>(),
      allowArgPatterns:
          (argsConfig?['allowPatterns'] as List<dynamic>?)?.cast<String>() ??
              (json['allowArgPatterns'] as List<dynamic>?)?.cast<String>(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (allowedCommands != null) 'allowedCommands': allowedCommands,
      if (allowedWorkingDirs != null) 'allowedWorkingDirs': allowedWorkingDirs,
      if (timeout != null) 'timeout': timeout,
      'requireConfirmation': requireConfirmation,
      if (denyArgs != null || allowArgPatterns != null)
        'args': {
          if (denyArgs != null) 'deny': denyArgs,
          if (allowArgPatterns != null) 'allowPatterns': allowArgPatterns,
        },
    };
  }
}

/// v1.1: Channel configuration for bidirectional communication
class ChannelConfig {
  /// Channel type (watchFile, watchDirectory, systemMonitor, poll)
  final String type;

  /// Channel-specific parameters
  final Map<String, dynamic>? params;

  /// Action to execute when the channel emits a payload
  /// (canonical name; legacy bundles emitted `onData`).
  final Map<String, dynamic>? onMessage;

  /// Action to execute on error
  final Map<String, dynamic>? onError;

  /// Action to execute when the channel transitions to `connected`
  /// (`onConnect`).
  final Map<String, dynamic>? onConnect;

  /// Action to execute when the channel transitions to `disconnected`
  /// (graceful or error-driven).
  final Map<String, dynamic>? onDisconnect;

  /// Legacy alias of [onMessage]. Older bundles emitted `onData`; new
  /// code reads [onMessage].
  Map<String, dynamic>? get onData => onMessage;

  /// State path to store channel data
  final String? statePath;

  /// Whether channel is initially active (from lifecycle.autoStart or autoStart)
  final bool autoStart;

  /// Whether channel is automatically cleaned up when screen is destroyed
  /// (from lifecycle.autoDispose or autoDispose, default: true per spec)
  final bool autoDispose;

  /// Backpressure configuration for high-frequency channels
  final Map<String, dynamic>? backpressure;

  /// Full lifecycle configuration map (autoStart, autoDispose, restartOnError, etc.)
  final Map<String, dynamic>? lifecycle;

  ChannelConfig({
    required this.type,
    this.params,
    this.onMessage,
    this.onError,
    this.onConnect,
    this.onDisconnect,
    this.statePath,
    this.autoStart = false,
    this.autoDispose = false,
    this.backpressure,
    this.lifecycle,
  });

  factory ChannelConfig.fromJson(Map<String, dynamic> json) {
    // Support both flat format and lifecycle sub-object format
    final lifecycle = json['lifecycle'] as Map<String, dynamic>?;
    final autoStart =
        lifecycle?['autoStart'] as bool? ?? json['autoStart'] as bool? ?? false;
    final autoDispose = lifecycle?['autoDispose'] as bool? ??
        json['autoDispose'] as bool? ??
        false;

    // Merge lifecycle fields into params for channel_manager to read (backward compat)
    Map<String, dynamic>? params = json['params'] as Map<String, dynamic>?;
    if (lifecycle != null) {
      params = {...?params, ...lifecycle};
    }

    return ChannelConfig(
      type: json['type'] as String,
      params: params,
      // Canonical is `onMessage`. Older bundles use `onData`.
      onMessage: (json['onMessage'] ?? json['onData']) as Map<String, dynamic>?,
      onError: json['onError'] as Map<String, dynamic>?,
      onConnect: json['onConnect'] as Map<String, dynamic>?,
      onDisconnect: json['onDisconnect'] as Map<String, dynamic>?,
      statePath: json['statePath'] as String?,
      autoStart: autoStart,
      autoDispose: autoDispose,
      backpressure: json['backpressure'] as Map<String, dynamic>?,
      lifecycle: lifecycle,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'type': type,
      if (params != null) 'params': params,
      if (onMessage != null) 'onMessage': onMessage,
      if (onError != null) 'onError': onError,
      if (onConnect != null) 'onConnect': onConnect,
      if (onDisconnect != null) 'onDisconnect': onDisconnect,
      if (statePath != null) 'statePath': statePath,
      'autoStart': autoStart,
      'autoDispose': autoDispose,
      if (backpressure != null) 'backpressure': backpressure,
      if (lifecycle != null) 'lifecycle': lifecycle,
    };
  }
}

/// The strings of a declared list, or null when the list is absent.
List<String>? _strings(dynamic value) =>
    value is List ? value.map((item) => item.toString()).toList() : null;
