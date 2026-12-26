import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../../utils/dsl_curve.dart';
import '../asset_picture.dart';
import '../widget_factory.dart';

/// `kenBurnsImage` (02 §2.5.16) — a slow zoom that pans from one alignment
/// to the other.
class KenBurnsImageWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    return applyCommonWrappers(
      _KenBurns(
        image: assetPicture(
          stringOf(properties['src'], context) ?? '',
          context,
          // Fills what room there is, and takes none where there is no limit.
          missing: LimitedBox(
            maxWidth: 0,
            maxHeight: 0,
            child: SizedBox.expand(
              child: ColoredBox(
                  color: context.themeManager.colorOr(
                      'surfaceContainerHighest', Colors.grey.shade300)),
            ),
          ),
          fit: switch (readEnum(properties['fit'], context)) {
            'fill' => BoxFit.fill,
            'contain' => BoxFit.contain,
            'fitWidth' => BoxFit.fitWidth,
            'fitHeight' => BoxFit.fitHeight,
            'none' => BoxFit.none,
            'scaleDown' => BoxFit.scaleDown,
            _ => BoxFit.cover,
          },
        ),
        duration: Duration(
            milliseconds:
                numberOf(properties['duration'], context)?.round() ?? 8000),
        intensity: numberOf(properties['intensity'], context) ?? 0.15,
        start: alignmentOf(properties['startAlignment'], context) ??
            AlignmentDirectional.topStart,
        end: alignmentOf(properties['endAlignment'], context) ??
            AlignmentDirectional.bottomEnd,
        curve: readCurve(context.resolve<Object?>(properties['curve']),
            fallback: Curves.linear),
        loop: boolOf(properties['loop'], context) ?? true,
        width: dimensionOf(properties['width'], context),
        height: dimensionOf(properties['height'], context),
      ),
      properties,
      context,
    );
  }
}

class _KenBurns extends StatefulWidget {
  const _KenBurns({
    required this.image,
    required this.duration,
    required this.intensity,
    required this.start,
    required this.end,
    required this.curve,
    required this.loop,
    this.width,
    this.height,
  });

  final Widget image;
  final Duration duration;
  final double intensity;
  final AlignmentGeometry start;
  final AlignmentGeometry end;
  final Curve curve;
  final bool loop;
  final double? width;
  final double? height;

  @override
  State<_KenBurns> createState() => _KenBurnsState();
}

class _KenBurnsState extends State<_KenBurns>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: widget.duration);

  @override
  void initState() {
    super.initState();
    _play();
  }

  @override
  void didUpdateWidget(_KenBurns old) {
    super.didUpdateWidget(old);
    if (old.duration == widget.duration && old.loop == widget.loop) return;
    _controller.duration = widget.duration;
    _play();
  }

  void _play() {
    if (widget.loop && widget.duration > Duration.zero) {
      _controller.repeat(reverse: true);
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: widget.width,
        height: widget.height,
        child: ClipRect(
          child: AnimatedBuilder(
            animation: _controller,
            child: widget.image,
            builder: (context, child) {
              final t = widget.curve.transform(_controller.value);
              return Transform.scale(
                scale: 1 + widget.intensity * t,
                // Zoomed about a point, the picture shows the part around it.
                alignment: AlignmentGeometry.lerp(widget.start, widget.end, t)!,
                child: child,
              );
            },
          ),
        ),
      );
}
