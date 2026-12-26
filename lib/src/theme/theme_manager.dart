import '../utils/color_parser.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart';

import '../presentation/presentation_layer.dart';
import '../utils/mcp_logger.dart';
import '../state/state_manager.dart';
import '../assets/asset_resolver.dart';
import 'font_registry.dart';
import 'theme_builder.dart';
import 'font_features.dart';

/// Theme manager for the DSL theme block.
///
/// Holds a strongly-typed [ThemeDefinition] (M3 14-domain — color, typography,
/// spacing, shape, elevation, motion, density, breakpoints, border, opacity,
/// focusRing, zIndex, component) plus its serialized JSON form for path-based
/// resolution of `{{theme.*}}` bindings.
///
/// Mode resolution (spec §5.2), one rule for every reader:
///   1. the document's mode: when the declared `theme.mode` is a binding
///      (`{{app.themeMode}}`), the state value it names — a value other than
///      `light` / `dark` / `system` counts as `system`; otherwise the state
///      key `theme.mode` when it holds one of those three (kept for bundles
///      that already write it), else the declared literal;
///   2. when that is `system`: the host's brightness ([setHostBrightness]),
///      else the platform brightness.
/// A host that is itself "the system" for its bundles (a player whose
/// light/dark setting the bundle should follow) reports through
/// [setHostBrightness]; a bundle that chose `light` or `dark` keeps it.
///
/// A document embedded through `view` gets a layer of its own
/// ([ThemeManager.embedded], spec 05 §5.2.1, 06 §6.11.5): its own tokens
/// first, the embedder's for what it does not declare, and an enforcing layer
/// above before both. A layer's color scheme is one unit.
class ThemeManager with ChangeNotifier, PresentationLayer<ThemeManager> {
  final MCPLogger _logger = MCPLogger('ThemeManager');

  static final ThemeManager _instance = ThemeManager._internal();
  factory ThemeManager() => _instance;
  static ThemeManager get instance => _instance;

  ThemeManager._internal();

  /// A theme of its own, not the process-wide [instance].
  ///
  /// Each runtime engine holds one. With one shared instance, every document
  /// on screen drew with the theme of whichever was set up last — two apps
  /// open side by side took each other's palette — and each engine's state
  /// manager replaced the previous one's for `theme.mode` overrides.
  ThemeManager.scoped();

  /// The theme layer of a document embedded below [parent].
  ///
  /// [theme] is the embedded document's own `theme` block (null when it
  /// declares none); [embedderFirst] is `view.theme: "inherit"`;
  /// [stateManager] is the embedded scope's state, which a bound
  /// `theme.mode` reads. Call [detach] when the embedding view goes away.
  ThemeManager.embedded({
    required ThemeManager parent,
    Map<String, dynamic>? theme,
    bool embedderFirst = false,
    StateManager? stateManager,
  }) {
    _layerParent = parent;
    _embedderFirst = embedderFirst;
    _stateManager = stateManager;
    _ownFonts = _fontsOf(theme);
    if (theme != null) {
      _reportRetiredRoles(theme);
      final own = ThemeDefinition.fromJson(theme);
      _ownDefinition = own;
      _enforce = own.enforce;
      _modeBinding = _modeBindingPath(own.mode);
      _ownMode = _modeBinding == null ? own.mode : null;
    }
    parent.addListener(_onParentChanged);
    _rebuildLayer();
  }

  // ---------------------------------------------------------------------------
  // Presentation chain (06 §6.11.5)
  // ---------------------------------------------------------------------------

  ThemeManager? _layerParent;
  bool _embedderFirst = false;

  /// `theme.enforce` of this layer's document.
  bool _enforce = false;

  /// The host enforces its brightness over every document's mode.
  bool _hostEnforced = false;

  /// An embedded layer's own declared theme, or null when it declares none.
  ThemeDefinition? _ownDefinition;

  /// An embedded layer's own literal mode (null when bound or absent).
  String? _ownMode;

  /// An embedded layer's resolved tokens per mode (`light` / `dark`), the
  /// variant already applied. Null on a top layer.
  Map<String, Map<String, dynamic>>? _flat;

  @override
  ThemeManager? get layerParent => _layerParent;

  @override
  bool get enforcesBelow => _enforce;

  @override
  bool get embedderFirst => _embedderFirst;

  /// Whether this layer's document declares a theme of its own. An embedded
  /// layer without one resolves to exactly its embedder's theme.
  bool get declaresOwnTheme => _ownDefinition != null;

  /// Stops following the layer above. Called when the embedding view is
  /// disposed or replaced.
  void detach() {
    _layerParent?.removeListener(_onParentChanged);
  }

  void _onParentChanged() {
    _rebuildLayer();
    notifyListeners();
  }

