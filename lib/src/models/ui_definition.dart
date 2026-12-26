library ui_definition;

import '../form_factor/form_factor.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' as core;
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show ChannelDefinition, PermissionsConfig;
import 'app_metadata.dart';

// The `permissions` declaration model lives in flutter_mcp_ui_core, where a
// host reads it; it is part of this library's surface as before.
export 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show
        PermissionsConfig,
        FilePermissionConfig,
        HttpPermissionConfig,
        ShellPermissionConfig;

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

  /// Whether the document wrote a `"version"` of its own. A page that wrote
  /// none is judged by the application's.
  final bool declaresVersion;

  /// What the `permissions` declaration carries that is not read
  /// ([PermissionsConfig.problems]); reported to the host, never a reason to
  /// refuse the document.
  final List<core.PermissionDeclarationProblem> permissionProblems;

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
    this.declaresVersion = false,
    this.permissionProblems = const [],
    this.permissions,
    this.channels,
    this.resources,
  });

  /// The `resources` the definition declares (03 §3.5.6), as written.
  final Map<String, dynamic>? resources;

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
        'sync',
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
      for (final key in PageDefinition.eventKeys) {
        if (json[key] != null) properties[key] = json[key];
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
      declaresVersion: json['version'] is String,
      permissionProblems: PermissionsConfig.problems(json['permissions']),
      permissions: json['permissions'] is Map
          ? PermissionsConfig.fromJson(
              Map<String, dynamic>.from(json['permissions'] as Map))
          : null,
      channels: channels,
      resources: json['resources'] is Map
          ? Map<String, dynamic>.from(json['resources'] as Map)
          : null,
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
      if (resources != null) 'resources': resources,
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

  /// The `resources` the page declares (03 §3.5.6), as written.
  final Map<String, dynamic>? resources;

  /// `responsive.formFactor` (§14.1.3); null for `auto` or absent.
  final FormFactor? formFactorPin;

  /// The page's own permission declaration (§8.4.2); null when it declares
  /// none. It governs the client actions fired from this page.
  final PermissionsConfig? permissions;

  /// The DSL version the page declares, resolved (§1.7.1); null where it
  /// declares none and the application's stands.
  final String? declaredVersion;

  /// What the page's `permissions` declaration carries that is not read.
  final List<core.PermissionDeclarationProblem> permissionProblems;

  /// What the page declares of events, by [eventKeys].
  final Map<String, dynamic> events;

  static const List<String> eventKeys = [
    'on',
    'onOrientationChange',
    'lockOrientation',
  ];

  PageDefinition({
    super.title,
    super.route,
    required super.content,
    super.themeOverride,
    Map<String, dynamic>? initialState,
    Map<String, dynamic>? declaredState,
    this.lifecycleDef,
    this.channels,
    this.resources,
    this.formFactorPin,
    this.permissions,
    this.declaredVersion,
    this.permissionProblems = const [],
    this.events = const {},
  }) : super(
          // The whole `state` block: `computed` and `watchers` beside
          // `initial` (03 §3.8, §3.9).
          state: declaredState ??
              (initialState != null ? {'initial': initialState} : null),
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
      declaredState: definition.state,
      lifecycleDef: definition.effectiveLifecycle,
      channels: definition.channels,
      resources: definition.resources,
      formFactorPin: FormFactor.pinOf(props['responsive']),
      permissions: definition.permissions,
      declaredVersion:
          definition.declaresVersion ? definition.dslVersion : null,
      permissionProblems: definition.permissionProblems,
      events: {
        for (final key in eventKeys)
          if (props[key] != null) key: props[key],
      },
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

  /// State path the latest payload is written to: the definition's
  /// `binding` (08 §8.6.1).
  final String? statePath;

  /// The server tool a `client.poll` calls on each tick (08 §8.6.1).
  final String? tool;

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
    this.tool,
    this.autoStart = false,
    this.autoDispose = false,
    this.backpressure,
    this.lifecycle,
  });

  /// This definition with [params] in place of its own.
  ChannelConfig withParams(Map<String, dynamic> params) => ChannelConfig(
        type: type,
        params: params,
        onMessage: onMessage,
        onError: onError,
        onConnect: onConnect,
        onDisconnect: onDisconnect,
        statePath: statePath,
        tool: tool,
        autoStart: autoStart,
        autoDispose: autoDispose,
        backpressure: backpressure,
        lifecycle: lifecycle,
      );

  /// What a permission decision about this channel is scoped to, as the
  /// prompt of the matching action scopes it: the path of a watch, the host
  /// of a socket. Null where the channel names no target.
  String? get target {
    switch (type) {
      case 'client.watchFile':
      case 'client.watchDirectory':
        return params?['path'] as String?;
      case 'client.websocket':
        final url = params?['url'] as String?;
        return url == null ? null : Uri.tryParse(url)?.host;
      default:
        return null;
    }
  }

  /// A callback slot as one action. A slot takes one action or a list of
  /// them, and a list is a `sequence`, as every action slot of a document
  /// reads.
  static Map<String, dynamic>? callbackOf(Object? raw) {
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is List) {
      final actions = [
        for (final entry in raw.whereType<Map>())
          Map<String, dynamic>.from(entry),
      ];
      if (actions.isEmpty) return null;
      if (actions.length == 1) return actions.first;
      return <String, dynamic>{'type': 'sequence', 'actions': actions};
    }
    return null;
  }

  factory ChannelConfig.fromJson(Map<String, dynamic> json) {
    final read = ChannelDefinition.fromJson(
        {...json, 'type': json['type'] ?? ''});
    final lifecycle = read.lifecycle;
    // The lifecycle is read beside the parameters by the channel's run.
    final params = {...?read.params, ...?lifecycle};
    return ChannelConfig(
      type: read.type,
      params: params.isEmpty ? null : params,
      onMessage: callbackOf(read.onMessage),
      onError: callbackOf(read.onError),
      onConnect: callbackOf(read.onConnect),
      onDisconnect: callbackOf(read.onDisconnect),
      statePath: read.binding,
      tool: read.tool,
      autoStart: read.autoStart,
      autoDispose: lifecycle?['autoDispose'] == true,
      backpressure: read.backpressure,
      lifecycle: lifecycle,
    );
  }

  /// The channels a definition declares, by name; null where it declares
  /// none.
  static Map<String, ChannelConfig>? mapOf(Object? channels) => channels is Map
      ? {
          for (final entry in channels.entries)
            if (entry.value is Map)
              '${entry.key}': ChannelConfig.fromJson(
                  Map<String, dynamic>.from(entry.value as Map)),
        }
      : null;

  Map<String, dynamic> toJson() {
    return {
      'type': type,
      if (params != null) 'params': params,
      if (onMessage != null) 'onMessage': onMessage,
      if (onError != null) 'onError': onError,
      if (onConnect != null) 'onConnect': onConnect,
      if (onDisconnect != null) 'onDisconnect': onDisconnect,
      if (statePath != null) 'binding': statePath,
      if (tool != null) 'tool': tool,
      'autoStart': autoStart,
      'autoDispose': autoDispose,
      if (backpressure != null) 'backpressure': backpressure,
      if (lifecycle != null) 'lifecycle': lifecycle,
    };
  }
}
