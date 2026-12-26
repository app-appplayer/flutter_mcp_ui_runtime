import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' as core;

import '../../accessibility/accessibility_properties.dart';
import '../../renderer/render_context.dart';
import '../decoration/box_decoration_resolver.dart';
import '../widget_factory.dart';
import 'drop_cap.dart';
import 'text_style_reader.dart';

/// Factory for Text widgets
class TextWidgetFactory extends WidgetFactory with TextStyleReader {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Extract and resolve text value.
    // Canonical key is `text`; `content` and `value`
    // are legacy aliases accepted for backward compatibility.
    final textValue = properties[core.PropertyKeys.text] ??
        properties[core.PropertyKeys.content] ??
        properties[core.PropertyKeys.value] ??
        '';
    var value = context.resolve<String>(textValue);

    // Apply text transform
    final textTransform = context.resolve<String?>(properties['textTransform']);
    if (textTransform != null) {
      switch (textTransform) {
        case 'uppercase':
          value = value.toUpperCase();
          break;
        case 'lowercase':
          value = value.toLowerCase();
          break;
        case 'capitalize':
          if (value.isNotEmpty) {
            value = value[0].toUpperCase() + value.substring(1);
          }
          break;
      }
    }

    // Resolve `variant` first (M3 typography role) so it can act as the
    // base TextStyle. Inline `style` then layers on top via `merge`.
    final variantValue = context.resolve(properties['variant']) as String?;
    final variantStyle = variantStyleOf(variantValue, context);
    final inlineStyle = textStyleOf(
        properties[core.PropertyKeys.style], context,
        fontSize: variantStyle?.fontSize);
    TextStyle? mergedStyle = variantStyle == null
        ? inlineStyle
        : (inlineStyle == null
            ? variantStyle
            : variantStyle.merge(inlineStyle));

    // Pin an explicit color when the author left it unspecified. Without
    // this `mergedStyle.color == null` falls through to Flutter's
    // ambient `DefaultTextStyle.of(context).color` — which inherits from
    // an ancestor `Theme` whose brightness may briefly diverge from the
    // ThemeManager's effective mode during host tab transitions (an
    // AppRendererScreen remount sees a stale `MediaQuery` /
    // `Theme(brightness:)` frame before the host wrap re-applies its
    // override). Visible in dark mode only — both ambient branches yield
    // near-black under light, so the divergence is invisible there; in
    // dark the same race surfaces as a black-on-dark text frame after
    // tab cycling. Resolving against `theme.color.onSurface` (the M3
    // canonical text colour) breaks the ambient dependency: the colour
    // now follows the ThemeManager's effective mode directly, which is
    // host-override-pinned (see [_resolveEffectiveMode] / [flutterThemeMode]).
    // The DSL deliberately omits a `color` field on typography
    // roles (Material 3 typography / colour separation), so this is a
    // resolved fallback applied at render time — author-supplied
    // `style.color` still wins via `merge` above.
    // The fonts are the ones the theme chain declares (05 §5.17).
    mergedStyle = baseTextStyle(mergedStyle, context);

    // Resolve shader-fill: Phase 1.B `style.shader` (Gradient ref).
    // When set we wrap with `ShaderMask` so the gradient covers the
    // glyph bounds at paint time. The base TextStyle's `color` is
    // ignored (white srcIn — the mask provides the colour).
    final inlineStyleMap =
        styleMapOf(properties[core.PropertyKeys.style], context);
    final shaderSpec = inlineStyleMap?['shader'];
    final Gradient? gradient = shaderSpec is Map
        ? BoxDecorationResolver.resolveGradient(shaderSpec, context, this)
        : null;

    // DropCap — render the first character enlarged with the
    // surrounding text indented for `lines` lines and continuing
    // full-width below. Mutually exclusive with `maxLines`.
    final dropCap = context.resolve<Object?>(properties['dropCap']);
    final textScaler = switch (
        readDimension(properties['textScaleFactor'], context)) {
      final double factor => TextScaler.linear(factor),
      _ => null,
    };
    final drawnStyle = gradient != null
        ? (mergedStyle ?? const TextStyle()).copyWith(color: Colors.white)
        : mergedStyle;
    final textAlign = textAlignOf(
        context.resolve(properties[core.PropertyKeys.textAlign]));
    final textDirection =
        textDirectionOf(context.resolve(properties['textDirection']));
    final semanticsLabel =
        context.resolve(properties['semanticsLabel']) as String? ??
            AccessibilityProperties.of(properties, context).label;
    if (dropCap is Map) {
      return applyCommonWrappers(
        _filled(
          DropCapText(
            span: TextSpan(text: value, style: drawnStyle),
            capStyle: textStyleOf(dropCap['style'], context),
            glyph: stringOf(dropCap['glyph'], context),
            lines: intOf(dropCap['lines'], context) ?? 3,
            textAlign: textAlign,
            textDirection: textDirection,
            textScaler: textScaler,
            semanticsLabel: semanticsLabel,
          ),
          gradient,
        ),
        AccessibilityProperties.withoutLabel(properties),
        context,
      );
    }

    // Build text widget
    final text = _filled(
      Text(
        value,
        style: drawnStyle,
        textAlign: textAlign,
        textDirection: textDirection,
        overflow: textOverflowOf(context.resolve(properties['overflow'])),
        maxLines: intOf(properties[core.PropertyKeys.maxLines], context),
        softWrap: boolOf(properties['softWrap'], context) ?? true,
        textScaler: textScaler,
        semanticsLabel: semanticsLabel,
      ),
      gradient,
    );

    return applyCommonWrappers(
        text, AccessibilityProperties.withoutLabel(properties), context);
  }

  static Widget _filled(Widget text, Gradient? gradient) => gradient == null
      ? text
      : BoxDecorationResolver.filledWith(gradient, text);
}
