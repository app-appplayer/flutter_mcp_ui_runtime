import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../../utils/dsl_curve.dart';
import '../widget_factory.dart';

/// An [AnimatedContainer] whose box may gain or lose a size.
///
/// A size is animated between two numbers. A box that had no height and gets
/// one, or the reverse, has nothing to animate between, and Flutter refuses
/// to interpolate a bounded box with an unbounded one. That one change is
/// taken at once: the container starts over while its child stays mounted.
class _SizedAnimatedContainer extends StatefulWidget {
  const _SizedAnimatedContainer({
    required this.duration,
    required this.curve,
    required this.clipBehavior,
    this.width,
    this.height,
    this.padding,
    this.margin,
    this.alignment,
    this.decoration,
    this.foregroundDecoration,
    this.constraints,
    this.transform,
    this.transformAlignment,
    this.onEnd,
    this.child,
  });

  final Duration duration;
  final Curve curve;
  final Clip clipBehavior;
  final double? width;
  final double? height;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final AlignmentGeometry? alignment;
  final Decoration? decoration;
  final Decoration? foregroundDecoration;
  final BoxConstraints? constraints;
  final Matrix4? transform;
  final AlignmentGeometry? transformAlignment;
  final VoidCallback? onEnd;
  final Widget? child;

  @override
  State<_SizedAnimatedContainer> createState() =>
      _SizedAnimatedContainerState();
}

class _SizedAnimatedContainerState extends State<_SizedAnimatedContainer> {
  final _child = GlobalKey();

  /// Which sides of the box are bounded, as the container lays it out.
  Object get _bounds {
    final sized = widget.width != null || widget.height != null;
    final box = sized
        ? widget.constraints?.tighten(
                width: widget.width, height: widget.height) ??
            BoxConstraints.tightFor(
                width: widget.width, height: widget.height)
        : widget.constraints;
    return (
      box == null,
      box?.maxWidth.isFinite,
      box?.maxHeight.isFinite,
    );
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    return AnimatedContainer(
      key: ValueKey(_bounds),
      duration: widget.duration,
      curve: widget.curve,
      width: widget.width,
      height: widget.height,
      padding: widget.padding,
      margin: widget.margin,
      alignment: widget.alignment,
      decoration: widget.decoration,
      foregroundDecoration: widget.foregroundDecoration,
      constraints: widget.constraints,
      transform: widget.transform,
      transformAlignment: widget.transformAlignment,
      clipBehavior: widget.clipBehavior,
      onEnd: widget.onEnd,
      child: child == null ? null : KeyedSubtree(key: _child, child: child),
    );
  }
}

/// Factory for AnimatedContainer widgets
class AnimatedContainerWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Extract properties
    final duration =
        Duration(milliseconds: dimensionOf(properties['duration'], context)?.toInt() ?? 300);
    final curve = readCurve(context.resolve<Object?>(properties['curve']));
    // Resolved, not cast. `parseDimension` does not read a binding, so
    // `"width": "{{w}}"` came back null and the box had no size to animate
    // BETWEEN — which is the one thing this widget exists to do. A size that
    // changes comes from state; reading it as a literal only made the
    // constant case work, and that case does not need an animated container.
    final width = dimensionOf(properties['width'], context);
    final height = dimensionOf(properties['height'], context);
    final padding = insetsOf(properties['padding'], context);
    final margin = insetsOf(properties['margin'], context);
    final alignment = alignmentOf(properties['alignment'], context);
    final decoration = _parseDecoration(properties['decoration'], context);
    final foregroundDecoration =
        _parseDecoration(properties['foregroundDecoration'], context);
    final constraints = constraintsOf(properties['constraints'], context);
    final transform = _parseMatrix4(properties['transform']);
    final transformAlignment = alignmentOf(properties['transformAlignment'], context);
    final clipBehavior = _parseClip(properties['clipBehavior']) ?? Clip.none;

    // Extract child widget (support both 'child' and 'children' per MCP UI DSL spec)
    final childDef = (properties['child'] ?? definition['child'])
        as Map<String, dynamic>?;
    final childrenDef = properties['children'] as List<dynamic>? ??
        definition['children'] as List<dynamic>?;
    Widget? child;
    if (childDef != null) {
      child = context.buildWidget(childDef);
    } else if (childrenDef != null && childrenDef.isNotEmpty) {
      child = context.buildWidget(childrenDef.first as Map<String, dynamic>);
    }

    // Extract action handlers
    final onEnd = actionOf(properties['onEnd'], context);

    Widget animatedContainer = _SizedAnimatedContainer(
      duration: duration,
      curve: curve,
      width: width,
      height: height,
      padding: padding,
      margin: margin,
      alignment: alignment,
      decoration: decoration,
      foregroundDecoration: foregroundDecoration,
      constraints: constraints,
      transform: transform,
      transformAlignment: transformAlignment,
      clipBehavior: clipBehavior,
      onEnd: onEnd != null
          ? () {
              context.actionHandler.execute(onEnd, context);
            }
          : null,
      child: child,
    );

    return applyCommonWrappers(animatedContainer, properties, context);
  }

  Decoration? _parseDecoration(dynamic decoration, RenderContext context) {
    if (decoration == null) return null;

    // String binding form — resolves to a Map.
    if (decoration is String) {
      final resolved = context.resolve<dynamic>(decoration);
      if (resolved is Map) {
        decoration = Map<String, dynamic>.from(resolved);
      } else {
        return null;
      }
    }

    if (decoration is Map<String, dynamic>) {
      return BoxDecoration(
        color: parseColor(context.resolve(decoration['color']), context),
        borderRadius: _parseBorderRadius(decoration['borderRadius']),
        border: _parseBorder(decoration['border'], context),
      );
    }

    return null;
  }

  BorderRadius? _parseBorderRadius(dynamic value) {
    if (value == null) return null;

    if (value is num) {
      return BorderRadius.circular(value.toDouble());
    }

    return null;
  }

  Border? _parseBorder(dynamic border, RenderContext context) {
    if (border == null) return null;

    if (border is Map<String, dynamic>) {
      final color =
          parseColor(context.resolve(border['color']), context) ?? Colors.black;
      final width = border['width']?.toDouble() ?? 1.0;

      return Border.all(color: color, width: width);
    }

    return null;
  }

  Matrix4? _parseMatrix4(dynamic transform) {
    if (transform == null) return null;

    if (transform is Map<String, dynamic>) {
      final type = transform['type'] as String?;
      switch (type) {
        case 'scale':
          final scale = transform['scale']?.toDouble() ?? 1.0;
          return Matrix4.identity()..scaleByDouble(scale, scale, scale, 1.0);
        case 'rotate':
          final angle = transform['angle']?.toDouble() ?? 0.0;
          return Matrix4.identity()..rotateZ(angle);
        case 'translate':
          final x = transform['x']?.toDouble() ?? 0.0;
          final y = transform['y']?.toDouble() ?? 0.0;
          return Matrix4.identity()..translateByDouble(x, y, 0.0, 1.0);
        default:
          return null;
      }
    }

    return null;
  }

  Clip? _parseClip(String? value) {
    switch (value) {
      case 'none':
        return Clip.none;
      case 'hardEdge':
        return Clip.hardEdge;
      case 'antiAlias':
        return Clip.antiAlias;
      case 'antiAliasWithSaveLayer':
        return Clip.antiAliasWithSaveLayer;
      default:
        return null;
    }
  }
}
