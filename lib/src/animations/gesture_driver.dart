import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'gesture_animation.dart';

/// Reads the gesture of an `animation` (16 §16.7) on [child] and tells how far
/// it has brought the animation, up to the end it settles on.
class GestureDriver extends StatefulWidget {
  const GestureDriver({
    super.key,
    required this.gesture,
    required this.progress,
    required this.duration,
    required this.curve,
    required this.onProgress,
    required this.onDone,
    required this.child,
  });

  final GestureAnimationController gesture;

  /// Where the animation is.
  final double progress;

  /// Of the way it goes by itself once the gesture is let go.
  final Duration duration;
  final Curve curve;

  final void Function(double progress, {bool starts}) onProgress;

  /// It has gone to its end after a gesture.
  final void Function() onDone;
  final Widget child;

  @override
  State<GestureDriver> createState() => _GestureDriverState();
}

class _GestureDriverState extends State<GestureDriver>
    with SingleTickerProviderStateMixin {
  late final AnimationController _settling =
      AnimationController(vsync: this, duration: widget.duration)
        ..addListener(_onSettle)
        ..addStatusListener(_onSettled);
  double _settleFrom = 0;
  double _settleTo = 0;

  /// The reading of the gesture when it started, and where it started.
  double _base = 0;
  Offset _start = Offset.zero;
  bool _held = false;
  double _turned = 0;

  /// Where the animation is: several moves may come before the next frame.
  late double _progress = widget.progress;

  /// How far a scroll view inside has been pulled past its start.
  double _pulled = 0;

  String get _kind => widget.gesture.gesture;

  void _tell(double progress, {bool starts = false}) {
    _progress = progress;
    widget.onProgress(progress, starts: starts);
  }

  @override
  void dispose() {
    _settling.dispose();
    super.dispose();
  }

  void _begin([Offset at = Offset.zero]) {
    _settling.stop();
    _held = true;
    _turned = 0;
    _start = at;
    _base = widget.gesture.offsetAt(_progress);
    _tell(_progress, starts: true);
  }

  void _read(double offset) =>
      _tell(widget.gesture.calculateProgress(offset));

  void _letGo() {
    if (!_held) return;
    _held = false;
    _settleFrom = _progress;
    _settleTo = widget.gesture.isComplete(_progress) ? 1 : 0;
    if (_settleFrom == _settleTo ||
        widget.duration == Duration.zero ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      _tell(_settleTo);
      if (_settleTo == 1) widget.onDone();
      return;
    }
    _settling
      ..duration = widget.duration
      ..forward(from: 0);
  }

  void _onSettle() => _tell(_settleFrom +
      (_settleTo - _settleFrom) * widget.curve.transform(_settling.value));

  void _onSettled(AnimationStatus status) {
    if (status == AnimationStatus.completed && _settleTo == 1) widget.onDone();
  }

  void _drag(Offset at) {
    final moved = at - _start;
    _read(_base + (_kind == 'horizontalDrag' ? moved.dx : moved.dy));
  }

  /// [rotation] without the jump at half a turn.
  double _turn(double rotation) {
    final last = _turned;
    final step = (rotation - last + math.pi) % (2 * math.pi) - math.pi;
    return _turned = last + step;
  }

  void _onScale(ScaleUpdateDetails details) {
    // One finger neither pinches nor turns.
    if (details.pointerCount < 2) return;
    if (!_held) _begin();
    _read(_kind == 'pinch' ? _base * details.scale : _base + _turn(details.rotation));
  }

  /// A scroll view inside takes the finger itself; past its start it says how
  /// far it is pulled.
  bool _onScroll(ScrollNotification notice) {
    if (notice.metrics.axis != Axis.vertical || notice.depth != 0) return false;
    switch (notice) {
      case OverscrollNotification(:final overscroll, :final dragDetails)
          when overscroll < 0 && dragDetails != null:
        _pull(_pulled - overscroll);
      case ScrollUpdateNotification(:final metrics, :final dragDetails)
          when dragDetails != null:
        final past = metrics.minScrollExtent - metrics.pixels;
        if (past > 0) {
          _pull(past);
        } else if (_held && _pulled > 0) {
          _pull(0);
        }
      case ScrollUpdateNotification() || ScrollEndNotification() when _held:
        _pulled = 0;
        _letGo();
      default:
    }
    return false;
  }

  void _pull(double pulled) {
    if (!_held) _begin();
    _pulled = pulled;
    _read(_base + pulled);
  }

  @override
  Widget build(BuildContext context) {
    void start(DragStartDetails details) => _begin(details.globalPosition);
    void update(DragUpdateDetails details) => _drag(details.globalPosition);
    void end(DragEndDetails _) => _letGo();
    final detector = switch (_kind) {
      'horizontalDrag' => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: start,
          onHorizontalDragUpdate: update,
          onHorizontalDragEnd: end,
          onHorizontalDragCancel: _letGo,
          child: widget.child,
        ),
      'verticalDrag' || 'pull' => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: start,
          onVerticalDragUpdate: update,
          onVerticalDragEnd: end,
          onVerticalDragCancel: _letGo,
          child: widget.child,
        ),
      'pinch' || 'rotate' => RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            _TwoFingers: GestureRecognizerFactoryWithHandlers<_TwoFingers>(
              _TwoFingers.new,
              (recognizer) => recognizer
                ..onUpdate = _onScale
                ..onEnd = (_) => _letGo(),
            ),
          },
          child: widget.child,
        ),
      _ => widget.child,
    };
    return _kind == 'pull'
        ? NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: detector,
          )
        : detector;
  }
}

/// Takes two fingers that turn in place, which move neither their middle nor
/// their distance, as well as two that part.
class _TwoFingers extends ScaleGestureRecognizer {
  /// In radians; about what a scale has to change by to be one.
  static const double _slop = 0.1;

  final Map<int, Offset> _fingers = {};
  double? _first;
  bool _taken = false;

  @override
  void handleEvent(PointerEvent event) {
    super.handleEvent(event);
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _fingers.remove(event.pointer);
      _first = null;
      _taken = false;
    } else if (event is PointerDownEvent || event is PointerMoveEvent) {
      _fingers[event.pointer] = event.position;
      if (event is PointerDownEvent) _first = null;
    }
    if (_taken || _fingers.length != 2) return;
    final angle = (_fingers.values.last - _fingers.values.first).direction;
    final first = _first ??= angle;
    // The shorter way round.
    final turn = (angle - first + math.pi) % (2 * math.pi) - math.pi;
    if (turn.abs() > _slop) {
      _taken = true;
      resolve(GestureDisposition.accepted);
    }
  }
}
