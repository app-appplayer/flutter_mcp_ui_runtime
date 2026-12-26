import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show WidgetSpecRegistry;

import '../renderer/render_context.dart';
import '../utils/color_parser.dart' show DslColor;
import '../utils/dsl_curve.dart';
import '../widgets/widget_factory.dart' show readAction;
import 'animation_service.dart';
import 'animation_track.dart';
import 'gesture_animation.dart';
import 'gesture_driver.dart';
import 'moved_area.dart';
import 'scroll_linked_animation.dart';

/// A widget the `animation` action can address by `id`, or that declares an
/// `animation` of its own (MCP UI DSL 16 §16.2, §16.10).
///
/// Until an animation runs on it, it is its child and nothing else.
class AnimationTarget extends StatefulWidget {
  const AnimationTarget({
    super.key,
    required this.id,
    required this.definition,
    required this.context,
    required this.service,
    required this.child,
    required this.rebuild,
  });

  /// Null for a widget that only declares its own `animation`.
  final String? id;
  final Map<String, dynamic> definition;
  final RenderContext context;
  final AnimationService? service;

  /// The widget as the document declares it.
  final Widget child;

  /// The widget with some of its properties replaced.
  final Widget Function(Map<String, dynamic> replaced) rebuild;

  /// Whether [definition] declares an `animation` that plays by itself. One
  /// with a `driver` follows a gesture or a scroll (§16.7, §16.8).
  static bool playsByItself(Map<String, dynamic> definition) {
    final raw = definition['animation'];
    return raw is Map &&
        raw['driver'] == null &&
        (raw['property'] is String ||
            raw['animations'] is List ||
            raw['physics'] is Map && raw['to'] != null);
  }

  /// Whether a gesture or a scroll drives the `animation` of [definition].
  static bool isDriven(Map<String, dynamic> definition) {
    final raw = definition['animation'];
    return raw is Map &&
        (raw['driver'] == 'gesture' || raw['driver'] == 'scroll') &&
        raw['properties'] is Map;
  }

  @override
  State<AnimationTarget> createState() => _AnimationTargetState();
}

/// One property under way, or holding the value it ended on.
class _Driven {
  _Driven(this.track, this.startedAt, this.start);

  final AnimationTrack track;

  /// On the ticker's clock.
  final Duration startedAt;

  /// Where it goes from.
  Object? start;
  bool begun = false;
  bool ended = false;
  Object? value;
}

class _Play {
  _Play(this.driven, this.onComplete);

  final List<_Driven> driven;
  final void Function()? onComplete;
}

