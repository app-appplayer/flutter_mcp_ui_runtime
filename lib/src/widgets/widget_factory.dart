import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule, lineHeightMultiplier;

import '../events/event_tree.dart';
import '../accessibility/accessibility_properties.dart';
import '../renderer/render_context.dart';
import 'accessibility/min_tap_target.dart';
import '../utils/color_parser.dart';

/// [build] with [insets] as fixed sides, for a widget whose inset parameter
/// cannot follow the text direction on its own. Insets that already name
/// fixed sides pass straight through, with no widget added.
Widget withFixedInsets(EdgeInsetsGeometry? insets, Widget Function(EdgeInsets? insets) build) =>
    insets == null || insets is EdgeInsets
        ? build(insets as EdgeInsets?)
        : Builder(builder: (context) => build(insets.resolve(Directionality.of(context))));

/// A `BorderRadius` value: a number for every corner, or a map of `all` and
/// the corners that differ from it. The `Start` / `End` corner names follow
/// the text direction of the place the shape is drawn in; the `Left` /
/// `Right` names are fixed corners. A map that names both kinds adds them.
BorderRadiusGeometry? readBorderRadius(dynamic value) {
  if (value is num) return BorderRadius.circular(value.toDouble());
  if (value is! Map) return null;
  double? at(String key) {
    final v = value[key];
    return v is num ? v.toDouble() : null;
  }

  final all = at('all');
  final ts = at('topStart'), te = at('topEnd'), bs = at('bottomStart'), be = at('bottomEnd');
  final tl = at('topLeft'), tr = at('topRight'), bl = at('bottomLeft'), br = at('bottomRight');
  final directional = ts != null || te != null || bs != null || be != null;
  final fixed = tl != null || tr != null || bl != null || br != null;
  Radius r(double? v, [double? rest]) => Radius.circular(v ?? rest ?? 0);
  if (!directional) {
    return BorderRadius.only(topLeft: r(tl, all), topRight: r(tr, all), bottomLeft: r(bl, all), bottomRight: r(br, all));
  }
  final corners = BorderRadiusDirectional.only(
    topStart: r(ts, all),
    topEnd: r(te, all),
    bottomStart: r(bs, all),
    bottomEnd: r(be, all),
  );
  if (!fixed) return corners;
  return corners.add(BorderRadius.only(topLeft: r(tl), topRight: r(tr), bottomLeft: r(bl), bottomRight: r(br)));
}

/// [built] with [wrap] around it, kept where its parent can still read it: a
/// flex child, a positioned one and a bar with a preferred size stay the
/// outermost widget. A `Spacer` is a gap and takes nothing.
Widget insideParentData(Widget built, Widget Function(Widget child) wrap) =>
    switch (built) {
      Expanded() =>
        Expanded(key: built.key, flex: built.flex, child: wrap(built.child)),
      Flexible() => Flexible(
          key: built.key,
          flex: built.flex,
          fit: built.fit,
          child: wrap(built.child),
        ),
      Positioned() => Positioned(
          key: built.key,
          left: built.left,
          top: built.top,
          right: built.right,
          bottom: built.bottom,
          width: built.width,
          height: built.height,
          child: wrap(built.child),
        ),
      PositionedDirectional() => PositionedDirectional(
          key: built.key,
          start: built.start,
          top: built.top,
          end: built.end,
          bottom: built.bottom,
          width: built.width,
          height: built.height,
          child: wrap(built.child),
        ),
      PreferredSizeWidget() => PreferredSize(
          preferredSize: built.preferredSize, child: wrap(built)),
      Spacer() => built,
      _ => wrap(built),
    };

/// Base class for widget factories
abstract class WidgetFactory {
  const WidgetFactory();

  /// Build a widget from definition and context
  Widget build(
    Map<String, dynamic> definition,
    RenderContext context,
  );

  /// Extract common properties
  Map<String, dynamic> extractProperties(Map<String, dynamic> definition) {
    // With the new flat structure, properties are at the top level
    // We create a copy of the definition without the 'type' key
    final properties = Map<String, dynamic>.from(definition);
    properties.remove('type'); // Remove the type key as it's not a property
    return properties;
  }

