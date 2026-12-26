/// Client binding resolver for MCP UI DSL v1.1
///
/// Resolves {{client.*}} bindings to client-side values.
library client_binding_resolver;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart'
    show ColorScheme, TextTheme, ThemeData, ThemeExtension;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule;

import '../host/host_parts.dart';
import '../platform/host_platform.dart';
import '../renderer/render_context.dart';
import 'binding_source.dart';

/// Resolves client-side binding expressions
///
/// Nothing read here is kept: every read asks the host again, so a binding
/// never shows a fact the host has since changed or withdrawn. The runtime
/// draws again when the host says something changed.
class ClientBindingResolver implements PathSource {
  /// Host environment ThemeData for resolving host theme color bindings.
  /// This is the theme from the embedding app — everything outside the
  /// MCP UI runtime. Distinct from the DSL-level theme (`theme.colors.*`).
  ThemeData? _hostThemeData;

  /// Told when something `client.*` answers with has changed: the paths
  /// below `client`, or null for any of them.
  void Function(Set<String>? paths)? onChanged;

  /// The orientation last answered; null while none was read.
  String? _orientationRead;

  /// Set the host environment theme for resolving `client.theme.*` color
  /// bindings. Called from the widget tree before the runtime's own
  /// MaterialApp is created.
  void setHostTheme(ThemeData themeData) {
    final previous = _hostThemeData;
    _hostThemeData = themeData;
    if (identical(previous, themeData)) return;
    if (previous != null &&
        previous.brightness == themeData.brightness &&
        previous.colorScheme == themeData.colorScheme &&
        previous.textTheme == themeData.textTheme &&
        mapEquals(previous.extensions, themeData.extensions)) {
      return;
    }
    _changed({'theme'});
  }

  /// Called when the window's metrics changed. Metrics also change with
  /// every step of a keyboard animation; only a turned window counts here.
  void metricsChanged() {
    final read = _orientationRead;
    if (read != null && read != _getOrientation()) _changed({'orientation'});
  }

  /// Called when the system's preferred locales changed.
  void localeChanged() => _changed({'locale'});

  /// Called when the host reported that a device fact or the connectivity
  /// changed.
  void hostChanged() => _changed();

  void _changed([Set<String>? paths]) => onChanged?.call(paths);

  /// The host's device facts (spec 06 §6.6): the working directory, the
  /// user's name, the OS version, the path separator and `env.*` are the
  /// host's to hand out, by name, for the scope the binding stands in. Null
  /// where the host supplies no part, and those bindings then resolve to
  /// null.
  Object? Function(String name, PermissionScope scope)? hostFact;

  /// The host's connectivity, as `(status, type)` words; null where the host
  /// supplies none.
  (String status, String type)? Function()? hostConnectivity;

  /// Whether the document declared `system.info`. Kept for hosts that read
  /// it; which facts a document may read is decided by the host's part.
  bool _systemInfoGranted = false;

  /// Whether the document declared `system.info`.
  bool get systemInfoDeclared => _systemInfoGranted;

  /// Records whether the document declared `system.info`.
  void setSystemInfoPermission(bool granted) {
    _systemInfoGranted = granted;
  }

  Object? _fact(String name, PermissionScope Function() scope) {
    final source = hostFact;
    if (source == null) return null;
    try {
      return source(name, scope());
    } catch (_) {
      return null;
    }
  }

  // --- What actions left behind (spec 08 §8.5) ---------------------------

  /// Results by the connection they were obtained under: an embedded
  /// subtree does not read what the application's own actions returned.
  final Map<Object?, Map<String, Object?>> _files = {};
  final Map<Object?, Map<String, Object?>> _system = {};

  static Object? _ownerOf(PermissionScope scope) => scope.origin?['connection'];

  /// Keeps the metadata of a file an action selected, read or wrote, under
  /// `client.file.<slot>`: `lastSelected`, `lastRead` or `lastWritten`. The
  /// content is not kept.
  void recordFile(
      String slot, Map<String, dynamic> result, PermissionScope scope) {
    final path = result['path']?.toString();
    (_files[_ownerOf(scope)] ??= {})[slot] = <String, dynamic>{
      if (path != null && result['name'] == null)
        'name': path.split(RegExp(r'[/\\]')).last,
      for (final entry in result.entries)
        if (entry.key != 'content') entry.key: entry.value,
    };
    _changed({'file'});
  }

  /// Keeps what `client.getSystemInfo` returned, under
  /// `client.system.<item>`. An item a later call does not ask for stays.
  void recordSystemInfo(Map<String, dynamic> info, PermissionScope scope) {
    (_system[_ownerOf(scope)] ??= {}).addAll(info);
    _changed({'system'});
  }