  /// Replaces an embedded layer's own theme — the page an embedded
  /// application moved to brings its own `theme` over the application's
  /// (02 §2.13.1). Null = the layer declares none. No effect on a top layer.
  void setLayerTheme(Map<String, dynamic>? theme) {
    if (_layerParent == null) return;
    _ownFonts = _fontsOf(theme);
    if (theme == null) {
      _ownDefinition = null;
      _enforce = false;
      _modeBinding = null;
      _ownMode = null;
    } else {
      _reportRetiredRoles(theme);
      final own = ThemeDefinition.fromJson(theme);
      _ownDefinition = own;
      _enforce = own.enforce;
      _modeBinding = _modeBindingPath(own.mode);
      _ownMode = _modeBinding == null ? own.mode : null;
    }
    _rebuildLayer();
    _invalidateSchemeCache();
    notifyListeners();
  }

  /// Resolves an embedded layer's tokens for both modes: the layer above,
  /// then this layer's own, then each enforcing layer above, lowest first so
  /// the highest wins.
  void _rebuildLayer() {
    final parent = _layerParent;
    if (parent == null) return;
    invalidateLayerOrder();
    final enforcers = enforcingAbove;
    final flat = <String, Map<String, dynamic>>{};
    for (final mode in const ['light', 'dark']) {
      var merged = Map<String, dynamic>.from(parent._effectiveTokens(mode));
      final own = _ownTokens(mode);
      if (own != null) merged = _overlayLayer(merged, own);
      for (final layer in enforcers.reversed) {
        final tokens = layer._ownTokens(mode);
        if (tokens != null) merged = _overlayLayer(merged, tokens);
      }
      flat[mode] = merged;
    }
    _flat = flat;
    _themeData = flat['light']!;
    _definition = ThemeDefinition.fromJson(flat['light']!);
    _isCustomized = true;
    _invalidateSchemeCache();
  }

  /// This layer's resolved tokens for [mode].
  Map<String, dynamic> _effectiveTokens(String mode) {
    final flat = _flat;
    if (flat != null) return flat[mode]!;
    if (!_isCustomized) {
      final defaults = mode == 'dark'
          ? ThemeDefinition.defaultDark()
          : ThemeDefinition.defaultLight();
      return _flatten(defaults.toJson(), mode);
    }
    return _flatten(_themeData, mode);
  }

  /// The tokens this layer's own document declares for [mode], or null when
  /// it declares no theme.
  Map<String, dynamic>? _ownTokens(String mode) {
    if (_layerParent == null) {
      return _isCustomized ? _flatten(_themeData, mode) : null;
    }
    final own = _ownDefinition;
    return own == null ? null : _flatten(own.toJson(), mode);
  }

  /// One layer's tokens for [mode]: its base with its `light` / `dark`
  /// variant applied, without the keys that are not tokens.
  static Map<String, dynamic> _flatten(Map<String, dynamic> data, String mode) {
    final base = Map<String, dynamic>.from(data)
      ..remove('light')
      ..remove('dark')
      ..remove('mode')
      ..remove('enforce');
    final variant = data[mode];
    if (variant is! Map) return base;
    final tokens = Map<String, dynamic>.from(variant)
      ..remove('mode')
      ..remove('enforce');
    return _deepMerge(base, tokens);
  }

  /// [layer] over [base], token by token — except the color scheme, which
  /// is one unit: roles from two schemes would break the contrast pairs each
  /// was derived to keep (05 §5.2.1).
  static Map<String, dynamic> _overlayLayer(
    Map<String, dynamic> base,
    Map<String, dynamic> layer,
  ) {
    final result = Map<String, dynamic>.from(base);
    if (layer.containsKey('color')) result.remove('color');
    return _deepMerge(result, layer);
  }

  /// This layer's own choice of `light` or `dark`; null for `system` or none.
  String? _declaredMode() {
    final Object? mode;
    if (_layerParent == null) {
      mode = _documentMode();
    } else if (_modeBinding != null) {
      mode = _boundMode();
    } else {
      mode = _ownMode;
    }
    return mode == 'light' || mode == 'dark' ? mode as String : null;
  }

  /// An embedded layer's mode: an enforcing host, then the enforcing layers
  /// above, then its own choice, then the layer above's effective mode.
  String _chainMode() {
    final root = layerRoot;
    final host = root._hostBrightnessOverride;
    if (root._hostEnforced && host != null) {
      return host == Brightness.dark ? 'dark' : 'light';
    }
    for (final layer in enforcingAbove) {
      final mode = layer._declaredMode();
      if (mode != null) return mode;
    }
    return _declaredMode() ?? _layerParent!._resolveEffectiveMode();
  }

  /// Active strongly-typed theme definition.
  ThemeDefinition _definition = ThemeDefinition.defaultLight();

  /// Cached JSON projection of [_definition] for `{{theme.*}}` path traversal.
  Map<String, dynamic> _themeData = ThemeDefinition.defaultLight().toJson();

  /// Theme mode (`light` / `dark` / `system`). Default: `system`.
  String _themeMode = 'system';

  /// Optional state manager — `theme.mode` state override wins over the
  /// declared definition value.
  StateManager? _stateManager;

  /// Host-injected brightness used to resolve `mode: 'system'`.
  Brightness? _hostBrightnessOverride;