  /// Apply common widget wrappers (visibility, tooltip, accessibility, etc.)
  Widget applyCommonWrappers(
    Widget widget,
    Map<String, dynamic> properties,
    RenderContext context,
  ) {
    // Handle visibility
    final visible = context.resolve<bool>(properties['visible'] ?? true);
    if (!visible) {
      return const SizedBox.shrink();
    }

    // Handle tooltip
    final tooltip = context.resolve<String?>(properties['tooltip']);
    if (tooltip != null && tooltip.isNotEmpty) {
      widget = Tooltip(
        message: tooltip,
        child: widget,
      );
    }

    // Handle click — a common property. Wraps any widget in a
    // gesture surface and dispatches the bound action on tap. Widget-local
    // activation slots (button.onTap, iconButton.onTap, richText.spans[].onTap,
    // ...) remain canonical for those widgets; `click` is the universal
    // fallback for pure layout / decoration widgets (box, card, linear, ...).
    // Applied BEFORE the enabled wrap so `enabled: false` (IgnorePointer)
    // suppresses the gesture surface alongside the underlying widget.
    // The action payload is resolved through the binding engine so authors
    // may inject `{{...}}`-bound action maps.
    var clickWrapped = false;
    final rawClick = properties['click'];
    if (rawClick != null) {
      // The slot takes one action, a list of them, or a binding resolving to
      // either. Handling only the map form left `click: [a, b]` rendering
      // without complaint and doing nothing when tapped — the worst of the
      // three outcomes, because the document looks like it worked.
      final clickAction = readAction(rawClick, context);
      if (clickAction != null) {
        widget = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => context.actionHandler.execute(clickAction, context),
          child: widget,
        );
        clickWrapped = true;
      }
    }

    // Handle enabled state - skip for widgets that handle it internally
    // Button widgets handle enabled state by setting onPressed to null.
    // A GestureDetector produced by the `click` wrap above is NOT
    // self-disabling, so the IgnorePointer must wrap it when `enabled: false`.
    final isButtonWidget = !clickWrapped &&
        (widget is ElevatedButton ||
            widget is TextButton ||
            widget is OutlinedButton ||
            widget is FilledButton ||
            widget is IconButton ||
            widget is GestureDetector ||
            widget is SizedBox &&
                (widget.child is ElevatedButton ||
                    widget.child is TextButton ||
                    widget.child is OutlinedButton ||
                    widget.child is FilledButton ||
                    widget.child is IconButton));

    if (!isButtonWidget) {
      final enabled = context.resolve<bool>(properties['enabled'] ?? true);
      if (!enabled) {
        widget = IgnorePointer(
          child: Opacity(
            opacity: 0.6,
            child: widget,
          ),
        );
      }
    }

    widget = AccessibilityProperties.of(properties, context).apply(widget);

    // Handle key / testKey — wrap with KeyedSubtree for widget identity
    // testKey takes precedence over key (design doc: testKey is for testing)
    final testKey =
        stringOf(properties['testKey'] ?? properties['testId'], context);
    final keyProp = stringOf(properties['key'], context);
    final widgetKey = testKey ?? keyProp;
    if (widgetKey != null) {
      widget = KeyedSubtree(
        key: ValueKey(widgetKey),
        child: widget,
      );
    }