  /// Forgets what actions left behind.
  void forgetResults() {
    _files.clear();
    _system.clear();
  }

  /// Check if a binding expression is a client binding
  ///
  /// Only a plain path is one: `{{client.theme == 'dark'}}` is an expression
  /// that reads the path, and is evaluated as one.
  bool isClientBinding(String expression) => extractPath(expression) != null;

  /// Extract the client binding path from an expression
  String? extractPath(String expression) =>
      BindingPath.ofBinding(expression, 'client')?.name;

  @override
  bool owns(BindingPath path, RenderContext context) => handles(path.name);

  @override
  Object? read(BindingPath path, RenderContext context) =>
      resolvePath(path.name, scope: () => context.documentScope.permission);

  /// Whether [path] — what follows `client.` — is one this resolver
  /// answers. A document's own state under `client` (`client.name`) is read
  /// as state.
  bool handles(String path) =>
      _paths.contains(path) ||
      _families.any((family) => path.startsWith(family));

  /// Resolve a client binding expression. [scope] is where the binding
  /// stands; it is asked for only by the paths that depend on it.
  dynamic resolve(String expression, {PermissionScope Function()? scope}) {
    final path = extractPath(expression);
    return path == null ? null : resolvePath(path, scope: scope);
  }

  /// Resolve [path], what follows `client.`.
  dynamic resolvePath(String path, {PermissionScope Function()? scope}) =>
      _resolveValue(path, scope ?? () => PermissionScope.none);

  /// Resolve a value by path
  dynamic _resolveValue(String path, PermissionScope Function() scope) {
    switch (path) {
      case 'workingDirectory':
        return _fact('workingDirectory', scope)?.toString();

      case 'userName':
        return _fact('userName', scope)?.toString();

      case 'platform':
      case 'platform.category':
        return HostPlatform.category;

      // Raw OS name (per spec: client.platform.os, client.system.os)
      case 'platform.os':
      case 'system.os':
        return HostPlatform.name;

      case 'locale':
        return _getLocale(scope().dslVersion);

      case 'theme':
      case 'theme.mode':
        return _getTheme();

      case 'orientation':
        return _orientationRead = _getOrientation();

      case 'isWeb':
        return HostPlatform.isWeb;

      case 'isDebug':
        return kDebugMode;

      case 'isRelease':
        return kReleaseMode;

      case 'isProfile':
        return kProfileMode;

      // Network bindings (per spec: client.network.status, client.network.type)
      case 'network.status':
        return hostConnectivity?.call()?.$1 ?? 'online';

      case 'network.type':
        return hostConnectivity?.call()?.$2 ?? 'unknown';

      case 'file.separator':
        return _fact('pathSeparator', scope)?.toString();

      case 'system.version':
        return _fact('osVersion', scope)?.toString();
    }

    if (path.startsWith('theme.')) return _getThemeToken(path.substring(6));
    if (path.startsWith('env.')) {
      return _getEnvVariable(path.substring(4), scope);
    }
    if (path.startsWith('file.')) {
      return _within(_files[_ownerOf(scope())], path.substring(5));
    }
    if (path.startsWith('system.')) {
      return _within(_system[_ownerOf(scope())], path.substring(7));
    }
    return null;
  }

  static Object? _within(Object? value, String path) =>
      BindingPath.walk(value, path.split('.'));

  /// The system locale. From DSL 1.5 on it is the BCP 47 tag the spec names
  /// (`en-US`, 08 §8.5); a document that declares an earlier version may
  /// compare it against the underscored form and keeps receiving that.
  String _getLocale(String? dslVersion) {
    final locale = PlatformDispatcher.instance.locale;
    return DslRule.localeTag.holds(dslVersion)
        ? locale.toLanguageTag()
        : locale.toString();
  }

  /// Get the system theme (light/dark)
  String _getTheme() {
    // The HOST's theme when the host supplied one, and only then the OS
    // preference. Every other `client.theme.*` path reads `_hostThemeData`, so
    // reading the platform here made one namespace disagree with itself: an app
    // running dark on a light OS reported `mode: light` beside dark colours,
    // and a document that picks its own asset from the mode picked the wrong
    // one.
    final host = _hostThemeData;
    if (host != null) {
      return host.brightness == Brightness.dark ? 'dark' : 'light';
    }
    try {
      final brightness =
          SchedulerBinding.instance.platformDispatcher.platformBrightness;
      return brightness == Brightness.dark ? 'dark' : 'light';
    } catch (_) {
      return 'light';
    }
  }

