import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../chart_plot.dart';
import 'plot_axis.dart';
import 'plot_measure.dart';

/// Layout and drawing pieces every plotting widget shares (spec §10.2.2).

/// The `padding` a document gave: sides it fixed, or `auto`.
class PlotPaddingSpec {
  const PlotPaddingSpec({this.top, this.right, this.bottom, this.left, this.auto = false});

  final double? top;
  final double? right;
  final double? bottom;
  final double? left;
  final bool auto;

  static const autoAll = PlotPaddingSpec(auto: true);

  /// Null when the document did not set `padding`.
  static PlotPaddingSpec? parse(Object? raw) {
    if (raw == 'auto') return autoAll;
    final n = plotNum(raw);
    if (n != null) {
      final v = math.max(0.0, n);
      return PlotPaddingSpec(top: v, right: v, bottom: v, left: v);
    }
    if (raw is Map) {
      double? side(String k) {
        final s = plotNum(raw[k]);
        return s == null ? null : math.max(0.0, s);
      }

      return PlotPaddingSpec(
        top: side('top'),
        right: side('right'),
        bottom: side('bottom'),
        left: side('left'),
        auto: true,
      );
    }
    return null;
  }

  /// Insets: sides the document set, `auto` sides from [needed], the rest
  /// from [fallback].
  EdgeInsets resolve(EdgeInsets needed, EdgeInsets fallback) {
    double pick(double? fixed, double need, double fb) =>
        fixed ?? (auto ? need : fb);
    return EdgeInsets.fromLTRB(
      pick(left, needed.left, fallback.left),
      pick(top, needed.top, fallback.top),
      pick(right, needed.right, fallback.right),
      pick(bottom, needed.bottom, fallback.bottom),
    );
  }
}

/// Padding never takes more than half of either dimension (§10.2.2 Small
/// plots).
EdgeInsets plotClampInsets(EdgeInsets insets, Size size) {
  var e = insets;
  final h = e.left + e.right;
  if (h > size.width / 2 && h > 0) {
    final k = (size.width / 2) / h;
    e = EdgeInsets.fromLTRB(e.left * k, e.top, e.right * k, e.bottom);
  }
  final v = e.top + e.bottom;
  if (v > size.height / 2 && v > 0) {
    final k = (size.height / 2) / v;
    e = EdgeInsets.fromLTRB(e.left, e.top * k, e.right, e.bottom * k);
  }
  return e;
}

/// The legacy uniform padding of `chart` and `graph`: 40 with labels, 20
/// without, never more than a quarter of the shorter side, at least 4.
double plotLegacyPadding(Size size, bool showLabels) {
  final wanted = showLabels ? 40.0 : 20.0;
  final affordable = math.min(size.width, size.height) / 4;
  return math.max(4.0, math.min(wanted, affordable));
}

/// The panel around a `chart` (§10.2.2 `frame`).
class PlotFrame {
  const PlotFrame({this.border = true, this.background, this.noBackground = false, this.padding = 16});

  final bool border;
  final Object? background;
  final bool noBackground;
  final double padding;

  static const standard = PlotFrame();
  static const bare = PlotFrame(border: false, noBackground: true, padding: 0);

  factory PlotFrame.fromRaw(Object? raw) {
    if (raw == false) return bare;
    if (raw is! Map) return standard;
    final bg = raw['background'];
    final pad = plotNum(raw['padding']);
    return PlotFrame(
      border: raw['border'] != false,
      background: bg == 'none' ? null : bg,
      noBackground: bg == 'none',
      padding: pad != null && pad >= 0 ? pad : 16,
    );
  }
}

/// Axis label text (§10.2.2 `axisLabel`).
class PlotTextSpec {
  const PlotTextSpec({this.size, this.color});

  final double? size;
  final Object? color;

  factory PlotTextSpec.fromRaw(Object? raw) {
    if (raw is! Map) return const PlotTextSpec();
    final s = plotNum(raw['size']);
    return PlotTextSpec(size: s != null && s > 0 ? s : null, color: raw['color']);
  }
}

/// A label style resolved for painting.
class PlotLabelStyle {
  const PlotLabelStyle({
    required this.color,
    required this.fontSize,
  });

  final Color color;
  final double fontSize;

  TextStyle get text => TextStyle(color: color, fontSize: fontSize);

  TextPainter layout(String text, {FontWeight? weight, Color? color}) =>
      TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color ?? this.color,
            fontSize: fontSize,
            fontWeight: weight,
          ),
        ),
        textDirection: ui.TextDirection.ltr,
        maxLines: 1,
      )..layout();

  Size measure(String text) => layout(text).size;
}

/// Indices of labels to draw at [centres] with [widths]: `all`, `none`,
/// every n-th, or `auto` — skipping any that would overlap the one before.
List<int> plotVisibleLabels(List<double> centres, List<double> widths,
    PlotLabelMode mode, int? every,
    {double gap = 4}) {
  if (mode == PlotLabelMode.none) return const [];
  final n = math.min(centres.length, widths.length);
  final step = every ?? 1;
  final candidates = [for (var i = 0; i < n; i += step) i];
  if (mode == PlotLabelMode.all) return candidates;
  final out = <int>[];
  var rightEdge = double.negativeInfinity;
  for (final i in candidates) {
    final left = centres[i] - widths[i] / 2;
    if (left >= rightEdge + gap) {
      out.add(i);
      rightEdge = centres[i] + widths[i] / 2;
    }
  }
  return out;
}