    _carriesCommon[widget] = true;
    return widget;
  }

  /// The widgets [applyCommonWrappers] handed back.
  static final Expando<bool> _carriesCommon = Expando<bool>();

  /// Whether this factory applies the common properties inside the widget it
  /// builds, where the outermost one cannot show it.
  bool get appliesCommonInside => false;

  /// The common properties of 02 §2.2 on [built], where this factory left
  /// them out. `visible` is the renderer's, and `enabled` belongs to the
  /// widgets that declare it.
  Widget completeCommon(
    Widget built,
    Map<String, dynamic> definition,
    RenderContext context,
  ) {
    final carries = _carriesCommon[built] == true;
    // The mark says this definition's properties are on it. A widget that
    // hands on the branch it chose as it is has its own still to add.
    _carriesCommon[built] = null;
    if (appliesCommonInside || carries) return built;
    if (!definition.keys.any(_commonNames.contains)) return built;
    final properties = extractProperties(definition)
      ..remove('visible')
      ..remove('enabled');
    return insideParentData(
        built, (child) => applyCommonWrappers(child, properties, context));
  }

  static const Set<String> _commonNames = {
    'tooltip', 'click', 'accessibility', 'key', 'testKey', 'testId',
    'semanticLabel', 'ariaLabel', 'aria-label', 'ariaHint', 'aria-hint',
    'ariaRole', 'aria-role', 'role', 'ariaLive', 'aria-live', 'ariaHidden',
    'aria-hidden', 'ariaDescription', 'aria-description',
  };

  /// An `EdgeInsets` slot, read the way the registry declares it — a number,
  /// the `{value, unit}` dimension object, the `{all|horizontal|top|…}` map,
  /// or a binding resolving to any of them. `parseEdgeInsets` alone takes the
  /// raw value, so a bound padding produced no inset and no diagnostic.
  ///
  /// The result names fixed sides, so `start` and `end` count as left and
  /// right here. A slot that can follow the text direction reads [insetsOf].
  EdgeInsets? edgeInsetsOf(dynamic raw, RenderContext context) =>
      parseEdgeInsets(readScalar(raw, context));

  /// An `EdgeInsets` slot whose `start` and `end` follow the text direction
  /// of the place it is laid out in; `left` and `right` stay fixed sides and
  /// add to them. Without `start` or `end` the result is the plain
  /// [EdgeInsets] that [edgeInsetsOf] gives.
  EdgeInsetsGeometry? insetsOf(dynamic raw, RenderContext context) =>
      parseInsets(readScalar(raw, context));

  /// [insetsOf] for a value that is already resolved.
  EdgeInsetsGeometry? parseInsets(dynamic value) {
    if (value is! Map || (!value.containsKey('start') && !value.containsKey('end')) || value.containsKey('all')) {
      return parseEdgeInsets(value);
    }
    final fixed = EdgeInsets.only(
      left: parseDimension(value['left']) ?? 0,
      right: parseDimension(value['right']) ?? 0,
    );
    final directional = EdgeInsetsDirectional.only(
      start: parseDimension(value['start']) ?? 0,
      end: parseDimension(value['end']) ?? 0,
      top: parseDimension(value['top']) ?? parseDimension(value['vertical']) ?? 0,
      bottom: parseDimension(value['bottom']) ?? parseDimension(value['vertical']) ?? 0,
    );
    return fixed == EdgeInsets.zero ? directional : directional.add(fixed);
  }

  /// Parse EdgeInsets
  EdgeInsets? parseEdgeInsets(dynamic value) {
    if (value == null) return null;

    // A binding resolves to whatever the state holds, which is typically a
    // `Map<dynamic, dynamic>` — testing for `Map<String, dynamic>` alone
    // dropped the bound form on the floor while the literal worked.
    if (value is Map && value is! Map<String, dynamic>) {
      value = Map<String, dynamic>.from(value);
    }

    if (value is Map<String, dynamic>) {
      if (value.containsKey('all')) {
        return EdgeInsets.all(parseDimension(value['all']) ?? 0);
      }

      if (value.containsKey('horizontal') || value.containsKey('vertical')) {
        return EdgeInsets.symmetric(
          horizontal: parseDimension(value['horizontal']) ?? 0,
          vertical: parseDimension(value['vertical']) ?? 0,
        );
      }

      return EdgeInsets.only(
        left: (parseDimension(value['left']) ?? 0) + (parseDimension(value['start']) ?? 0),
        top: parseDimension(value['top']) ?? 0,
        right: (parseDimension(value['right']) ?? 0) + (parseDimension(value['end']) ?? 0),
        bottom: parseDimension(value['bottom']) ?? 0,
      );
    }

    if (value is num) {
      return EdgeInsets.all(value.toDouble());
    }

    return null;
  }

  /// Resolve Color (alias for parseColor). Prefer passing [context] so
  /// semantic theme slots (`primary`, `surface`, …) resolve against the
  /// active light/dark scheme; otherwise only hex + Material names work.
  Color? resolveColor(dynamic value, [RenderContext? context]) {
    return parseColor(value, context);
  }

  /// Resolve EdgeInsets (alias for parseEdgeInsets)
  EdgeInsets? resolveEdgeInsets(dynamic value) {
    return parseEdgeInsets(value);
  }

  /// Resolve Alignment (alias for parseAlignment)
  Alignment? resolveAlignment(dynamic value) {
    return parseAlignment(value);
  }

  /// An `Alignment` slot, read the way the registry declares it: see
  /// [readAlignment].
  AlignmentGeometry? alignmentOf(dynamic raw, RenderContext context) =>
      readAlignment(raw, context);


  /// Parse a DSL color value into a Flutter [Color].
  ///
  /// Supported forms:
  ///   * 6-digit hex `#RRGGBB`
  ///   * 8-digit hex `#AARRGGBB`
  ///   * 3-digit hex shorthand `#RGB`
  ///   * Material color names (`red`, `blue`, `grey` …) — 10 well-known names
  ///   * Semantic theme slots (`primary`, `onSurface`, `error` …) — resolved
  ///     against [RenderContext.themeManager] at the active light/dark mode.
  ///     Requires [context] to be supplied; without it, slot names return
  ///     null so the widget falls back to its Flutter default. This path
  ///     is what makes dark-mode adapt for author-specified colors — DSL
  ///     authors should prefer slots over literal hex for any color that
  ///     needs to track theme.
  Color? parseColor(dynamic value, [RenderContext? context]) {
    return DslColor.parse(
      value,
      slotResolver: context?.themeManager.getColorValue,
    );
  }

  /// An alignment name in visual coordinates: `start` is the left and `end`
  /// the right whatever the text direction. A widget's `Alignment` slot is
  /// read with [alignmentOf], which follows the text direction.
  Alignment? parseAlignment(dynamic value) {
    if (value == null) return null;

    if (value is String) {
      switch (value) {
        case 'topStart':
        case 'topLeft':
          return Alignment.topLeft;
        case 'topCenter':
          return Alignment.topCenter;
        case 'topEnd':
        case 'topRight':
          return Alignment.topRight;
        case 'centerStart':
        case 'centerLeft':
          return Alignment.centerLeft;
        case 'center':
          return Alignment.center;
        case 'centerEnd':
        case 'centerRight':
          return Alignment.centerRight;
        case 'bottomStart':
        case 'bottomLeft':
          return Alignment.bottomLeft;
        case 'bottomCenter':
          return Alignment.bottomCenter;
        case 'bottomEnd':
        case 'bottomRight':
          return Alignment.bottomRight;
        default:
          return null;
      }
    }

    return null;
  }

  /// Parse dimension value - supports both direct numbers and MCP UI DSL v1.0 format
  /// MCP UI DSL v1.0 format: {"value": 100, "unit": "px"}
  /// Also supports direct numbers for backward compatibility
  double? parseDimension(dynamic value) {
    if (value == null) return null;
    
    // Direct number format
    if (value is num) {
      return value.toDouble();
    }
    
    // MCP UI DSL v1.0 format: {"value": 100, "unit": "px"}
    if (value is Map<String, dynamic>) {
      final dimensionValue = value['value'];
      if (dimensionValue is num) {
        return dimensionValue.toDouble();
      }
    }
    
    return null;
  }

  /// A `Dimension` slot, read the way the registry declares it.
  ///
  /// The registry gives every dimension three branches — a number, the v1.0
  /// `{value, unit}` object, and a binding — so a factory that writes
  /// `dimensionOf(properties['width'], context)` throws on two of the three forms the same
  /// document is told it may use. The 0.6.1 cut fixed nine such slots with a
  /// local lambda per factory; this is that lambda in one place, so the next
  /// slot inherits it instead of repeating the defect.
  double? dimensionOf(dynamic raw, RenderContext context) =>
      readDimension(raw, context);

  /// A boolean / number / integer / string slot, resolved.
  ///
  /// Every one of these used to be read with a raw cast, so a setting bound to
  /// state either reverted to its default or threw. They sit beside
  /// [dimensionOf] so the next factory inherits the fix instead of repeating
  /// the defect.
  bool? boolOf(dynamic raw, RenderContext context) => readBool(raw, context);

  double? numberOf(dynamic raw, RenderContext context) =>
      readNumber(raw, context);

  int? intOf(dynamic raw, RenderContext context) => readInt(raw, context);

  String? stringOf(dynamic raw, RenderContext context) =>
      readString(raw, context);

  /// The value an input widget shows, by the §2.6.0 wiring rules.
  ///
  /// `binding` is two-way, so the bound path is read first. An explicit
  /// `value` + `onChange` (or legacy `change`) pair opts out of the
  /// shorthand and wins. When the path holds nothing yet, the declared
  /// `value` still stands (the "missing state" clause). [valueKeys] lists
  /// the property names read as the declared value, canonical first.
  Object? boundValueOf(
    Map<String, dynamic> properties,
    RenderContext context, {
    List<String> valueKeys = const ['value'],
    List<String> bindingKeys = const ['binding'],
  }) {
    Object? declaredRaw;
    for (final key in valueKeys) {
      declaredRaw = properties[key];
      if (declaredRaw != null) break;
    }
    String? path;
    for (final key in bindingKeys) {
      path = stringOf(properties[key], context);
      if (path != null) break;
    }
    final hasExplicitPair = declaredRaw != null &&
        (properties['onChange'] ?? properties['change']) != null;
    if (path != null && !hasExplicitPair) {
      final bound = context.getState<dynamic>(path);
      if (bound != null) return bound;
    }
    return declaredRaw == null ? null : context.resolve<dynamic>(declaredRaw);
  }

  /// An `Action` slot as the list of actions to run.
  ///
  /// The slot accepts one action, a list of them, or a binding resolving to
  /// either. Casting it to `Map<String, dynamic>?` renders an error for the
  /// list form — which the registry declares and documents use.
  List<Map<String, dynamic>> actionsOf(dynamic raw, RenderContext context) =>
      readActions(raw, context);

  Map<String, dynamic>? actionOf(dynamic raw, RenderContext context) =>
      readAction(raw, context);

  /// A list slot (rows / items / tabs / options / nodes), read tolerantly —
  /// see [readList] for why a hard cast here paints an error box over a widget
  /// during ordinary editing.
  List<dynamic>? listOf(dynamic raw, RenderContext context) =>
      readList(raw, context);

  /// A list whose entries the factory resolves one by one: written out, it
  /// is left as it is; a binding is resolved to the list it names.
  List<dynamic>? entriesOf(dynamic raw, RenderContext context) =>
      raw is List ? raw : listOf(raw, context);

  /// [child] as one thing to tap, at least 48×48 to the touch where the
  /// document's version asks for it (13 §13.6). For the parts of a widget; the
  /// renderer does it for a widget that is one target as a whole.
  static Widget tapTarget(Widget child, RenderContext context) =>
      DslRule.touchTarget.holds(context.documentScope.dslVersion)
          ? MinTapTarget(child: child)
          : child;

  /// Parse BoxConstraints
  /// Constraints written as a literal object. [constraintsOf] reads the slot
  /// of a document, bindings included.
  BoxConstraints? parseConstraints(dynamic value) {
    if (value == null) return null;

    if (value is Map<String, dynamic>) {
      return BoxConstraints(
        minWidth: parseDimension(value['minWidth']) ?? 0.0,
        minHeight: parseDimension(value['minHeight']) ?? 0.0,
        maxWidth: parseDimension(value['maxWidth']) ?? double.infinity,
        maxHeight: parseDimension(value['maxHeight']) ?? double.infinity,
      );
    }

    return null;
  }

  /// A `constraints` slot: the object, a binding to one, or an object whose
  /// limits are bindings. A box reads it the way it reads its `width`.
  BoxConstraints? constraintsOf(Object? raw, RenderContext context) {
    final value = context.resolve<Object?>(raw);
    if (value is! Map) return null;
    return BoxConstraints(
      minWidth: dimensionOf(value['minWidth'], context) ?? 0,
      maxWidth: dimensionOf(value['maxWidth'], context) ?? double.infinity,
      minHeight: dimensionOf(value['minHeight'], context) ?? 0,
      maxHeight: dimensionOf(value['maxHeight'], context) ?? double.infinity,
    );
  }

  // ===== M3 token shorthand resolvers =====================================
  //
  // These helpers translate the spec's token shorthand strings into concrete
  // Flutter values by reading the active theme. They accept the raw DSL
  // value (already past binding resolution) so factories can simply call
  // `parseSpacingToken('md', context)` from a property they expose.
  //
  // Theme tokens: typography, spacing, shape and
  // elevation. Returning `null` on unknown tokens lets callers fall back
  // to numeric / object forms without throwing on bad bundle input.

  /// Resolve an M3 spacing token (`xxs` / `xs` / `sm` / `md` / `lg` / `xl` /
  /// `2xl` / `3xl` / `4xl`, or any custom slot defined in
  /// `theme.spacing`) to its numeric dp value.
  double? parseSpacingToken(String? token, RenderContext context) {
    if (token == null || token.isEmpty) return null;
    final raw = context.themeManager.getThemeValue('spacing.$token');
    if (raw is num) return raw.toDouble();
    return null;
  }

  /// Resolve an M3 shape family (`none` / `extraSmall` / `small` / `medium`
  /// / `large` / `extraLarge` / `full`) to a [ShapeBorder]. The corner is
  /// applied uniformly via [BorderRadius.circular]; per-corner shapes
  /// remain object-form.
  ShapeBorder? parseShapeToken(String? token, RenderContext context) {
    if (token == null || token.isEmpty) return null;
    final entry = context.themeManager.getThemeValue('shape.$token');
    if (entry is num) {
      return RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(entry.toDouble()),
      );
    }
    if (entry is Map) {
      return parseThemeShapeMap(Map<String, dynamic>.from(entry));
    }
    return null;
  }

  /// Build a [ShapeBorder] from the theme's stored shape map form —
  /// either `{uniform: N}` for uniform corner radius or per-corner
  /// (`topStart/topEnd/bottomStart/bottomEnd`, RTL-aware aliases). Used
  /// both for `theme.shape.<token>` lookups and when the DSL author
  /// supplies a shape Map directly via a binding expression.
  ShapeBorder? parseThemeShapeMap(Map<String, dynamic>? shape) {
    if (shape == null) return null;
    final uniform = shape['uniform'];
    if (uniform is num) {
      return RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(uniform.toDouble()),
      );
    }
    const names = ['topStart', 'topEnd', 'bottomStart', 'bottomEnd', 'topLeft', 'topRight', 'bottomLeft', 'bottomRight'];
    if (!names.any((n) => shape[n] is num)) return null;
    return RoundedRectangleBorder(borderRadius: readBorderRadius(shape)!);
  }

  /// Resolve an M3 elevation level token (`level0` … `level5`) to its
  /// shadow dp value. Returns `null` for unknown tokens so callers can
  /// fall back to numeric form.
  double? parseElevationToken(String? token, RenderContext context) {
    if (token == null || token.isEmpty) return null;
    final entry = context.themeManager.getThemeValue('elevation.$token');
    if (entry is num) return entry.toDouble();
    if (entry is Map) {
      final shadow = entry['shadow'];
      if (shadow is num) return shadow.toDouble();
    }
    return null;
  }
}