  /// A host theme token by what follows `theme.`: a flat slot (08 §8.5),
  /// `color.<role>` or `typography.<role>` (05 §5.15). Read from the
  /// embedding app's theme, never from the DSL ThemeManager; null where the
  /// host set none.
  Object? _getThemeToken(String token) {
    final theme = _hostThemeData;
    if (theme == null) return null;
    if (token.startsWith('typography.')) {
      final path = token.substring(11);
      final dot = path.indexOf('.');
      final style = _textStyle(
          theme.textTheme, dot < 0 ? path : path.substring(0, dot));
      return dot < 0 ? style : _within(style, path.substring(dot + 1));
    }
    final role = token.startsWith('color.') ? token.substring(6) : token;
    final color = _roleColor(theme.colorScheme, role) ??
        _extensionColor(theme, role);
    return color == null ? null : _hex(color);
  }

  static String _hex(Color color) {
    String channel(double value) =>
        (value * 255).round().toRadixString(16).padLeft(2, '0');
    return '#${channel(color.r)}${channel(color.g)}${channel(color.b)}';
  }

  static Color? _roleColor(ColorScheme cs, String role) => switch (role) {
        'background' => cs.surface,
        'foreground' => cs.onSurface,
        'primary' => cs.primary,
        'onPrimary' || 'textOnPrimary' => cs.onPrimary,
        'primaryContainer' => cs.primaryContainer,
        'onPrimaryContainer' => cs.onPrimaryContainer,
        'secondary' => cs.secondary,
        'onSecondary' || 'textOnSecondary' => cs.onSecondary,
        'secondaryContainer' => cs.secondaryContainer,
        'onSecondaryContainer' => cs.onSecondaryContainer,
        'tertiary' => cs.tertiary,
        'onTertiary' => cs.onTertiary,
        'tertiaryContainer' => cs.tertiaryContainer,
        'onTertiaryContainer' => cs.onTertiaryContainer,
        'error' => cs.error,
        'onError' || 'textOnError' => cs.onError,
        'errorContainer' => cs.errorContainer,
        'onErrorContainer' => cs.onErrorContainer,
        'surface' => cs.surface,
        'onSurface' ||
        'onBackground' ||
        'textOnSurface' ||
        'textOnBackground' =>
          cs.onSurface,
        'onSurfaceVariant' => cs.onSurfaceVariant,
        'surfaceTint' => cs.surfaceTint,
        'surfaceBright' => cs.surfaceBright,
        'surfaceDim' => cs.surfaceDim,
        'surfaceContainerLowest' => cs.surfaceContainerLowest,
        'surfaceContainerLow' => cs.surfaceContainerLow,
        'surfaceContainer' => cs.surfaceContainer,
        'surfaceContainerHigh' => cs.surfaceContainerHigh,
        'surfaceContainerHighest' ||
        'surfaceVariant' =>
          cs.surfaceContainerHighest,
        'outline' => cs.outline,
        'outlineVariant' => cs.outlineVariant,
        'inverseSurface' => cs.inverseSurface,
        'onInverseSurface' || 'inverseOnSurface' => cs.onInverseSurface,
        'inversePrimary' => cs.inversePrimary,
        'shadow' => cs.shadow,
        'scrim' => cs.scrim,
        _ => null,
      };

  /// A role Material 3 has no counterpart for, from the theme extension of
  /// the host that has a colour of that name. With none it is null: the
  /// roles derive from nothing (05 §5.3.1).
  static Color? _extensionColor(ThemeData theme, String role) {
    for (final Object extension in theme.extensions.values) {
      final color = _colorNamed(extension as ThemeExtension<dynamic>, role);
      if (color != null) return color;
    }
    return null;
  }

  static Color? _colorNamed(dynamic extension, String role) {
    try {
      final Object? value = switch (role) {
        'success' => extension.success,
        'onSuccess' => extension.onSuccess,
        'warning' => extension.warning,
        'onWarning' => extension.onWarning,
        'info' => extension.info,
        'onInfo' => extension.onInfo,
        'muted' => extension.muted,
        _ => null,
      };
      return value is Color ? value : null;
      // The extension's type is the host's own; one without the member
      // simply does not answer for the role.
      // ignore: avoid_catching_errors
    } on NoSuchMethodError {
      return null;
    }
  }

