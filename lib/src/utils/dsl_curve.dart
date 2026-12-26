import 'package:flutter/material.dart';

/// The easing a `curve` slot names (MCP UI DSL 16 §16.6): one of the twelve
/// `AnimationCurve` names, an older name documents still carry, or a cubic
/// Bezier object. [fallback] stands for an absent or unknown one.
///
/// [raw] is the resolved value.
Curve readCurve(Object? raw, {Curve fallback = Curves.easeInOut}) {
  if (raw is Map) return _cubic(raw) ?? fallback;
  return switch (raw) {
    'linear' => Curves.linear,
    'easeIn' => Curves.easeIn,
    'easeOut' => Curves.easeOut,
    'easeInOut' => Curves.easeInOut,
    'standard' => Easing.standard,
    'standardAccelerate' => Easing.standardAccelerate,
    'standardDecelerate' => Easing.standardDecelerate,
    'emphasized' => Curves.easeInOutCubicEmphasized,
    'emphasizedAccelerate' => Easing.emphasizedAccelerate,
    'emphasizedDecelerate' => Easing.emphasizedDecelerate,
    'bounceIn' => Curves.bounceIn,
    'bounceOut' => Curves.bounceOut,
    // Names from before the enum was closed.
    'bounceInOut' => Curves.bounceInOut,
    'elasticIn' => Curves.elasticIn,
    'elasticOut' => Curves.elasticOut,
    'elasticInOut' => Curves.elasticInOut,
    'decelerate' => Curves.decelerate,
    'fastOutSlowIn' => Curves.fastOutSlowIn,
    _ => fallback,
  };
}

/// `{type: "cubic", p1x, p1y, p2x, p2y}`; null where a point is missing or
/// an x lies outside 0–1, which is no easing curve.
Curve? _cubic(Map<dynamic, dynamic> raw) {
  final points = [
    for (final name in const ['p1x', 'p1y', 'p2x', 'p2y']) raw[name],
  ];
  if (points.any((point) => point is! num)) return null;
  final [p1x, p1y, p2x, p2y] = [
    for (final point in points) (point as num).toDouble(),
  ];
  if (p1x < 0 || p1x > 1 || p2x < 0 || p2x > 1) return null;
  return Cubic(p1x, p1y, p2x, p2y);
}