/// A scalar slot's value: the binding resolved, then a responsive object
/// (§14.2.2) picked for the current form factor and resolved in turn — the
/// picked value may itself be a binding.
///
/// A responsive object with no entry for the current size and no `default`
/// stays a map, which no scalar reader accepts, so the slot takes its default.
dynamic readScalar(dynamic raw, RenderContext context) {
  final v = context.resolve<dynamic>(raw);
  if (v is Map) {
    final picked = context.pickResponsive(v);
    if (picked != null) return context.resolve<dynamic>(picked);
  }
  return v;
}

/// A `Dimension` slot, read the way the registry declares it — a number, the
/// v1.0 `{value, unit}` object, or a binding resolving to either. A factory
/// that writes `numberOf(properties['width'], context)` throws on two of the three forms
/// the same document is told it may use.
double? readDimension(dynamic raw, RenderContext context) {
  final v = readScalar(raw, context);
  if (v is num) return v.toDouble();
  if (v is Map && v['value'] is num) return (v['value'] as num).toDouble();
  return null;
}

/// A text style's line height, as the multiplier `TextStyle.height` takes.
///
/// A widget `style` is the same `TextStyle` the theme typography uses, so it
/// carries line height under both names the spec gives it — `lineHeight`
/// (05_Theme §5.4.2) and `height` — and both are read, through the one rule
/// in [lineHeightMultiplier]. A px `lineHeight` is divided by the style's own
/// `fontSize`, or by [fontSize] when the style sets none (the size of the
/// variant it layers on, say).
double? readLineHeight(
  Map<String, dynamic> style,
  RenderContext context, {
  double? fontSize,
}) =>
    lineHeightMultiplier(
      lineHeight: readDimension(style['lineHeight'], context),
      height: readDimension(style['height'], context),
      fontSize: readDimension(style['fontSize'], context) ?? fontSize,
    );