  /// `true` once a bundle has supplied a theme via [setTheme] or
  /// [setThemeDefinition]. Distinguishes "bundle declared common-level
  /// colors but no mode-specific variant" (use `_definition` for the
  /// missing mode) from "bundle declared no theme at all" (use the M3
  /// default for that mode so the system toggle still produces a
  /// proper dark scheme).
  bool _isCustomized = false;

  /// Cached derived [ColorScheme] for each brightness, populated lazily
  /// in [_ensureColorScheme]. Used by [getColorValue] to fall back to a
  /// fromSeed-derived M3 28-role palette when a slot is absent from the
  /// bundle's raw `theme.color` map (bundles may declare
  /// only `seed` and a few overrides; the missing roles must derive).
  /// Invalidated on every [setThemeDefinition] / [resetTheme] / [reset]
  /// / [applyOverride] restore so the cache never out-runs the active
  /// definition.
  ColorScheme? _lightSchemeCache;
  ColorScheme? _darkSchemeCache;

  /// Currently active strongly-typed theme.
  ThemeDefinition get definition => _definition;

  /// JSON projection of the active theme (for binding resolution).
  Map<String, dynamic> get theme => _themeData;

  /// Declared theme mode (`light` / `dark` / `system`).
  String get themeMode => _themeMode;

  /// Spec alias.
  String get currentMode => _themeMode;