  /// A host text style in the DSL's TextStyle fields (05 §5.4.2).
  static Map<String, dynamic>? _textStyle(TextTheme theme, String role) {
    final style = switch (role) {
      'displayLarge' => theme.displayLarge,
      'displayMedium' => theme.displayMedium,
      'displaySmall' => theme.displaySmall,
      'headlineLarge' => theme.headlineLarge,
      'headlineMedium' => theme.headlineMedium,
      'headlineSmall' => theme.headlineSmall,
      'titleLarge' => theme.titleLarge,
      'titleMedium' => theme.titleMedium,
      'titleSmall' => theme.titleSmall,
      'bodyLarge' => theme.bodyLarge,
      'bodyMedium' => theme.bodyMedium,
      'bodySmall' => theme.bodySmall,
      'labelLarge' => theme.labelLarge,
      'labelMedium' => theme.labelMedium,
      'labelSmall' => theme.labelSmall,
      _ => null,
    };
    if (style == null) return null;
    return <String, dynamic>{
      if (style.fontFamily != null) 'fontFamily': style.fontFamily,
      if (style.fontSize != null) 'fontSize': style.fontSize,
      if (style.fontWeight != null) 'fontWeight': style.fontWeight!.value,
      if (style.height != null) 'lineHeight': style.height,
      if (style.letterSpacing != null) 'letterSpacing': style.letterSpacing,
    };
  }

  /// Get the current device orientation
  String _getOrientation() {
    try {
      final window = WidgetsBinding.instance.platformDispatcher.views.first;
      final size = window.physicalSize;
      if (size.width > size.height) return 'landscape';
      return 'portrait';
    } catch (_) {
      return 'portrait';
    }
  }

  /// Safe allowlist of environment variable names that may be exposed.
  /// Variables not on this list return null to prevent secret leakage.
  static const _envAllowlist = {
    'HOME',
    'LANG',
    'LANGUAGE',
    'LC_ALL',
    'LC_CTYPE',
    'LOGNAME',
    'PATH',
    'PWD',
    'SHELL',
    'TERM',
    'TMPDIR',
    'TZ',
    'USER',
    'USERNAME',
  };

  /// Blocked patterns — variable names containing these substrings
  /// are never exposed, even if added to a custom allowlist.
  static const _envBlockedPatterns = [
    'KEY',
    'SECRET',
    'TOKEN',
    'PASSWORD',
    'CREDENTIAL',
    'AUTH',
  ];

  /// Get an environment variable (permission-gated, allowlist-restricted)
  /// The name is held to the safe allowlist before the host is asked (spec
  /// 18 §18.3.6); whether this document may read it is the host's to decide.
  String? _getEnvVariable(String name, PermissionScope Function() scope) =>
      isEnvNameAllowed(name) ? _fact('env.$name', scope)?.toString() : null;

  /// Whether an environment variable name is one the standard policy hands
  /// out: on the allowlist and matching no blocked pattern.
  static bool isEnvNameAllowed(String name) {
    final upper = name.toUpperCase();
    for (final blocked in _envBlockedPatterns) {
      if (upper.contains(blocked)) return false;
    }
    return _envAllowlist.contains(upper);
  }

  static const Set<String> _paths = {
    'workingDirectory',
    'userName',
    'platform',
    'locale',
    'theme',
    'theme.mode',
    'theme.background',
    'theme.foreground',
    'theme.primary',
    'theme.secondary',
    'theme.surface',
    'theme.onSurface',
    'theme.error',
    'theme.success',
    'theme.warning',
    'theme.info',
    'theme.muted',
    'theme.textOnPrimary',
    'theme.textOnSecondary',
    'theme.textOnBackground',
    'theme.textOnSurface',
    'theme.textOnError',
    'platform.category',
    'platform.os',
    'orientation',
    'network.status',
    'network.type',
    'file.separator',
    'file.lastSelected',
    'file.lastRead',
    'file.lastWritten',
    'system.os',
    'system.version',
    'isWeb',
    'isDebug',
    'isRelease',
    'isProfile',
  };

  static const List<String> _families = [
    'env.',
    'theme.',
    'system.',
    'file.lastSelected.',
    'file.lastRead.',
    'file.lastWritten.',
  ];

  /// Get all supported client binding paths
  static List<String> get supportedPaths => [
        ..._paths,
        'theme.color.*',
        'theme.typography.*',
        'file.lastSelected.*',
        'file.lastRead.*',
        'file.lastWritten.*',
        'system.*',
        'env.*',
      ];

  /// Get all current client values
  Map<String, dynamic> getAllValues({PermissionScope Function()? scope}) => {
        for (final path in _paths)
          path: _resolveValue(path, scope ?? () => PermissionScope.none),
      };
}