/// A boolean slot, read the way every value may be written.
///
/// `boolOf(properties['showGrid'], context)` was the common spelling, and it answers
/// null for `"{{state.showGrid}}"` — the setting silently reverts to its
/// default the moment it is bound to state, which is the only way a setting is
/// ever *toggled*. The string forms are accepted for the same reason a
/// document may carry `"true"` from a form field or a query string.
bool? readBool(dynamic raw, RenderContext context) {
  final v = readScalar(raw, context);
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final t = v.trim().toLowerCase();
    if (t == 'true') return true;
    if (t == 'false') return false;
  }
  return null;
}

/// A number slot. Same reason as [readBool]; `?.toDouble()` on a binding
/// string throws rather than reverting, which is worse.
double? readNumber(dynamic raw, RenderContext context) {
  final v = readScalar(raw, context);
  if (v is num) return v.toDouble();
  if (v is Map && v['value'] is num) return (v['value'] as num).toDouble();
  if (v is String) return double.tryParse(v.trim());
  return null;
}

/// An integer slot — a count of columns, a page index, a maximum length.
int? readInt(dynamic raw, RenderContext context) => readNumber(raw, context)?.round();

/// A string slot, resolved. `as String?` answers null for a bound value the
/// binding engine would have produced from a number.
String? readString(dynamic raw, RenderContext context) {
  final v = readScalar(raw, context);
  if (v == null) return null;
  if (v is String) return v;
  if (v is num || v is bool) return v.toString();
  return null;
}