class _AnimationTargetState extends State<AnimationTarget>
    with SingleTickerProviderStateMixin
    implements AnimatedTarget {
  /// Drawn over the widget where the widget declares no such property.
  static const Set<String> _layers = {
    'opacity', 'translateX', 'translateY', 'scale', 'rotation', slideX, slideY,
  };

  final GlobalKey _childKey = GlobalKey();
  late final Ticker _ticker = createTicker(_advance);
  Duration _now = Duration.zero;
  final List<_Play> _plays = [];

  /// The value of each property an animation drove, by property.
  final Map<String, _Driven> _current = {};

  GestureAnimationController? _gesture;
  ScrollLinkedAnimationController? _scroll;

  /// What the scroll that drives this widget is read from.
  Listenable? _scrolled;

  /// How far the gesture has brought the animation.
  double _progress = 0;

  /// The values the driver gave, by property.
  final Map<String, _Driven> _linked = {};

  @override
  void initState() {
    super.initState();
    _register();
    _readDriver();
    if (AnimationTarget.playsByItself(widget.definition)) {
      scheduleMicrotask(() {
        if (mounted) _playDeclared();
      });
    }
  }

  @override
  void didUpdateWidget(AnimationTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.service != widget.service) {
      final id = oldWidget.id;
      if (id != null) oldWidget.service?.removeTarget(id, this);
      _register();
    }
    _readDriver();
    _followScroll();
    _show(_driverValues());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _followScroll();
    _show(_driverValues());
  }

  void _readDriver() {
    _gesture = null;
    _scroll = null;
    if (!AnimationTarget.isDriven(widget.definition)) return;
    final raw = Map<String, dynamic>.from(widget.definition['animation'] as Map);
    final resolved = <String, dynamic>{
      for (final key in ['gesture', 'range', 'scrollTarget', 'scrollRange'])
        if (raw[key] != null) key: _plain(raw[key]),
      'properties': <String, dynamic>{
        for (final entry in (raw['properties'] as Map).entries)
          if (entry.value case final Map ends)
            '${entry.key}': <String, dynamic>{
              'from': animatedValue(ends['from'], widget.context),
              'to': animatedValue(ends['to'], widget.context),
            },
      },
    };
    if (raw['driver'] == 'gesture') {
      _gesture = GestureAnimationController.fromJson(resolved);
    } else {
      _scroll = ScrollLinkedAnimationController.fromJson(resolved);
    }
  }

  /// [raw] with its bindings resolved, a map with those of its fields.
  Object? _plain(Object? raw) => raw is Map
      ? <String, dynamic>{
          for (final entry in raw.entries)
            '${entry.key}': widget.context.resolve<Object?>(entry.value),
        }
      : widget.context.resolve<Object?>(raw);

  void _followScroll() {
    final scroll = _scroll;
    final next = scroll == null
        ? null
        : scroll.scrollTarget.isEmpty
            ? Scrollable.maybeOf(context)?.position
            : widget.service?.scrollOf(scroll.scrollTarget);
    if (identical(next, _scrolled)) return;
    _scrolled?.removeListener(_onScroll);
    _scrolled = next?..addListener(_onScroll);
  }

  /// A scroll view may report while it lays out; the frame it is laid out in
  /// is then the one to follow.
  void _onScroll() {
    void take() {
      if (mounted) setState(() => _show(_driverValues()));
    }

    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => take());
      SchedulerBinding.instance.scheduleFrame();
    } else {
      take();
    }
  }

  Map<String, Object?> _driverValues() {
    final gesture = _gesture;
    if (gesture != null) return gesture.getPropertyValues(_progress);
    final offset = switch (_scrolled) {
      final ValueNotifier<double> reported => reported.value,
      final ScrollPosition position when position.hasPixels => position.pixels,
      _ => 0.0,
    };
    return _scroll?.getPropertyValues(offset) ?? const {};
  }

  /// Puts what the driver gives on screen. A property another animation has
  /// taken since stays with that one until the driver [starts] again.
  void _show(Map<String, Object?> values, {bool starts = false}) {
    _linked.removeWhere((property, one) {
      if (values.containsKey(property)) return false;
      if (identical(_current[property], one)) _current.remove(property);
      return true;
    });
    for (final MapEntry(key: property, :value) in values.entries) {
      final held = _current[property];
      final one = _linked[property] ??= _Driven(
          AnimationTrack(property: property, to: value, curve: Curves.linear),
          Duration.zero,
          null)
        ..begun = true
        ..ended = true;
      one.value = value;
      if (held == null || starts) _current[property] = one;
    }
  }

  void _onGesture(double progress, {bool starts = false}) => setState(() {
        _progress = progress;
        _show(_driverValues(), starts: starts);
      });

  void _onGestureDone() {
    final raw = widget.definition['animation'];
    final onComplete =
        raw is Map ? readAction(raw['onComplete'], widget.context) : null;
    if (onComplete == null) return;
    unawaited(
        widget.context.actionHandler.execute(onComplete, widget.context));
  }

  /// Tells those the scroll of this widget drives how far it is.
  bool _reportScroll(ScrollMetrics metrics, int depth) {
    final id = widget.id;
    if (id != null && depth == 0) {
      widget.service?.scrollOf(id).value = metrics.pixels;
    }
    return false;
  }

  void _register() {
    final id = widget.id;
    if (id != null) widget.service?.addTarget(id, this);
  }

  @override
  void dispose() {
    final id = widget.id;
    if (id != null) widget.service?.removeTarget(id, this);
    _scrolled?.removeListener(_onScroll);
    _ticker.dispose();
    super.dispose();
  }

  void _playDeclared() {
    final raw = Map<String, dynamic>.from(widget.definition['animation'] as Map);
    final onComplete = readAction(raw['onComplete'], widget.context);
    play(
      animationTracksOf(raw, widget.context),
      onComplete: onComplete != null
          ? () => unawaited(widget.context.actionHandler
              .execute(onComplete, widget.context))
          : null,
    );
  }

  bool _declares(String property) =>
      WidgetSpecRegistry.getSpec('${widget.definition['type']}')
          ?.parameters
          .containsKey(property) ??
      false;

  @override
  bool canDrive(String property) =>
      _declares(property) ||
      _layers.contains(property) ||
      property == 'width' ||
      property == 'height';

  /// The value on screen.
  Object? _valueOf(String property) {
    final driven = _current[property];
    if (driven != null && driven.begun) return driven.value;
    if (_declares(property)) {
      final raw =
          widget.context.resolve<Object?>(widget.definition[property]);
      if (raw is Map && raw['value'] is num) return raw['value'];
      if (raw is String) return animatedColor(raw, widget.context) ?? raw;
      if (raw != null) return raw;
    }
    final box = context.findRenderObject();
    return switch (property) {
      'opacity' || 'scale' => 1.0,
      'translateX' || 'translateY' || 'rotation' || slideX || slideY => 0.0,
      'width' => box is RenderBox && box.hasSize ? box.size.width : null,
      'height' => box is RenderBox && box.hasSize ? box.size.height : null,
      _ => null,
    };
  }

  @override
  void play(List<AnimationTrack> tracks, {void Function()? onComplete}) {
    if (tracks.isEmpty) return;
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final driven = <_Driven>[];
    for (final track in tracks) {
      final one = _Driven(track, _now, track.from);
      driven.add(one);
      if (still) {
        final start = track.from ?? _valueOf(track.property);
        one
          ..begun = true
          ..ended = true
          ..value = track.runs == null
              ? track.to
              : track.valueAt(track.end!, start);
        _current[track.property] = one;
        continue;
      }
      // An animation that waits shows where it will start from, where it
      // says so, unless an earlier one of the same play drives the property.
      if (track.from != null &&
          !driven.any((other) =>
              !identical(other, one) &&
              other.track.property == track.property)) {
        _current[track.property] = one
          ..begun = true
          ..value = track.from;
      }
    }
    setState(() {});
    if (still) {
      onComplete?.call();
      return;
    }
    _plays.add(_Play(driven, onComplete));
    if (!_ticker.isActive) {
      _restartClock();
      unawaited(_ticker.start());
    }
  }

  /// A ticker counts from zero each time it starts.
  void _restartClock() => _now = Duration.zero;

  void _advance(Duration elapsed) {
    final done = <_Play>[];
    setState(() {
      _now = elapsed;
      for (final play in _plays) {
        for (final one in play.driven) {
          final since = elapsed - one.startedAt;
          if (one.ended || since < one.track.delay) continue;
          final property = one.track.property;
          one.start ??= _valueOf(property);
          // Within one composition the later definition takes over as it
          // starts; across sources the last started does.
          final held = _current[property];
          if (held == null || !one.begun || identical(held, one)) {
            _current[property] = one;
          }
          one
            ..begun = true
            ..value = one.track.valueAt(since, one.start);
          final end = one.track.end;
          if (end != null && since >= end) one.ended = true;
        }
        if (play.driven.every((one) => one.ended)) done.add(play);
      }
      _plays.removeWhere(done.contains);
    });
    if (_plays.isEmpty) {
      _ticker.stop();
      _restartClock();
    }
    for (final play in done) {
      play.onComplete?.call();
    }
  }

  double? _number(String property) {
    if (_declares(property)) return null;
    final value = _current[property]?.value;
    return value is num ? value.toDouble() : null;
  }

  /// [child] with what listens to it: the scroll others may follow, and the
  /// gesture that drives this widget.
  Widget _heard(Widget child) {
    var result = child;
    if (widget.id != null && widget.service != null) {
      result = NotificationListener<ScrollMetricsNotification>(
        onNotification: (it) => _reportScroll(it.metrics, it.depth),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (it) => _reportScroll(it.metrics, it.depth),
          child: result,
        ),
      );
    }
    final gesture = _gesture;
    if (gesture == null) return result;
    final raw = widget.definition['animation'] as Map;
    return GestureDriver(
      gesture: gesture,
      progress: _progress,
      duration: animatedDuration(raw['duration'], widget.context,
          const Duration(milliseconds: 300)),
      curve: readCurve(widget.context.resolve<Object?>(raw['curve'])),
      onProgress: _onGesture,
      onDone: _onGestureDone,
      child: result,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_current.isEmpty) {
      return KeyedSubtree(key: _childKey, child: _heard(widget.child));
    }
    final replaced = <String, dynamic>{
      for (final entry in _current.entries)
        if (_declares(entry.key)) entry.key: _written(entry.value.value),
    };
    Widget result = KeyedSubtree(
      key: _childKey,
      child: _heard(replaced.isEmpty ? widget.child : widget.rebuild(replaced)),
    );
    final width = _number('width');
    final height = _number('height');
    if (width != null || height != null) {
      result = SizedBox(width: width, height: height, child: result);
    }
    // Inside what moves the widget: it takes touches only within its bounds.
    final opacity = _number('opacity');
    if (opacity != null) {
      result = Opacity(opacity: opacity.clamp(0.0, 1.0), child: result);
    }
    final slide = Offset(_number(slideX) ?? 0, _number(slideY) ?? 0);
    if (_current.containsKey(slideX) || _current.containsKey(slideY)) {
      result = FractionalTranslation(translation: slide, child: result);
    }
    final scale = _number('scale');
    if (scale != null) result = Transform.scale(scale: scale, child: result);
    final rotation = _number('rotation');
    if (rotation != null) {
      result = Transform.rotate(angle: rotation, child: result);
    }
    final x = _number('translateX');
    final y = _number('translateY');
    if (x != null || y != null) {
      result = Transform.translate(offset: Offset(x ?? 0, y ?? 0), child: result);
    }
    return Moved(child: result);
  }

  /// A value the way a document writes it.
  static Object? _written(Object? value) =>
      value is Color ? DslColor.write(value) : value;
}
