import '../../theme/font_features.dart';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' as core;

import '../../renderer/render_context.dart';
import '../widget_factory.dart';

/// Reads the text properties `text` and `richText` share.
mixin TextStyleReader on WidgetFactory {
  /// [style] as the text of a widget is drawn: in the theme's text colour
  /// where it names none, and with the fonts the theme declares.
  TextStyle? baseTextStyle(TextStyle? style, RenderContext context) {
    if (style?.color == null) {
      final color = context.themeManager.getColorValue('onSurface');
      if (color != null) {
        style = (style ?? const TextStyle()).copyWith(color: color);
      }
    }
    return context.themeManager.applyFonts(style);
  }

  /// The raw `style`, as the object it is or is bound to.
  Map<String, dynamic>? styleMapOf(Object? style, RenderContext context) {
    final value = style is String ? context.resolve<Object?>(style) : style;
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  /// Resolve an M3 typography role name to its theme-scoped [TextStyle].
  ///
  /// Accepts the canonical M3 names (`displayLarge` … `labelSmall`) and
  /// returns `null` for unknown values so the caller can fall back to
  /// the inline `style` block.
  TextStyle? variantStyleOf(String? variant, RenderContext context) {
    if (variant == null || variant.isEmpty) return null;
    return context.themeManager.getTextStyleValue(variant);
  }

  /// [fontSize] is the size under this style — a px `lineHeight` in a style
  /// that sets no `fontSize` of its own is divided by it.
  TextStyle? textStyleOf(dynamic style, RenderContext context,
      {double? fontSize}) {
    if (style == null) return null;

    // String form — `style: "{{theme.typography.displayLarge}}"` is a
    // binding expression that resolves to the role's TextStyle map.
    // Run through the binding resolver first; if the result is a map,
    // re-enter the Map branch below.
    if (style is String) {
      final resolved = context.resolve<dynamic>(style);
      if (resolved is Map) {
        style = Map<String, dynamic>.from(resolved);
      } else {
        return null;
      }
    }

    if (style is Map<String, dynamic>) {
      final colorValue = style[core.PropertyKeys.color];
      final resolvedColor = context.resolve(colorValue);
      final parsedColor = parseColor(resolvedColor, context);

      // `fontFamily` is a family or a fallback chain (05 §5.4.2): the
      // first entry is the family, the rest its fallbacks.
      final family =
          context.resolve<dynamic>(style[core.PropertyKeys.fontFamily]);
      final chain = family is List
          ? family.whereType<String>().where((f) => f.isNotEmpty).toList()
          : const <String>[];

      return TextStyle(
        fontSize: readDimension(style[core.PropertyKeys.fontSize], context),
        fontWeight: _parseFontWeight(
            context.resolve(style[core.PropertyKeys.fontWeight])),
        fontStyle: _parseFontStyle(context.resolve(style['fontStyle'])) ??
            // The name `richText` spans carried before `fontStyle`.
            (readBool(style['italic'], context) == true
                ? FontStyle.italic
                : null),
        color: parsedColor,
        letterSpacing: readDimension(style['letterSpacing'], context),
        wordSpacing: readDimension(style['wordSpacing'], context),
        height: readLineHeight(style, context, fontSize: fontSize),
        decoration: _parseTextDecoration(context.resolve(style['decoration'])),
        decorationColor:
            parseColor(context.resolve(style['decorationColor']), context),
        decorationStyle: _parseTextDecorationStyle(
            context.resolve(style['decorationStyle'])),
        decorationThickness:
            readDimension(style['decorationThickness'], context),
        fontFamily:
            family is String ? family : (chain.isEmpty ? null : chain.first),
        fontFamilyFallback: chain.length > 1 ? chain.sublist(1) : null,
        fontFeatures: fontFeaturesOf(context.resolve<dynamic>(
            style['fontFeatureSettings'] ?? style['fontFeatures'])),
        shadows: _parseShadows(style['shadows'], context),
        backgroundColor:
            parseColor(context.resolve(style['backgroundColor']), context),
      );
    }

    return null;
  }

  FontWeight? _parseFontWeight(dynamic value) {
    if (value == null) return null;

    if (value is String) {
      switch (value) {
        case 'thin':
        case 'w100':
          return FontWeight.w100;
        case 'extraLight':
        case 'w200':
          return FontWeight.w200;
        case 'light':
        case 'w300':
          return FontWeight.w300;
        case 'normal':
        case 'regular':
        case 'w400':
          return FontWeight.w400;
        case 'medium':
        case 'w500':
          return FontWeight.w500;
        case 'semiBold':
        case 'w600':
          return FontWeight.w600;
        case 'bold':
        case 'w700':
          return FontWeight.w700;
        case 'extraBold':
        case 'w800':
          return FontWeight.w800;
        case 'black':
        case 'w900':
          return FontWeight.w900;
        default:
          // The CSS numeric spelling the registry accepts (`"700"`), which is
          // what a document carrying web-authored styles writes. Falling
          // through to null here left the text at its inherited weight while
          // the schema reported the document valid.
          final numeric = int.tryParse(value);
          if (numeric != null) return _weightFromNumber(numeric);
          return null;
      }
    }

    if (value is num) return _weightFromNumber(value.toInt());

    return null;
  }

  /// `100`–`900` in hundreds, the one numeric vocabulary CSS and Flutter share.
  FontWeight? _weightFromNumber(int value) {
    if (value % 100 != 0) return null;
    final index = (value ~/ 100) - 1;
    if (index < 0 || index >= FontWeight.values.length) return null;
    return FontWeight.values[index];
  }

  FontStyle? _parseFontStyle(String? value) {
    switch (value) {
      case 'italic':
        return FontStyle.italic;
      case 'normal':
        return FontStyle.normal;
      default:
        return null;
    }
  }

  TextAlign? textAlignOf(String? value) {
    switch (value) {
      case 'left':
        return TextAlign.left;
      case 'right':
        return TextAlign.right;
      case 'center':
        return TextAlign.center;
      case 'justify':
        return TextAlign.justify;
      case 'start':
        return TextAlign.start;
      case 'end':
        return TextAlign.end;
      default:
        return null;
    }
  }

  TextDirection? textDirectionOf(String? value) {
    switch (value) {
      case 'ltr':
        return TextDirection.ltr;
      case 'rtl':
        return TextDirection.rtl;
      default:
        return null;
    }
  }

  TextOverflow? textOverflowOf(String? value) {
    switch (value) {
      case 'clip':
        return TextOverflow.clip;
      case 'fade':
        return TextOverflow.fade;
      case 'ellipsis':
        return TextOverflow.ellipsis;
      case 'visible':
        return TextOverflow.visible;
      default:
        return null;
    }
  }

  TextDecoration? _parseTextDecoration(String? value) {
    switch (value) {
      case 'none':
        return TextDecoration.none;
      case 'underline':
        return TextDecoration.underline;
      case 'overline':
        return TextDecoration.overline;
      case 'lineThrough':
        return TextDecoration.lineThrough;
      default:
        return null;
    }
  }

  TextDecorationStyle? _parseTextDecorationStyle(String? value) {
    switch (value) {
      case 'solid':
        return TextDecorationStyle.solid;
      case 'double':
        return TextDecorationStyle.double;
      case 'dotted':
        return TextDecorationStyle.dotted;
      case 'dashed':
        return TextDecorationStyle.dashed;
      case 'wavy':
        return TextDecorationStyle.wavy;
      default:
        return null;
    }
  }

  List<Shadow>? _parseShadows(dynamic shadows, RenderContext context) {
    if (shadows == null || shadows is! List) return null;

    return shadows.map((shadow) {
      if (shadow is Map<String, dynamic>) {
        final offset = shadow['offset'] as Map<String, dynamic>?;
        return Shadow(
          color: parseColor(context.resolve(shadow['color']), context) ??
              Colors.black,
          offset: offset != null
              ? Offset(
                  readDimension(offset['dx'] ?? offset['x'], context) ??
                      0,
                  readDimension(offset['dy'] ?? offset['y'], context) ??
                      0,
                )
              : Offset.zero,
          blurRadius: readDimension(shadow['blurRadius'], context) ?? 0,
        );
      }
      return const Shadow();
    }).toList();
  }
}