/// A list slot — rows, items, tabs, options, nodes.
///
/// `listOf(..., context)` throws when the resolved value is
/// anything else, and the renderer answers a throw by painting a red
/// `Error rendering …` box over the widget. That state is normal rather than
/// exceptional: a server response still loading, an author mid-edit, a path
/// that holds a scalar for a moment. Measured on a published build — `tabBar`,
/// `dataTable` and `bottomNavigation` each covered their own area with an
/// error box while the rest of the page rendered.
///
/// A wrong-shaped list reads as EMPTY, which is what the widget would draw for
/// no data anyway, and the mistake stays visible as an empty widget instead of
/// as a stack trace on screen.
List<dynamic>? readList(dynamic raw, RenderContext context) {
  final v = context.resolve<dynamic>(raw);
  if (v is List) return v;
  return null;
}

/// An `Action` slot as the list of actions to run. The slot accepts one
/// action, a list of them, or a binding resolving to either; casting it to
/// `Map<String, dynamic>?` renders an error for the list form.
List<Map<String, dynamic>> readActions(dynamic raw, RenderContext context) {
  final resolved = context.resolve<dynamic>(raw);
  if (resolved is Map) {
    return <Map<String, dynamic>>[Map<String, dynamic>.from(resolved)];
  }
  if (resolved is List) {
    return resolved
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }
  return const <Map<String, dynamic>>[];
}