/// Draws horizontal grid lines at [ys] and vertical ones at [xs].
void plotPaintGrid(Canvas canvas, Rect plot, Iterable<double> ys,
    Iterable<double> xs, Color color) {
  final paint = Paint()
    ..color = color
    ..strokeWidth = 1;
  for (final y in ys) {
    if (y < plot.top - 0.5 || y > plot.bottom + 0.5) continue;
    canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), paint);
  }
  for (final x in xs) {
    if (x < plot.left - 0.5 || x > plot.right + 0.5) continue;
    canvas.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), paint);
  }
}

/// Value labels beside a vertical axis; [right] puts them right of the plot.
void plotPaintYLabels(Canvas canvas, Rect plot, List<double> ticks,
    double Function(double) toY, String Function(double) text,
    PlotLabelStyle style,
    {bool right = false}) {
  for (final t in ticks) {
    final y = toY(t);
    if (!y.isFinite) continue;
    final p = style.layout(text(t));
    var top = y - p.height / 2;
    top = top.clamp(plot.top - p.height / 2, plot.bottom - p.height / 2);
    final x = right ? plot.right + 4 : plot.left - p.width - 4;
    p.paint(canvas, Offset(x, top));
  }
}

/// Labels under the plot at [xs], thinned by [mode].
void plotPaintXLabels(Canvas canvas, Rect plot, Size size, List<double> xs,
    List<String> texts, PlotLabelStyle style, PlotLabelMode mode, int? every) {
  final painters = [for (final t in texts) style.layout(t)];
  final widths = [for (final p in painters) p.width];
  final keep = plotVisibleLabels(xs, widths, mode, every);
  for (final i in keep) {
    final p = painters[i];
    if (texts[i].isEmpty) continue;
    var left = xs[i] - p.width / 2;
    left = left.clamp(0.0, math.max(0.0, size.width - p.width));
    final top = plot.bottom + 3;
    if (top + p.height > size.height + 0.5) continue;
    p.paint(canvas, Offset(left, top));
  }
}

/// Vertical reference line with an optional label at its top.
void plotPaintVerticalLine(Canvas canvas, Rect plot, double x, Color color,
    String? label, PlotLabelStyle style,
    {bool dashed = true}) {
  if (x < plot.left - 0.5 || x > plot.right + 0.5) return;
  final paint = Paint()
    ..color = color
    ..strokeWidth = 1.2;
  if (dashed) {
    for (var y = plot.top; y < plot.bottom; y += 7) {
      canvas.drawLine(
          Offset(x, y), Offset(x, math.min(y + 4, plot.bottom)), paint);
    }
  } else {
    canvas.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), paint);
  }
  if (label != null && label.isNotEmpty) {
    final p = style.layout(label, color: color, weight: FontWeight.w600);
    p.paint(canvas, Offset(x + 3, plot.top + 1));
  }
}

/// Small marks on the plot edge where a value was clipped (§10.2.6).
void plotPaintClipMarks(Canvas canvas, Rect plot, Iterable<({double x, bool top})> marks, Color color) {
  final paint = Paint()
    ..color = color
    ..style = PaintingStyle.fill;
  for (final m in marks) {
    final y = m.top ? plot.top : plot.bottom;
    final dir = m.top ? 1.0 : -1.0;
    final path = Path()
      ..moveTo(m.x - 4, y)
      ..lineTo(m.x + 4, y)
      ..lineTo(m.x, y + 5 * dir)
      ..close();
    canvas.drawPath(path, paint);
  }
}

/// Colours of the alarm convention (§10.2.4).
class PlotAlarmColors {
  const PlotAlarmColors({
    required this.neutral,
    required this.warning,
    required this.error,
    required this.normalBand,
  });

  final Color neutral;
  final Color warning;
  final Color error;
  final Color normalBand;

  Color of(AlarmLevel level, [Color? normal]) => switch (level) {
        AlarmLevel.high || AlarmLevel.low => warning,
        AlarmLevel.highHigh || AlarmLevel.lowLow => error,
        AlarmLevel.normal => normal ?? neutral,
      };
}

/// Reference lines and band a measure adds: its limits and normal band.
ChartReferences plotMeasureReferences(
    PlotMeasure m, PlotAlarmColors colors, ChartReferences existing) {
  final lines = [...existing.lines];
  final bands = [...existing.bands];
  if (m.hasNormal) {
    bands.insert(
        0,
        ChartReferenceBand(
            from: math.min(m.normalFrom!, m.normalTo!),
            to: math.max(m.normalFrom!, m.normalTo!),
            color: colors.normalBand));
  }
  void add(double? v, Color c) {
    if (v == null) return;
    if (lines.any((l) => l.value == v)) return;
    lines.add(ChartReferenceLine(value: v, color: c, dashed: true));
  }

  add(m.limits.high, colors.warning);
  add(m.limits.low, colors.warning);
  add(m.limits.highHigh, colors.error);
  add(m.limits.lowLow, colors.error);
  if (lines.isEmpty && bands.isEmpty) return ChartReferences.none;
  return ChartReferences(lines: lines, bands: bands);
}
