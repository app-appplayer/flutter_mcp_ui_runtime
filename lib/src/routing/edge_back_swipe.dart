import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Lets a finger drawn from the edge of an iOS screen take [route] back, as
/// it does a page with the platform's own transition.
class EdgeBackSwipe extends StatefulWidget {
  const EdgeBackSwipe({
    super.key,
    required this.route,
    required this.controller,
    required this.child,
  });

  final PageRoute<Object?> route;
  final AnimationController controller;
  final Widget child;

  @override
  State<EdgeBackSwipe> createState() => _EdgeBackSwipeState();
}

class _EdgeBackSwipeState extends State<EdgeBackSwipe> {
  /// How wide the edge is, and how fast a fling is in screen widths a second:
  /// the platform's own.
  static const double _edge = 20;
  static const double _fling = 1;

  late final HorizontalDragGestureRecognizer _drag =
      HorizontalDragGestureRecognizer(debugOwner: this)
        ..onStart = _start
        ..onUpdate = _update
        ..onEnd = _end
        ..onCancel = _cancel;

  NavigatorState? _under;

  @override
  void dispose() {
    _drag.dispose();
    final under = _under;
    if (under != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (under.mounted) under.didStopUserGesture();
      });
    }
    super.dispose();
  }

  double get _width => context.size?.width ?? 1;

  double _backwards(double along) =>
      Directionality.of(context) == TextDirection.rtl ? -along : along;

  void _start(DragStartDetails details) {
    if (!widget.route.popGestureEnabled) return;
    _under = widget.route.navigator?..didStartUserGesture();
  }

  void _update(DragUpdateDetails details) {
    if (_under == null) return;
    widget.controller.value -=
        _backwards(details.primaryDelta ?? 0) / _width;
  }

  void _end(DragEndDetails details) =>
      _finish(_backwards(details.velocity.pixelsPerSecond.dx) / _width);

  void _cancel() => _finish(0);

  void _finish(double velocity) {
    final under = _under;
    if (under == null) return;
    _under = null;
    final controller = widget.controller;
    final stays = !widget.route.isCurrent
        ? widget.route.isActive
        : velocity.abs() >= _fling
            ? velocity < 0
            : controller.value > 0.5;
    if (stays) {
      controller.animateTo(1,
          duration: const Duration(milliseconds: 350),
          curve: Curves.fastEaseInToSlowEaseOut);
    } else if (widget.route.isCurrent) {
      under.pop();
      if (controller.isAnimating) {
        controller.animateBack(0,
            duration: const Duration(milliseconds: 350),
            curve: Curves.fastEaseInToSlowEaseOut);
      }
    }
    if (!controller.isAnimating) {
      under.didStopUserGesture();
      return;
    }
    late final AnimationStatusListener done;
    done = (_) {
      controller.removeStatusListener(done);
      under.didStopUserGesture();
    };
    controller.addStatusListener(done);
  }

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          PositionedDirectional(
            start: 0,
            top: 0,
            bottom: 0,
            width: _edge,
            child: Listener(
              onPointerDown: (event) {
                if (widget.route.popGestureEnabled) _drag.addPointer(event);
              },
              behavior: HitTestBehavior.translucent,
            ),
          ),
        ],
      );
}