/// The single-action view of an `Action` slot. A list collapses to a
/// `sequence`, which is what running them in order means — not to its
/// first entry, which would silently drop the rest.
Map<String, dynamic>? readAction(dynamic raw, RenderContext context) {
  // `{delegate, action}` is a handler for descendants, not for the widget.
  if (EventNode.isSelectorForm(raw)) return null;
  final actions = readActions(raw, context);
  if (actions.isEmpty) return null;
  final action = actions.length == 1
      ? actions.first
      : <String, dynamic>{'type': 'sequence', 'actions': actions};
  EventHandlerMark.note(action, raw, context);
  return action;
}

/// A `physics` slot — scroll response, read the same way by every scrollable:
/// `bouncing`, `clamping`, `never`, `always`, plus the legacy values of
/// §17.3.1a (`neverScrollable`, `alwaysScrollable`, and `tabBarView`'s
/// `bounce` / `clamp`). Null — no value, or one outside the set — leaves the
/// widget's own default.
///
/// [raw] is the canonical `physics`; a widget that also accepts the legacy
/// `scrollPhysics` (§17.3.2) passes `properties['physics'] ??
/// properties['scrollPhysics']`, so the canonical name wins.
ScrollPhysics? readScrollPhysics(dynamic raw, RenderContext context) {
  switch (readEnum(raw, context)) {
    case 'bouncing':
    case 'bounce':
      return const BouncingScrollPhysics();
    case 'clamping':
    case 'clamp':
      return const ClampingScrollPhysics();
    case 'never':
    case 'neverScrollable':
      return const NeverScrollableScrollPhysics();
    case 'always':
    case 'alwaysScrollable':
      return const AlwaysScrollableScrollPhysics();
  }
  return null;
}

