import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import '../../animations/moved_area.dart';
import '../../renderer/render_context.dart';
import '../../utils/dsl_curve.dart';
import '../widget_factory.dart';

/// `scrollAnimated` (02 §2.12.10) — each binding maps a stretch of the
/// scroll offset to a property.
class ScrollAnimatedWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    final child = properties['child'];
    if (child is! Map) return const SizedBox.shrink();
    return applyCommonWrappers(
      _ScrollAnimated(
        tweens: [
          for (final raw in listOf(properties['bindings'], context) ?? const [])
            if (raw is Map)
              _ScrollTween(
                property: stringOf(raw['property'], context) ?? '',
                fromOffset: numberOf(raw['fromOffset'], context) ?? 0,
                toOffset: numberOf(raw['toOffset'], context) ?? 0,
                fromValue: numberOf(raw['fromValue'], context) ?? 0,
                toValue: numberOf(raw['toValue'], context) ?? 0,
                curve: readCurve(context.resolve<Object?>(raw['curve']),
                    fallback: Curves.linear),
              ),
        ],
        child: context.buildWidget(Map<String, dynamic>.from(child)),
      ),
      properties,
      context,
    );
  }
}

class _ScrollTween {
  const _ScrollTween({
    required this.property,
    required this.fromOffset,
    required this.toOffset,
    required this.fromValue,
    required this.toValue,
    required this.curve,
  });

  final String property;
  final double fromOffset;
  final double toOffset;
  final double fromValue;
  final double toValue;
  final Curve curve;

  double at(double offset) {
    final span = toOffset - fromOffset;
    final progress = span == 0
        ? (offset < fromOffset ? 0.0 : 1.0)
        : ((offset - fromOffset) / span).clamp(0.0, 1.0);
    return lerpDouble(fromValue, toValue, curve.transform(progress))!;
  }
}

class _ScrollAnimated extends StatelessWidget {
  const _ScrollAnimated({required this.tweens, required this.child});

  final List<_ScrollTween> tweens;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Outside a scroll view nothing scrolls: the offset is where it starts.
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null) return _at(0);
    return AnimatedBuilder(
      animation: position,
      builder: (_, __) => _at(position.hasPixels ? position.pixels : 0),
    );
  }

  Widget _at(double offset) {
    var opacity = 1.0, scale = 1.0, x = 0.0, y = 0.0, angle = 0.0;
    for (final tween in tweens) {
      final value = tween.at(offset);
      switch (tween.property) {
        case 'opacity':
          opacity = value.clamp(0.0, 1.0);
        case 'scale':
          scale = value;
        case 'translateX':
          x = value;
        case 'translateY':
          y = value;
        case 'rotate':
          angle = value;
      }
    }
    // Every layer is always there, so the child keeps its state. The opacity
    // is inside what moves it: it takes touches only within its bounds.
    return Moved(
      child: Transform.translate(
        offset: Offset(x, y),
        child: Transform.rotate(
          angle: angle,
          child: Transform.scale(
            scale: scale,
            child: Opacity(opacity: opacity, child: child),
          ),
        ),
      ),
    );
  }
}
