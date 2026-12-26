import 'dart:ui' show Color, lerpDouble;

import 'package:flutter/animation.dart' show Curve;

import '../renderer/render_context.dart';
import '../utils/color_parser.dart';
import '../utils/dsl_curve.dart';
import 'physics_motion.dart';

/// One property driven from one value to another (MCP UI DSL 16 §16.2).
class AnimationTrack {
  const AnimationTrack({
    required this.property,
    required this.to,
    this.from,
    this.duration = const Duration(milliseconds: 300),
    required this.curve,
    this.delay = Duration.zero,
    this.runs = 1,
    this.pingPong = false,
  });

  final String property;

  /// Null starts from the value on screen.
  final Object? from;
  final Object? to;
  final Duration duration;
  final Curve curve;
  final Duration delay;

  /// How many times it runs; null is without end.
  final int? runs;

  /// Every second run goes back from [to] to [from].
  final bool pingPong;

  /// When the last run ends, counted from the start; null is never.
  Duration? get end => runs == null ? null : delay + duration * runs!;

  AnimationTrack delayedBy(Duration more) => AnimationTrack(
        property: property,
        from: from,
        to: to,
        duration: duration,
        curve: curve,
        delay: delay + more,
        runs: runs,
        pingPong: pingPong,
      );

  /// The value [elapsed] after the start, going from [start].
  Object? valueAt(Duration elapsed, Object? start) {
    final since = elapsed - delay;
    final length = duration.inMicroseconds;
    var run = length == 0 ? (runs ?? 1) : since.inMicroseconds ~/ length;
    var progress =
        length == 0 ? 0.0 : (since.inMicroseconds % length) / length;
    if (runs != null && run >= runs!) {
      run = runs! - 1;
      progress = 1;
    }
    final eased = curve.transform(progress.clamp(0.0, 1.0));
    return interpolate(
        start, to, pingPong && run.isOdd ? 1 - eased : eased);
  }

  /// A value between [a] and [b]. Numbers and colours have one; anything
  /// else changes at the end.
  static Object? interpolate(Object? a, Object? b, double t) {
    if (a is num && b is num) {
      return lerpDouble(a.toDouble(), b.toDouble(), t);
    }
    if (a is Color && b is Color) return Color.lerp(a, b, t);
    return t < 1 ? (a ?? b) : b;
  }
}

/// The tracks of an `animation` action, or of the `animation` a widget
/// declares: one property, a ready-made animation by name, or a composition
/// (16 §16.2, §16.10; 04 §4.10). Empty where it names nothing playable.
List<AnimationTrack> animationTracksOf(
  Map<String, dynamic> raw,
  RenderContext context,
) {
  final named = context.resolve<Object?>(raw['animation']);
  if (named is Map) {
    return _composed(Map<String, dynamic>.from(named), context);
  }
  if (raw['animations'] is List) return _composed(raw, context);

  if (named is String) {
    final (property, from, to) = switch (named) {
      'fadeIn' => ('opacity', 0.0, 1.0),
      'fadeOut' => ('opacity', 1.0, 0.0),
      'scaleIn' => ('scale', 0.0, 1.0),
      'scaleOut' => ('scale', 1.0, 0.0),
      'slideUp' => (slideY, 1.0, 0.0),
      'slideDown' => (slideY, -1.0, 0.0),
      'slideLeft' => (slideX, 1.0, 0.0),
      'slideRight' => (slideX, -1.0, 0.0),
      _ => ('', 0.0, 0.0),
    };
    if (property.isEmpty) return const [];
    return [_track(raw, context, property: property, from: from, to: to)];
  }

  final physics = context.resolve<Object?>(raw['physics']);
  final property = context.resolve<Object?>(raw['property']) ??
      // A fall says where it goes (16 §16.5.1).
      (physics is Map && physics['type'] == 'gravity'
          ? switch (physics['direction']) {
              'left' || 'right' => 'translateX',
              _ => 'translateY',
            }
          : null);
  if (property is! String || property.isEmpty) return const [];
  return [
    _track(raw, context,
        property: property,
        from: animatedValue(raw['from'], context),
        to: animatedValue(raw['to'], context)),
  ];
}

/// Offsets in lengths of the widget itself, which the `slide*` animations
/// drive.
const String slideX = '~slideX';
const String slideY = '~slideY';

List<AnimationTrack> _composed(
    Map<String, dynamic> raw, RenderContext context) {
  final mode = context.resolve<Object?>(raw['compose']);
  final gap = animatedDuration(raw['staggerDelay'], context, Duration.zero);
  final tracks = <AnimationTrack>[];
  var start = Duration.zero;
  final entries = (raw['animations'] as List? ?? const []).whereType<Map>();
  for (final entry in entries) {
    var end = start;
    for (final track
        in animationTracksOf(Map<String, dynamic>.from(entry), context)) {
      final placed = track.delayedBy(start);
      tracks.add(placed);
      final ends = placed.end;
      // Nothing follows an animation without end in a sequence.
      if (ends == null && mode == 'sequence') return tracks;
      if (ends != null && ends > end) end = ends;
    }
    if (mode == 'sequence') start = end;
    if (mode == 'stagger') start += gap;
  }
  return tracks;
}

AnimationTrack _track(
  Map<String, dynamic> raw,
  RenderContext context, {
  required String property,
  required Object? from,
  required Object? to,
}) {
  final repeat = context.resolve<Object?>(raw['repeat']);
  final physics = context.resolve<Object?>(raw['physics']);
  var target = to;
  var start = from;
  PhysicsMotion? motion;
  if (physics is Map) {
    final falls = physics['type'] == 'gravity';
    // A fall starts from rest where the widget stands, and [to] is how far.
    if (falls && raw['property'] == null) {
      start ??= 0;
      final back = const {'up', 'left'}.contains(physics['direction']);
      if (target is num) target = back ? -target.abs() : target.abs();
    }
    final a = start is num ? start : 0;
    motion = PhysicsMotion.of(
        physics, target is num ? (target - a).toDouble() : 0);
  }
  return AnimationTrack(
    property: property,
    from: start,
    to: target,
    duration: motion?.duration ??
        animatedDuration(raw['duration'], context, const Duration(milliseconds: 300)),
    curve:
        motion?.curve ?? readCurve(context.resolve<Object?>(raw['curve'])),
    delay: animatedDuration(raw['delay'], context, Duration.zero),
    runs: repeat == 'infinite'
        ? null
        : (repeat is num && repeat >= 1 ? repeat.floor() : 1),
    pingPong: context.resolve<Object?>(raw['reverse']) == true,
  );
}

Duration animatedDuration(Object? raw, RenderContext context, Duration fallback) {
  final value = context.resolve<Object?>(raw);
  final millis = value is Map ? value['value'] : value;
  return millis is num && millis >= 0
      ? Duration(microseconds: (millis * 1000).round())
      : fallback;
}

/// A number stays a number; a colour becomes one; the rest is as written.
Object? animatedValue(Object? raw, RenderContext context) {
  final value = context.resolve<Object?>(raw);
  return value is String ? animatedColor(value, context) ?? value : value;
}

/// [value] as a colour, where it is one.
Color? animatedColor(String value, RenderContext context) => DslColor.parse(
      value,
      slotResolver: context.themeManager.getColorValue,
    );
