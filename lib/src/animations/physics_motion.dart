import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/physics.dart';

/// How a property moves under a law of motion (16 §16.5): how long it takes,
/// and where it is on the way, from 0 at the start to 1 at the end.
class PhysicsMotion {
  const PhysicsMotion._(this.duration, this.curve);

  final Duration duration;
  final Curve curve;

  /// A spring that has not settled by then stops at the end.
  static const double _longest = 10;

  /// The motion [physics] declares over [distance]; null where it names none.
  static PhysicsMotion? of(Map<Object?, Object?> physics, double distance) {
    double read(String name, double fallback) => switch (physics[name]) {
          final num value when value > 0 => value.toDouble(),
          _ => fallback,
        };
    switch (physics['type']) {
      case 'spring':
        final damping = physics['damping'];
        final spring = SpringSimulation(
          SpringDescription(
            mass: read('mass', 1),
            stiffness: read('stiffness', 100),
            damping: damping is num && damping >= 0 ? damping.toDouble() : 10,
          ),
          0,
          1,
          0,
        );
        var end = 1 / 60;
        while (end < _longest && !spring.isDone(end)) {
          end += 1 / 60;
        }
        return _over(end, spring.x);
      case 'friction':
        final friction = read('friction', 5);
        // To the last thousandth of the way.
        final end = math.min(_longest, math.log(1000) / friction);
        final reached = 1 - math.exp(-friction * end);
        return _over(end, (time) => (1 - math.exp(-friction * time)) / reached);
      case 'gravity':
        final magnitude = read('magnitude', 980);
        final end = math.sqrt(2 * distance.abs() / magnitude);
        return _over(end, (time) => end == 0 ? 1 : (time / end) * (time / end));
    }
    return null;
  }

  static PhysicsMotion _over(double seconds, double Function(double) at) =>
      PhysicsMotion._(
        Duration(microseconds: (seconds * 1000000).round()),
        _Motion((t) => at(t * seconds)),
      );
}

class _Motion extends Curve {
  const _Motion(this.at);

  final double Function(double t) at;

  @override
  double transformInternal(double t) => at(t);
}
