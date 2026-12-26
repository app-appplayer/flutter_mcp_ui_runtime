import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../utils/dsl_curve.dart';
import 'edge_back_swipe.dart';

/// How one page gives way to the next (MCP UI DSL 16 §16.3).
class RouteTransition {
  const RouteTransition({
    required this.style,
    required this.duration,
    this.curve = Curves.easeInOutCubicEmphasized,
    this.vertical = false,
    this.reverse = false,
  });

  /// `slide`, `fade`, `scale`, `cube`, `sharedAxis`, `fadeThrough` or `none`.
  final String style;
  final Duration duration;
  final Curve curve;
  final bool vertical;

  /// Runs in the direction of going back.
  final bool reverse;

  /// The transition [raw] declares, its bindings resolved; null for none.
  static RouteTransition? read(Object? raw) {
    if (raw is! Map) return null;
    final style = switch (raw['style']) {
      'slide' => 'slide',
      'scale' => 'scale',
      'cube' => 'cube',
      'sharedAxis' || 'slideFade' => 'sharedAxis',
      'fadeThrough' => 'fadeThrough',
      'none' => 'none',
      // §16.11: other names a document may carry fall back to a fade.
      'fade' || 'rotation' || 'custom' => 'fade',
      _ => null,
    };
    if (style == null) return null;
    final declared = raw['duration'];
    final millis = declared is Map ? declared['value'] : declared;
    return RouteTransition(
      style: style,
      duration: style == 'none'
          ? Duration.zero
          : millis is num && millis >= 0
              ? Duration(milliseconds: millis.round())
              // M3 motion: `medium2` for a fade, `medium4` for one that moves.
              : Duration(milliseconds: style.startsWith('fade') ? 300 : 400),
      curve: readCurve(raw['curve'],
          fallback: Curves.easeInOutCubicEmphasized),
      vertical: raw['axis'] == 'vertical',
      reverse: raw['reverse'] == true,
    );
  }

  /// The transition a `{page, transition}` route value declares.
  static RouteTransition? ofRoute(Object? value) =>
      value is Map && value['type'] == null ? read(value['transition']) : null;

  /// [amount] along the axis of travel. Forward is the way the text runs,
  /// so a horizontal transition is mirrored in a right-to-left place.
  Offset _along(double amount, BuildContext context) {
    final signed = reverse ? -amount : amount;
    return vertical ? Offset(0, signed) : Offset(signed * _forward(context), 0);
  }

  static double _forward(BuildContext context) =>
      Directionality.maybeOf(context) == TextDirection.rtl ? -1 : 1;

  /// The page coming in, at [t] from 0 (away) to 1 (in place).
  Widget incoming(BuildContext context, double t, Widget child) {
    final away = 1 - t;
    return switch (style) {
      'slide' => FractionalTranslation(translation: _along(away, context), child: child),
      'fade' => Opacity(opacity: t, child: child),
      'scale' => Opacity(
          opacity: t,
          child: Transform.scale(scale: 0.8 + 0.2 * t, child: child),
        ),
      'cube' => _face(away, child, context),
      'sharedAxis' => Transform.translate(
          offset: _along(30 * away, context),
          child: Opacity(opacity: _after(t), child: child),
        ),
      'fadeThrough' => Opacity(
          opacity: _after(t),
          child: Transform.scale(scale: 0.92 + 0.08 * _after(t), child: child),
        ),
      _ => child,
    };
  }

  /// The page being covered, at [t] from 0 (in place) to 1 (gone).
  Widget outgoing(BuildContext context, double t, Widget child) =>
      switch (style) {
        'scale' => Transform.scale(scale: 1 + 0.1 * t, child: child),
        'cube' => _face(-t, child, context),
        'sharedAxis' => Transform.translate(
            offset: _along(-30 * t, context),
            child: Opacity(opacity: _before(t), child: child),
          ),
        'fadeThrough' => Opacity(opacity: _before(t), child: child),
        _ => child,
      };

  /// The first page is out over the first three tenths; the next comes in
  /// over the rest, so nothing shows in between.
  static double _before(double t) => (1 - t / 0.3).clamp(0.0, 1.0);
  static double _after(double t) => ((t - 0.3) / 0.7).clamp(0.0, 1.0);

  /// A side of a cube, [turn] quarters away from the front.
  Widget _face(double turn, Widget child, BuildContext context) {
    final signed = (reverse ? -turn : turn) * (vertical ? 1 : _forward(context));
    final perspective = Matrix4.identity()..setEntry(3, 2, 0.001);
    final angle = signed * math.pi / 2;
    if (vertical) {
      perspective.rotateX(angle);
    } else {
      perspective.rotateY(-angle);
    }
    return FractionalTranslation(
      translation: vertical ? Offset(0, signed) : Offset(signed, 0),
      child: Transform(
        alignment: vertical
            ? (signed > 0 ? Alignment.topCenter : Alignment.bottomCenter)
            : (signed > 0 ? Alignment.centerLeft : Alignment.centerRight),
        transform: perspective,
        child: child,
      ),
    );
  }
}

/// A page that comes in by a declared [RouteTransition].
class TransitionPageRoute<T> extends PageRoute<T> {
  TransitionPageRoute({
    super.settings,
    required this.builder,
    required this.transition,
  });

  final WidgetBuilder builder;
  final RouteTransition transition;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => transition.duration;

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
          Animation<double> secondaryAnimation) =>
      builder(context);

  /// Drawn by the page this one covers.
  @override
  DelegatedTransitionBuilder get delegatedTransition => _cover;

  Widget? _cover(BuildContext context, Animation<double> animation,
          Animation<double> secondaryAnimation, bool allowSnapshotting,
          Widget? child) =>
      child == null
          ? null
          : _drawn(secondaryAnimation, transition.outgoing, child);

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
          Animation<double> secondaryAnimation, Widget child) =>
      _drawn(
        animation,
        transition.incoming,
        Theme.of(context).platform == TargetPlatform.iOS
            ? EdgeBackSwipe(route: this, controller: controller!, child: child)
            : child,
      );

  Widget _drawn(
    Animation<double> animation,
    Widget Function(BuildContext, double, Widget) draw,
    Widget child,
  ) =>
      AnimatedBuilder(
        animation: animation,
        child: child,
        builder: (context, child) =>
            draw(
            context,
            // Under a finger the page goes with it.
            navigator?.userGestureInProgress ?? false
                ? animation.value
                : transition.curve.transform(animation.value),
            child!),
      );
}