  /// `theme.breakpoints` (§5.10, §14.1.2): the width each form-factor class
  /// starts at. Null when the document declares none.
  Map<String, dynamic>? get breakpoints {
    final value = getThemeValue('breakpoints');
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  /// Effective mode after resolving `system` against host brightness.
  String get effectiveMode => _resolveEffectiveMode();

  /// Flutter [ThemeMode] equivalent for routing into `MaterialApp`.
  /// Honours a `theme.mode` state override.
  ///
  /// `mode: 'system'` resolves against the embedder's brightness override
  /// (`setHostBrightness`) when present — AppPlayer-class hosts are
  /// themselves "the system" for embedded bundles, so launcher light/dark
  /// toggles propagate. Without an override, falls back to OS platform
  /// brightness via [ThemeMode.system].
  ThemeMode get flutterThemeMode {
    // The same rule as [_resolveEffectiveMode]: the colour tokens and the
    // ambient ColorScheme must come from one brightness, or text resolved
    // through `theme.color.*` and the scheme around it disagree.
    final requested = _requestedMode();
    if (requested == 'system' && _hostBrightnessOverride == null) {
      return ThemeMode.system;
    }
    return _resolveEffectiveMode() == 'dark' ? ThemeMode.dark : ThemeMode.light;
  }

  /// Convert active definition into Flutter [ThemeData] for the active mode.
  ThemeData get currentTheme => toFlutterTheme();

  /// Short fingerprint of the active ThemeManager state. Includes the
  /// identity of `_themeData` (changes when a mutator swaps the active
  /// definition), the declared `_themeMode`, the host brightness
  /// override, and the resolved effective mode at call time.
  ///
  /// Used by the Renderer's cache key (`_extractCacheableContext`) so a
  /// cached `text` / `box` / etc. widget — built with a `Color` baked in
  /// at first render — is invalidated when the active brightness or any
  /// token (typography / shape / color slots) changes. Without this, a
  /// widget cached in light mode survives a mode swap and renders the
  /// old colour on re-mount.
  ///
  /// Cheap: identity hash + a few scalar fields concatenated, no JSON
  /// encoding. Mutators that swap `_themeData` produce a fresh map ref,
  /// so the identity hash changes automatically.
  String get fingerprint {
    final brightness = _resolveEffectiveMode();
    return '${identityHashCode(_themeData)}'
        '|${_requestedMode()}'
        '|${_hostBrightnessOverride?.index ?? -1}'
        '|$brightness';
  }

  // ---------------------------------------------------------------------------
  // Mutators
  // ---------------------------------------------------------------------------

  /// Set the theme from a JSON map (1.3 — 14 domains).
  void setTheme(Map<String, dynamic> theme) {
    _ownFonts = _fontsOf(theme);
    _reportRetiredRoles(theme);
    final def = ThemeDefinition.fromJson(theme);
    setThemeDefinition(def);
  }

  /// Legacy roles still readable but no longer stored.
  ///
  /// Material 3 folded these into the surface family, so
  /// `ColorSchemeDefinition` has no field for them: a value written here is
  /// parsed away and the role answers with its replacement instead. Reading
  /// them still works, which is the point of keeping them — but *writing*
  /// one does nothing, and doing nothing quietly is the part that costs an
  /// author their afternoon. They set `background` to separate the page from
  /// the cards, both come out the same colour, and the document looks correct.
  static const _retiredRoles = <String, String>{
    'background': 'surface',
    'onBackground': 'onSurface',
  };

  void _reportRetiredRoles(Map<String, dynamic> theme) {
    final color = theme['color'];
    if (color is! Map<String, dynamic>) return;
    for (final entry in _retiredRoles.entries) {
      if (!color.containsKey(entry.key)) continue;
      _logger.warning(
        'theme.color.${entry.key} is a legacy role: the value '
        'declared here is not applied — the role resolves as '
        '${entry.value}. Declare ${entry.value} instead.',
      );
    }
  }

  /// Set the theme from a strongly-typed [ThemeDefinition].
  void setThemeDefinition(ThemeDefinition definition) {
    _definition = definition;
    _themeData = definition.toJson();
    if (_enforce != definition.enforce) {
      _enforce = definition.enforce;
      invalidateLayerOrder();
    }
    final binding = _modeBindingPath(definition.mode);
    _modeBinding = binding;
    if (binding != null) {
      _themeMode = 'system';
    } else if (definition.mode != _themeMode) {
      _themeMode = _validateMode(definition.mode);
    }
    _isCustomized = true;
    _invalidateSchemeCache();
    notifyListeners();
  }

  /// Set the theme mode (`light` / `dark` / `system`).
  void setThemeMode(String mode) {
    final validated = _validateMode(mode);
    if (_themeMode == validated && _modeBinding == null) return;
    _themeMode = validated;
    _modeBinding = null;
    notifyListeners();
  }

  /// The state path a declared `theme.mode` binding names, or null when the
  /// mode is a literal.
  String? _modeBinding;

  static String? _modeBindingPath(String mode) {
    final m = RegExp(r'^\{\{\s*([^{}]+?)\s*\}\}$').firstMatch(mode.trim());
    return m?.group(1);
  }

  /// The value a declared mode binding resolves to now: application state is
  /// stored without the `app.` prefix its binding is written with.
  Object? _boundMode() {
    final path = _modeBinding;
    final state = _stateManager;
    if (path == null || state == null) return null;
    return state.get<dynamic>(path) ??
        (path.startsWith('app.')
            ? state.get<dynamic>(path.substring(4))
            : null);
  }

  /// Spec alias.
  void setMode(String mode) => setThemeMode(mode);

  /// The host's brightness, used when the document's mode is `system`
  /// (the host is the system its bundles follow). A document that chose
  /// `light` or `dark` keeps its choice unless the host enforces its
  /// brightness ([enforceHostBrightness]). Pass `null` to fall back to the
  /// platform brightness.
  void setHostBrightness(Brightness? brightness) {
    if (_hostBrightnessOverride == brightness) return;
    _hostBrightnessOverride = brightness;
    notifyListeners();
  }

  /// The host's user asked for its brightness everywhere: while [enforce] is
  /// true and the host has a brightness, it comes before every document's
  /// mode, embedded ones included (06 §6.11.5). Independent of
  /// [setHostBrightness], so a brightness update keeps the setting.
  void enforceHostBrightness(bool enforce) {
    if (_hostEnforced == enforce) return;
    _hostEnforced = enforce;
    notifyListeners();
  }

  /// Whether the host's brightness is enforced over documents' modes.
  bool get hostBrightnessEnforced => _hostEnforced;

  /// Hook invoked when the OS platform brightness toggles. Only meaningful
  /// when the requested mode is `system` and no host brightness is set.
  void notifyBrightnessChanged() {
    if (_requestedMode() != 'system' || _hostBrightnessOverride != null) return;
    notifyListeners();
  }

  /// Wire the state manager so `theme.mode` state overrides the declared mode.
  void setStateManager(StateManager stateManager) {
    _stateManager = stateManager;
  }

  /// Reset to defaults.
  void resetTheme() {
    _ownFonts = null;
    _definition = ThemeDefinition.defaultLight();
    _themeData = _definition.toJson();
    _themeMode = 'system';
    _modeBinding = null;
    _enforce = false;
    invalidateLayerOrder();
    _isCustomized = false;
    _invalidateSchemeCache();
    notifyListeners();
  }

  /// Test-only reset.
  void reset() {
    _ownFonts = null;
    _definition = ThemeDefinition.defaultLight();
    _themeData = _definition.toJson();
    _themeMode = 'system';
    _modeBinding = null;
    _hostBrightnessOverride = null;
    _hostEnforced = false;
    _enforce = false;
    invalidateLayerOrder();
    _stateManager = null;
    _isCustomized = false;
    _invalidateSchemeCache();
  }

  /// Apply a page-level override (deep merge) and return a
  /// restore callback.
  VoidCallback applyOverride(Map<String, dynamic> override) {
    final previousDef = _definition;
    final previousData = Map<String, dynamic>.from(_themeData);
    final previousMode = _themeMode;

    final merged = _deepMerge(_themeData, override);
    final mergedDef = ThemeDefinition.fromJson(merged);
    setThemeDefinition(mergedDef);

    return () {
      _definition = previousDef;
      _themeData = previousData;
      _themeMode = previousMode;
      _invalidateSchemeCache();
      notifyListeners();
    };
  }

  // ---------------------------------------------------------------------------
  // Bindings
  // ---------------------------------------------------------------------------

  /// Resolve a value via dotted path — e.g. `color.primary`,
  /// `typography.bodyLarge.fontSize`, `spacing.md`, `shape.medium.uniform`,
  /// `elevation.level3.shadow`, `motion.duration.medium2`.
  ///
  /// Bindings resolve against the active mode's effective
  /// definition. `theme.mode` is special: state-manager overrides win.
  dynamic getThemeValue(String path) {
    if (path == 'mode') {
      // An embedded layer answers with the mode the chain gives it.
      if (_layerParent != null) return _chainMode();
      return _documentMode();
    }

    if (_stateManager != null) {
      final stateValue = _stateManager!.get<dynamic>('theme.$path');
      if (stateValue != null) return stateValue;
    }

    final mode = _resolveEffectiveMode();
    final flat = _flat;
    if (flat != null) {
      // An embedded layer's tokens are already resolved per mode.
      final hit = _resolvePath(flat[mode]!, path);
      if (hit != null) return hit;
    } else {
      // Mode-specific override (`theme.light` / `theme.dark`)
      // wins over the base section for the active mode. Resolve the path
      // against the override first; on miss, fall back to the base.
      final override = _themeData[mode];
      if (override is Map<String, dynamic>) {
        final hit = _resolvePath(override, path);
        if (hit != null) return hit;
      }
      final hit = _resolvePath(_themeData, path);
      if (hit != null) return hit;
    }

    // Legacy colour roles. Material 3 folded the background family
    // into the surface family, so `ColorSchemeDefinition` carries no
    // `background` / `onBackground` field and a theme map never contains
    // them. `parseColor` resolves the names through the scheme, but a
    // document reading `{{theme.color.background}}` went through this path
    // instead and got nothing — the same name answered in one position and
    // was empty in the other.
    if (!path.startsWith('color.')) return null;

    // A theme that declares only `seed` has no `color.<role>` entries at all:
    // `ColorSchemeDefinition.toJson` emits what the bundle wrote, and the
    // rest derive. `getColorValue` knew that; `getThemeValue` did not, so a
    // colour property resolved a role and `{{theme.color.<role>}}` came back
    // empty for the same role. The missing roles derive — that
    // has to be true from both positions or the theme means two things.
    // `_colorFromScheme` already answers the legacy spellings, so the
    // slot name goes there unchanged — mapping it twice would be a second
    // register of the same fact.
    final derived = _colorFromScheme(
        _ensureColorScheme(mode == 'dark'), path.substring('color.'.length));
    return derived == null ? null : _hexOf(derived);
  }

  /// `#AARRGGBB`, matching the form a bundle writes.
  static String _hexOf(Color c) {
    final v = ((c.a * 255).round() << 24) |
        ((c.r * 255).round() << 16) |
        ((c.g * 255).round() << 8) |
        (c.b * 255).round();
    return '#${v.toRadixString(16).padLeft(8, '0').toUpperCase()}';
  }

  /// Spec alias.
  dynamic resolveThemeValue(String path) => getThemeValue(path);

  // ---------------------------------------------------------------------------
  // Convenience accessors (typed)
  // ---------------------------------------------------------------------------

  /// Returns the hex string for an M3 28-role color slot
  /// (e.g. `primary` / `surfaceContainer`).
  String? getColor(String slot) => getThemeValue('color.$slot') as String?;

  /// Resolved [Color] for a color slot.
  ///
  /// Resolution order:
  ///   1. Bundle-declared raw value at `theme.color.<slot>` (mode override
  ///      first, then base) — preserves explicit author intent.
  ///   2. fromSeed-derived M3 28-role palette for the active brightness —
  ///      fills the roles a bundle did not enumerate. M3 lets a bundle
  ///      declare only `seed` and a handful of overrides; the missing
  ///      roles must derive, not return null.
  ///
  /// Semantic slots (`success` / `warning` / `info` and their `on*`
  /// counterparts) are not part of Flutter's [ColorScheme], so the
  /// fallback path returns null for those — callers must declare them
  /// in the bundle if needed.
  Color? getColorValue(String slot) {
    final raw = _parseColor(getColor(slot));
    if (raw != null) return raw;
    final scheme = _ensureColorScheme(_resolveEffectiveMode() == 'dark');
    return _colorFromScheme(scheme, slot);
  }

  /// The colour for [slot], or [fallback] when the theme has none.
  ///
  /// The nullable [getColorValue] is the truthful API — a semantic slot
  /// (`success` / `warning` / `info` and their `on*` counterparts) is not part
  /// of Flutter's [ColorScheme], so the DSL leaves it to the bundle and null is
  /// the right answer. Widgets, though, need a colour to paint with, and every
  /// one of them wrote the same `?? someDefault` beside the call: seventeen
  /// copies of one decision, none of which could be exercised because the
  /// slots they name are standard roles that always resolve.
  ///
  /// One copy, here, exercised on both sides.
  Color colorOr(String slot, Color fallback) => getColorValue(slot) ?? fallback;

  /// Raw text-style map for an M3 typography role
  /// (e.g. `bodyLarge` / `titleMedium`).
  Map<String, dynamic>? getTextStyle(String role) =>
      getThemeValue('typography.$role') as Map<String, dynamic>?;

  /// Resolved [TextStyle] for an M3 typography role.
  TextStyle? getTextStyleValue(String role) =>
      applyFonts(_buildTextStyle(getTextStyle(role)));

  /// Spacing token (`xxs`/`xs`/`sm`/`md`/`lg`/`xl`/`2xl`/`3xl`/`4xl`).
  num? getSpacing(String key) => getThemeValue('spacing.$key') as num?;
  double? getSpacingValue(String key) => getSpacing(key)?.toDouble();

  /// Shape token uniform corner radius
  /// (`none`/`extraSmall`/`small`/`medium`/`large`/`extraLarge`/`full`).
  num? getShape(String key) {
    final v = getThemeValue('shape.$key');
    if (v is num) return v;
    if (v is Map && v['uniform'] is num) return v['uniform'] as num;
    return null;
  }

  double? getShapeValue(String key) => getShape(key)?.toDouble();

  /// Elevation level shadow value (`level0`..`level5`).
  num? getElevation(String key) {
    final v = getThemeValue('elevation.$key');
    if (v is num) return v;
    if (v is Map && v['shadow'] is num) return v['shadow'] as num;
    return null;
  }

  double? getElevationValue(String key) => getElevation(key)?.toDouble();

  // ---------------------------------------------------------------------------
  // Fonts — `theme.fonts` (05 §5.17)
  // ---------------------------------------------------------------------------

  /// This layer's own `theme.fonts`, as its document declares it.
  /// `ThemeDefinition` carries no fonts, so the map is kept beside it.
  Map<String, dynamic>? _ownFonts;

  AssetResolver Function()? _fontAssetSource;

  /// Where this layer reads font files from. Set by the engine on its top
  /// layer; an embedded layer reads through the layer above.
  set fontAssetSource(AssetResolver Function()? source) =>
      _fontAssetSource = source;

  AssetResolver get _fontAssets {
    final own = _fontAssetSource;
    if (own != null) return own();
    final parent = _layerParent;
    return parent == null ? AssetResolver.builtin : parent._fontAssets;
  }

  static Map<String, dynamic>? _fontsOf(Map<String, dynamic>? theme) {
    final fonts = theme?['fonts'];
    return fonts is Map ? Map<String, dynamic>.from(fonts) : null;
  }

  /// The declaration of [family] from the nearest layer that declares it —
  /// this layer, then the layers above — or null when none does.
  ResolvedFont? fontFor(String family) {
    final declaration = FontDeclaration.fromJson(_ownFonts?[family]);
    if (declaration != null) {
      return ResolvedFont(
        engineFamily: declaration.engineFamily(family),
        declaration: declaration,
      );
    }
    return _layerParent?.fontFor(family);
  }

  /// [style] drawn with the fonts this layer's chain declares: the family
  /// mapped to its engine name (its files start loading on first use), the
  /// declared fallbacks appended, and variable axes set from the weight.
  /// A family no layer declares is left as written.
  TextStyle? applyFonts(TextStyle? style) {
    if (style == null) return null;
    final family = style.fontFamily;
    if (family == null) return style;
    final font = fontFor(family);
    if (font == null) return style;
    FontRegistry.instance.ensureLoaded(font, _fontAssets);
    final declaration = font.declaration;
    final weight = style.fontWeight?.value ?? 400;
    return style.copyWith(
      fontFamily: font.engineFamily,
      fontFamilyFallback: declaration.fallbacks.isEmpty
          ? style.fontFamilyFallback
          : <String>[...?style.fontFamilyFallback, ...declaration.fallbacks],
      fontVariations: declaration.axes.isEmpty
          ? style.fontVariations
          : <FontVariation>[
              for (final axis in declaration.axes)
                FontVariation(axis.tag, axis.valueFor(weight)),
            ],
    );
  }

  TextTheme _applyFontsToTextTheme(TextTheme t) {
    TextStyle? f(TextStyle? s) => applyFonts(s);
    return t.copyWith(
      displayLarge: f(t.displayLarge),
      displayMedium: f(t.displayMedium),
      displaySmall: f(t.displaySmall),
      headlineLarge: f(t.headlineLarge),
      headlineMedium: f(t.headlineMedium),
      headlineSmall: f(t.headlineSmall),
      titleLarge: f(t.titleLarge),
      titleMedium: f(t.titleMedium),
      titleSmall: f(t.titleSmall),
      bodyLarge: f(t.bodyLarge),
      bodyMedium: f(t.bodyMedium),
      bodySmall: f(t.bodySmall),
      labelLarge: f(t.labelLarge),
      labelMedium: f(t.labelMedium),
      labelSmall: f(t.labelSmall),
    );
  }

  // ---------------------------------------------------------------------------
  // Flutter ThemeData
  // ---------------------------------------------------------------------------

  ThemeData toFlutterTheme({bool? isDark}) {
    final dark = isDark ?? (_resolveEffectiveMode() == 'dark');
    // Resolution order:
    //   1. mode-specific variant (`_definition.dark` / `_definition.light`)
    //   2. customised common definition (bundle declared common-level
    //      colors but no variant) — preserve the bundle's intent
    //   3. M3 default for that mode (bundle declared no theme at all) so
    //      `darkTheme` is a proper dark scheme rather than the light
    //      definition re-tagged.
    final modeDef = _modeSpecific(dark) ??
        (_isCustomized
            ? _definition
            : (dark
                ? ThemeDefinition.defaultDark()
                : ThemeDefinition.defaultLight()));
    final built = McpUiThemeBuilder.build(modeDef, isDark: dark);
    return built.copyWith(textTheme: _applyFontsToTextTheme(built.textTheme));
  }

  /// Spec alias.
  ThemeData toFlutterThemeData({bool? isDark}) =>
      toFlutterTheme(isDark: isDark);

  // ---------------------------------------------------------------------------
  // Internal
  // ---------------------------------------------------------------------------

  ThemeDefinition? _modeSpecific(bool dark) {
    final flat = _flat;
    if (flat != null) {
      return ThemeDefinition.fromJson(flat[dark ? 'dark' : 'light']!);
    }
    if (dark) {
      return _definition.dark != null
          ? _definition.merge(_definition.dark!)
          : null;
    }
    return _definition.light != null
        ? _definition.merge(_definition.light!)
        : null;
  }

  /// Lazily build (and cache) the derived M3 [ColorScheme] for the
  /// requested brightness. Cache invalidation is the responsibility of
  /// any mutator that changes `_definition` / `_themeData`.
  ColorScheme _ensureColorScheme(bool dark) {
    final cached = dark ? _darkSchemeCache : _lightSchemeCache;
    if (cached != null) return cached;
    final modeDef = _modeSpecific(dark) ??
        (_isCustomized
            ? _definition
            : (dark
                ? ThemeDefinition.defaultDark()
                : ThemeDefinition.defaultLight()));
    final scheme = McpUiThemeBuilder.build(modeDef, isDark: dark).colorScheme;
    if (dark) {
      _darkSchemeCache = scheme;
    } else {
      _lightSchemeCache = scheme;
    }
    return scheme;
  }

  void _invalidateSchemeCache() {
    _lightSchemeCache = null;
    _darkSchemeCache = null;
  }

  /// Map an M3 28-role slot name to the corresponding [ColorScheme]
  /// field. Returns null for slots Flutter does not represent
  /// (`success` / `warning` / `info` and their `on*` variants).
  static Color? _colorFromScheme(ColorScheme s, String slot) {
    switch (slot) {
      // Legacy spellings. Material 3 folded the background family into
      // the surface family and retired `surfaceVariant`; the spec keeps the
      // old names resolving so documents written against earlier drafts do
      // not silently lose their colours. `inverseOnSurface` is the earlier
      // spelling of `onInverseSurface`.
      case 'background':
        return s.surface;
      case 'onBackground':
        return s.onSurface;
      case 'surfaceVariant':
        return s.surfaceContainerHighest;
      case 'inverseOnSurface':
        return s.onInverseSurface;
      case 'primary':
        return s.primary;
      case 'onPrimary':
        return s.onPrimary;
      case 'primaryContainer':
        return s.primaryContainer;
      case 'onPrimaryContainer':
        return s.onPrimaryContainer;
      case 'secondary':
        return s.secondary;
      case 'onSecondary':
        return s.onSecondary;
      case 'secondaryContainer':
        return s.secondaryContainer;
      case 'onSecondaryContainer':
        return s.onSecondaryContainer;
      case 'tertiary':
        return s.tertiary;
      case 'onTertiary':
        return s.onTertiary;
      case 'tertiaryContainer':
        return s.tertiaryContainer;
      case 'onTertiaryContainer':
        return s.onTertiaryContainer;
      case 'error':
        return s.error;
      case 'onError':
        return s.onError;
      case 'errorContainer':
        return s.errorContainer;
      case 'onErrorContainer':
        return s.onErrorContainer;
      case 'surface':
        return s.surface;
      case 'onSurface':
        return s.onSurface;
      case 'onSurfaceVariant':
        return s.onSurfaceVariant;
      case 'surfaceTint':
        return s.surfaceTint;
      case 'surfaceBright':
        return s.surfaceBright;
      case 'surfaceDim':
        return s.surfaceDim;
      case 'surfaceContainerLowest':
        return s.surfaceContainerLowest;
      case 'surfaceContainerLow':
        return s.surfaceContainerLow;
      case 'surfaceContainer':
        return s.surfaceContainer;
      case 'surfaceContainerHigh':
        return s.surfaceContainerHigh;
      case 'surfaceContainerHighest':
        return s.surfaceContainerHighest;
      case 'outline':
        return s.outline;
      case 'outlineVariant':
        return s.outlineVariant;
      case 'inverseSurface':
        return s.inverseSurface;
      case 'onInverseSurface':
        return s.onInverseSurface;
      case 'inversePrimary':
        return s.inversePrimary;
      case 'scrim':
        return s.scrim;
      case 'shadow':
        return s.shadow;
    }
    return null;
  }

  /// The mode asked for before `system` is resolved (rung 1 of the class
  /// rule): the document's mode, bound or literal.
  String _requestedMode() {
    if (_layerParent != null) return _chainMode();
    final host = _hostBrightnessOverride;
    if (_hostEnforced && host != null) {
      return host == Brightness.dark ? 'dark' : 'light';
    }
    return _documentMode();
  }

  /// The top document's own mode: its binding, else the `theme.mode` state
  /// key (kept for bundles that already write it), else the literal.
  String _documentMode() {
    // A binding is the document's own answer and takes precedence over
    // the undocumented `theme.mode` state key.
    if (_modeBinding != null) {
      final bound = _boundMode();
      return const ['light', 'dark', 'system'].contains(bound)
          ? bound as String
          : 'system';
    }
    final stateMode = _stateManager?.get<dynamic>('theme.mode');
    if (const ['light', 'dark', 'system'].contains(stateMode)) {
      return stateMode as String;
    }
    return _themeMode;
  }

  /// `light` or `dark` — the one answer every reader uses (§5.2).
  String _resolveEffectiveMode() {
    if (_layerParent != null) return _chainMode();
    final requested = _requestedMode();
    if (requested == 'light' || requested == 'dark') return requested;
    final host = _hostBrightnessOverride;
    if (host != null) return host == Brightness.dark ? 'dark' : 'light';
    return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark
        ? 'dark'
        : 'light';
  }

  String _validateMode(String mode) {
    if (!const ['light', 'dark', 'system'].contains(mode)) {
      throw ArgumentError(
          'Invalid theme mode: $mode. Use "light", "dark", or "system".');
    }
    return mode;
  }

  static dynamic _resolvePath(Map<String, dynamic> root, String path) {
    final parts = path.split('.');
    dynamic current = root;
    for (final part in parts) {
      if (current is Map && current.containsKey(part)) {
        current = current[part];
      } else {
        return null;
      }
    }
    return current;
  }

  TextStyle? _buildTextStyle(dynamic data) {
    if (data is! Map<String, dynamic>) return null;
    final size = (data['fontSize'] as num?)?.toDouble();
    // A family or a fallback chain (05 §5.4.2), as `ThemeData.textTheme`
    // reads it, so `variant` draws with the role's family too.
    final family = data['fontFamily'];
    final chain = family is List
        ? family.whereType<String>().where((f) => f.isNotEmpty).toList()
        : const <String>[];
    return TextStyle(
      fontFamily:
          family is String ? family : (chain.isEmpty ? null : chain.first),
      fontFamilyFallback: chain.length > 1 ? chain.sublist(1) : null,
      fontSize: size,
      fontWeight: _parseFontWeight(data['fontWeight']),
      letterSpacing: (data['letterSpacing'] as num?)?.toDouble(),
      height: lineHeightMultiplier(
        lineHeight: data['lineHeight'] as num?,
        height: data['height'] as num?,
        fontSize: size,
      ),
      fontFeatures: fontFeaturesOf(data['fontFeatureSettings']),
    );
  }

  /// Theme literals through the one color parser.
  ///
  /// No slot resolver here on purpose: this is what [getColorValue] calls to
  /// read a raw theme value, so resolving a slot from inside it would ask the
  /// theme to define itself. It used to take `rgb()` and nothing else — no
  /// three-digit hex, none of the ten names — which is why the same string
  /// was a color in a theme and not in a widget.
  Color? _parseColor(dynamic value) =>
      DslColor.parse(value, where: 'theme color');

  FontWeight? _parseFontWeight(dynamic value) {
    if (value is num) {
      // Snap to the step at or below the declared number, then clamp to the
      // scale. `FontWeight.values` runs w100..w900 in order, so the step is
      // an index rather than a search — a search would need an `orElse` arm
      // that can never be taken, which reads as "some weights fall back to
      // normal" when none do.
      final step = ((value.toInt() ~/ 100) * 100).clamp(100, 900);
      return FontWeight.values[(step ~/ 100) - 1];
    }
    if (value is! String) return null;
    switch (value) {
      case 'thin':
      case '100':
        return FontWeight.w100;
      case 'extraLight':
      case '200':
        return FontWeight.w200;
      case 'light':
      case '300':
        return FontWeight.w300;
      case 'regular':
      case 'normal':
      case '400':
        return FontWeight.w400;
      case 'medium':
      case '500':
        return FontWeight.w500;
      case 'semiBold':
      case '600':
        return FontWeight.w600;
      case 'bold':
      case '700':
        return FontWeight.w700;
      case 'extraBold':
      case '800':
        return FontWeight.w800;
      case 'black':
      case '900':
        return FontWeight.w900;
      default:
        return null;
    }
  }

  static Map<String, dynamic> _deepMerge(
    Map<String, dynamic> base,
    Map<String, dynamic> override,
  ) {
    final result = Map<String, dynamic>.from(base);
    override.forEach((key, value) {
      if (value is Map<String, dynamic> && result[key] is Map) {
        result[key] = _deepMerge(
          Map<String, dynamic>.from(result[key] as Map),
          value,
        );
      } else {
        result[key] = value;
      }
    });
    return result;
  }
}