/// An `Alignment` slot: a name, an `{x, y}` pair in -1..1, or a binding to
/// either.
///
/// The `Start` / `End` names follow the text direction — `topStart` is the
/// top left where text runs left to right and the top right where it runs
/// right to left. The `Left` / `Right` names and an `{x, y}` pair are visual
/// and stay where they are.
AlignmentGeometry? readAlignment(dynamic raw, RenderContext context) {
  final v = raw is String ? readScalar(raw, context) : context.resolve<Object?>(raw);
  if (v is Map) {
    final x = v['x'], y = v['y'];
    return x is num && y is num ? Alignment(x.toDouble(), y.toDouble()) : null;
  }
  return switch (v) {
    'topStart' => AlignmentDirectional.topStart,
    'topCenter' => Alignment.topCenter,
    'topEnd' => AlignmentDirectional.topEnd,
    'centerStart' => AlignmentDirectional.centerStart,
    'center' => Alignment.center,
    'centerEnd' => AlignmentDirectional.centerEnd,
    'bottomStart' => AlignmentDirectional.bottomStart,
    'bottomCenter' => Alignment.bottomCenter,
    'bottomEnd' => AlignmentDirectional.bottomEnd,
    'topLeft' => Alignment.topLeft,
    'topRight' => Alignment.topRight,
    'centerLeft' => Alignment.centerLeft,
    'centerRight' => Alignment.centerRight,
    'bottomLeft' => Alignment.bottomLeft,
    'bottomRight' => Alignment.bottomRight,
    _ => null,
  };
}

/// An enum-valued slot: resolve the binding, then take the value only if it
/// resolved to a string. `context.resolve<String?>` throws when the document
/// legitimately carries another shape in the same slot (a `button.style`
/// object, for instance), which turns a widened schema into a render error.
String? readEnum(dynamic raw, RenderContext context) {
  final v = readScalar(raw, context);
  return v is String ? v : null;
}
