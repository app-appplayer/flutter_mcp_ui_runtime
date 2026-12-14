import 'dart:async';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';

import '../../../renderer/render_context.dart';
import 'plot_axis.dart';
import 'plot_measure.dart';
import 'plot_paint.dart';

/// Runtime pieces the plotting widgets share: theme colours, readouts,
/// staleness, `onLimit` and `summaryTo` (spec §10.2.3–§10.2.7).

/// Colours used when the theme has no value for a slot.
abstract final class PlotFallbackColors {
  static const grey = Color(0xFF9E9E9E);
  static const grey300 = Color(0xFFE0E0E0);
  static const orange = Color(0xFFFF9800);
  static const red = Color(0xFFF44336);
  static const blue = Color(0xFF2196F3);
  static const black = Color(0xFF000000);
  static const black87 = Color(0xDD000000);

  /// Series colours in order when a series names none.
  static const series = [
    Color(0xFF2196F3),
    Color(0xFFF44336),
    Color(0xFF4CAF50),
    Color(0xFFFF9800),
    Color(0xFF9C27B0),
    Color(0xFF009688),
    Color(0xFFE91E63),
    Color(0xFF3F51B5),
  ];
}

/// The alarm colours of the theme (§10.2.4).
PlotAlarmColors plotAlarmColorsOf(RenderContext context) => PlotAlarmColors(
      neutral: context.themeManager
          .colorOr('onSurfaceVariant', PlotFallbackColors.grey),
      warning:
          context.themeManager.colorOr('warning', PlotFallbackColors.orange),
      error: context.themeManager.colorOr('error', PlotFallbackColors.red),
      normalBand: context.themeManager
          .colorOr('onSurface', PlotFallbackColors.black)
          .withValues(alpha: 0.06),
    );

/// The measure of a widget: its `measure` with the properties it sets
/// itself (`unit`, `min`, `max`, `decimals`, `normal`, `limits`,
/// `deadband`) taking precedence (§10.2.3).
PlotMeasure plotMeasureOf(
    Map<String, dynamic> properties, RenderContext context) {
  Object? r(String key) => context.resolve<Object?>(properties[key]);
  final base = PlotMeasure.fromMap(r('measure'));
  final unit = r('unit');
  final d = plotNum(r('decimals'));
  final db = plotNum(r('deadband'));
  return base.override(
    unit: unit is String && unit.isNotEmpty ? unit : null,
    min: plotNum(r('min')),
    max: plotNum(r('max')),
    decimals: d != null && d >= 0 ? d.round().clamp(0, 12) : null,
    normal: r('normal'),
    limits: r('limits'),
    deadband: db != null && db >= 0 ? db : null,
  );
}

/// A readout of one reading (§10.2.5): `—` for a bad or missing value, the
/// number with its unit otherwise, and `?` after an uncertain one.
String plotReadoutText(double? value, SampleQuality quality,
    PlotNumberFormat format, String? unit) {
  if (value == null || !value.isFinite || quality == SampleQuality.bad) {
    return '—';
  }
  final text = format.readout(value);
  final withUnit = unit == null ? text : '$text $unit';
  return quality == SampleQuality.uncertain ? '$withUnit ?' : withUnit;
}

/// Seconds until a reading taken at [timeMs] goes stale after [staleAfter]
/// seconds; zero or less when it already is, null when it never does.
double? plotSecondsUntilStale(
    double? timeMs, double? staleAfter, DateTime now) {
  if (timeMs == null || staleAfter == null || staleAfter <= 0) return null;
  final age = (now.millisecondsSinceEpoch - timeMs) / 1000;
  return staleAfter - age;
}

/// Runs an `onLimit` action with `event.level`, `event.previous`,
/// `event.value` (and any [extra] keys) after the current frame.
void plotFireLimit(
  RenderContext context,
  Map<String, dynamic>? action,
  AlarmLevel level,
  AlarmLevel previous,
  double value, {
  Map<String, Object?> extra = const {},
}) {
  if (action == null) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final child = context.createChildContext(variables: {
      'event': {
        'level': level.name,
        'previous': previous.name,
        'value': value,
        ...extra,
      },
    });
    context.actionHandler.execute(action, child);
  });
}

/// Writes a summary to a state path after the frame, only when it changed
/// and at most once per second (§10.2.7). Owned by a widget's State;
/// [dispose] cancels a pending write.
class PlotSummaryWriter {
  static const _equality = DeepCollectionEquality();
  static const interval = Duration(seconds: 1);

  Object? _written;
  Object? _pending;
  String? _pendingPath;
  RenderContext? _pendingContext;
  Timer? _timer;
  bool _frameScheduled = false;
  bool _disposed = false;

  /// The last value written, for tests and debugging.
  Object? get written => _written;

  void write(RenderContext context, String? path, Object value) {
    if (path == null || path.isEmpty || _disposed) return;
    _pending = value;
    _pendingPath = path;
    _pendingContext = context;
    if (_frameScheduled) return;
    _frameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _frameScheduled = false;
      _flush();
    });
  }

  void _flush() {
    if (_disposed) return;
    final value = _pending;
    final path = _pendingPath;
    final context = _pendingContext;
    if (value == null || path == null || context == null) return;
    if (_equality.equals(value, _written)) {
      _pending = null;
      return;
    }
    // Within a second of the last write the newest value waits for the
    // cool-down timer, which writes it when it ends.
    if (_timer != null) return;
    _pending = null;
    _written = value;
    context.setState(path, value);
    _timer = Timer(interval, () {
      _timer = null;
      _flush();
    });
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }
}

/// Axis label style for a plot: `axisLabel.size` (default [defaultSize])
/// scaled by the platform text scale (§10.2.2).
PlotLabelStyle plotLabelStyleOf(
    BuildContext buildContext, PlotTextSpec spec, Color color,
    {double defaultSize = 12}) {
  return PlotLabelStyle(
    color: color,
    fontSize:
        MediaQuery.textScalerOf(buildContext).scale(spec.size ?? defaultSize),
  );
}

/// Insets an automatic padding needs for value labels [yLabels] on the left
/// and an x axis with labels of [xLabelHeight], plus [edge] elsewhere.
EdgeInsets plotAutoInsets({
  required PlotLabelStyle style,
  required Iterable<String> yLabels,
  required bool xLabels,
  String? lastXLabel,
  double edge = 6,
}) {
  var left = edge;
  for (final t in yLabels) {
    left = math.max(left, style.measure(t).width + 8);
  }
  final h = style.measure('0').height;
  final bottom = xLabels ? h + 5 : edge;
  final right = lastXLabel == null
      ? edge
      : math.max(edge, style.measure(lastXLabel).width / 2 + 2);
  return EdgeInsets.fromLTRB(left, math.max(edge, h / 2 + 2), right, bottom);
}
