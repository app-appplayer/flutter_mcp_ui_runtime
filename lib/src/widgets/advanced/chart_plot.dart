import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Value-axis, join, marker and reference rules shared by `chart` and
/// `graph` (spec §10.2.1). Both widgets read the same settings from their own
/// property layout and draw through these helpers, so one rule has one
/// implementation.

/// How the points of a series are joined.
enum ChartCurve {
  linear,
  monotone,
  step;

  static ChartCurve? parse(Object? raw) => switch (raw) {
        'linear' => ChartCurve.linear,
        'monotone' => ChartCurve.monotone,
        'step' => ChartCurve.step,
        _ => null,
      };
}

/// Which point markers a series draws.
enum ChartPoints {
  all,
  none,
  last;

  static ChartPoints? parse(Object? raw) => switch (raw) {
        'all' => ChartPoints.all,
        'none' => ChartPoints.none,
        'last' => ChartPoints.last,
        _ => null,
      };
}

double? _num(Object? raw) {
  if (raw is num) return raw.toDouble();
  if (raw is String) return double.tryParse(raw);
  return null;
}

/// The value axis a document asked for: fixed ends, a minimum span for the
/// automatic ends, and a label unit.
class ChartValueAxis {
  const ChartValueAxis({this.min, this.max, this.minSpan, this.unit});

  final double? min;
  final double? max;
  final double? minSpan;
  final String? unit;

  static const none = ChartValueAxis();

  /// Reads `{ min, max, minSpan, unit }`. Anything that is not a map is the
  /// automatic axis.
  factory ChartValueAxis.fromMap(Object? raw) {
    if (raw is! Map) return none;
    final unit = raw['unit'];
    final span = _num(raw['minSpan']);
    return ChartValueAxis(
      min: _num(raw['min']),
      max: _num(raw['max']),
      minSpan: span != null && span > 0 ? span : null,
      unit: unit is String && unit.isNotEmpty ? unit : null,
    );
  }

  /// The drawn range for data spanning [dataMin]..[dataMax].
  ///
  /// Automatic ends come from the data (with [includeZero] for bars). A range
  /// narrower than [minSpan] is widened around its centre, without moving an
  /// end the document fixed. A flat series gets one unit either side so it
  /// sits in the middle. `max` not greater than `min` is ignored.
  ({double lo, double hi}) resolve(double dataMin, double dataMax,
      {bool includeZero = false}) {
    var fixedMin = min;
    var fixedMax = max;
    if (fixedMin != null && fixedMax != null && fixedMax <= fixedMin) {
      fixedMin = null;
      fixedMax = null;
    }

    var lo = dataMin;
    var hi = dataMax;
    if (includeZero) {
      lo = math.min(lo, 0);
      hi = math.max(hi, 0);
    }

    final span = minSpan;
    if (span != null && hi - lo < span) {
      if (fixedMin != null) {
        hi = fixedMin + span;
      } else if (fixedMax != null) {
        lo = fixedMax - span;
      } else if (includeZero && lo == 0) {
        hi = span;
      } else {
        final centre = (lo + hi) / 2;
        lo = centre - span / 2;
        hi = centre + span / 2;
      }
    }

    if (fixedMin != null) lo = fixedMin;
    if (fixedMax != null) hi = fixedMax;

    if (hi <= lo) {
      if (fixedMin != null && fixedMax == null) {
        hi = lo + 1;
      } else if (fixedMax != null && fixedMin == null) {
        lo = hi - 1;
      } else {
        lo -= 1;
        hi += 1;
      }
    }
    return (lo: lo, hi: hi);
  }

  /// Label text for an axis value, with the unit when one is set.
  String label(num value) {
    final text = chartNumber(value);
    return unit == null ? text : '$text $unit';
  }
}

/// How a number is written on a chart: integers as integers, a fraction with
/// one decimal place.
String chartNumber(num value) =>
    value == value.roundToDouble()
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(1);

/// A horizontal line at a fixed value.
class ChartReferenceLine {
  const ChartReferenceLine(
      {required this.value, this.label, this.color, this.dashed = true});

  final double value;
  final String? label;
  final Color? color;
  final bool dashed;
}

/// A shaded value range.
class ChartReferenceBand {
  const ChartReferenceBand(
      {required this.from, required this.to, this.label, this.color});

  final double from;
  final double to;
  final String? label;
  final Color? color;
}

/// The reference lines and bands of one chart.
class ChartReferences {
  const ChartReferences({this.lines = const [], this.bands = const []});

  final List<ChartReferenceLine> lines;
  final List<ChartReferenceBand> bands;

  static const none = ChartReferences();

  bool get isEmpty => lines.isEmpty && bands.isEmpty;

  /// Reads `referenceLines` / `referenceBands`. An entry without its required
  /// numbers is skipped; [color] turns a colour value into a [Color].
  factory ChartReferences.fromRaw(
    Object? rawLines,
    Object? rawBands,
    Color? Function(Object? raw) color,
  ) {
    final lines = <ChartReferenceLine>[];
    if (rawLines is List) {
      for (final entry in rawLines) {
        if (entry is! Map) continue;
        final value = _num(entry['value']);
        if (value == null) continue;
        final label = entry['label'];
        lines.add(ChartReferenceLine(
          value: value,
          label: label is String && label.isNotEmpty ? label : null,
          color: color(entry['color']),
          dashed: entry['dashed'] != false,
        ));
      }
    }
    final bands = <ChartReferenceBand>[];
    if (rawBands is List) {
      for (final entry in rawBands) {
        if (entry is! Map) continue;
        final from = _num(entry['from']);
        final to = _num(entry['to']);
        if (from == null || to == null) continue;
        final label = entry['label'];
        bands.add(ChartReferenceBand(
          from: math.min(from, to),
          to: math.max(from, to),
          label: label is String && label.isNotEmpty ? label : null,
          color: color(entry['color']),
        ));
      }
    }
    if (lines.isEmpty && bands.isEmpty) return none;
    return ChartReferences(lines: lines, bands: bands);
  }
}

/// Maps values onto a plot rectangle for one value range.
class ChartScale {
  const ChartScale(this.plot, this.lo, this.hi, {this.log = false});

  final Rect plot;
  final double lo;
  final double hi;

  /// Base-10 logarithmic value axis; values at or below zero map to NaN.
  final bool log;

  double y(double value) {
    if (log) {
      if (value <= 0) return double.nan;
      final a = math.log(lo) / math.ln10;
      final b = math.log(hi) / math.ln10;
      return plot.bottom -
          ((math.log(value) / math.ln10) - a) / (b - a) * plot.height;
    }
    return plot.bottom - (value - lo) / (hi - lo) * plot.height;
  }

  /// X of point [index] out of [count], spread across the plot width; a
  /// single point sits in the middle.
  double x(int index, int count) => count > 1
      ? plot.left + plot.width * index / (count - 1)
      : plot.left + plot.width / 2;
}

/// The path through [points] for [curve]. Points must be in x order.
Path chartLinePath(List<Offset> points, ChartCurve curve) {
  final path = Path();
  if (points.isEmpty) return path;
  path.moveTo(points.first.dx, points.first.dy);
  _appendJoin(path, points, curve);
  return path;
}

/// The area between [points] and [baseY], joined the same way as the line.
Path chartFillPath(List<Offset> points, ChartCurve curve, double baseY) {
  final path = Path();
  if (points.isEmpty) return path;
  path.moveTo(points.first.dx, baseY);
  path.lineTo(points.first.dx, points.first.dy);
  _appendJoin(path, points, curve);
  path.lineTo(points.last.dx, baseY);
  path.close();
  return path;
}

void _appendJoin(Path path, List<Offset> p, ChartCurve curve) {
  switch (curve) {
    case ChartCurve.linear:
      for (var i = 1; i < p.length; i++) {
        path.lineTo(p[i].dx, p[i].dy);
      }
    case ChartCurve.step:
      for (var i = 1; i < p.length; i++) {
        path.lineTo(p[i].dx, p[i - 1].dy);
        path.lineTo(p[i].dx, p[i].dy);
      }
    case ChartCurve.monotone:
      _appendMonotone(path, p);
  }
}

/// Monotone cubic interpolation (Fritsch–Carlson): the curve passes through
/// every point and stays between each pair of neighbours, so it draws no peak
/// or dip the data does not have.
void _appendMonotone(Path path, List<Offset> p) {
  final n = p.length;
  if (n < 3) {
    for (var i = 1; i < n; i++) {
      path.lineTo(p[i].dx, p[i].dy);
    }
    return;
  }
  final slopes = List<double>.filled(n - 1, 0);
  for (var i = 0; i < n - 1; i++) {
    final dx = p[i + 1].dx - p[i].dx;
    slopes[i] = dx == 0 ? 0 : (p[i + 1].dy - p[i].dy) / dx;
  }
  final tangents = List<double>.filled(n, 0);
  tangents[0] = slopes[0];
  tangents[n - 1] = slopes[n - 2];
  for (var i = 1; i < n - 1; i++) {
    final a = slopes[i - 1];
    final b = slopes[i];
    tangents[i] = (a * b <= 0) ? 0 : (a + b) / 2;
  }
  for (var i = 0; i < n - 1; i++) {
    final s = slopes[i];
    if (s == 0) {
      tangents[i] = 0;
      tangents[i + 1] = 0;
      continue;
    }
    final a = tangents[i] / s;
    final b = tangents[i + 1] / s;
    final h = a * a + b * b;
    if (h > 9) {
      final t = 3 / math.sqrt(h);
      tangents[i] = t * a * s;
      tangents[i + 1] = t * b * s;
    }
  }
  for (var i = 0; i < n - 1; i++) {
    final dx = (p[i + 1].dx - p[i].dx) / 3;
    path.cubicTo(
      p[i].dx + dx,
      p[i].dy + tangents[i] * dx,
      p[i + 1].dx - dx,
      p[i + 1].dy - tangents[i + 1] * dx,
      p[i + 1].dx,
      p[i + 1].dy,
    );
  }
}

/// Draws the markers [points] selects with [radius]. A radius of zero or
/// less draws none.
void chartDrawPoints(Canvas canvas, List<Offset> offsets, ChartPoints points,
    double radius, Paint paint) {
  if (radius <= 0 || offsets.isEmpty) return;
  switch (points) {
    case ChartPoints.none:
      return;
    case ChartPoints.last:
      canvas.drawCircle(offsets.last, radius, paint);
    case ChartPoints.all:
      for (final o in offsets) {
        canvas.drawCircle(o, radius, paint);
      }
  }
}

/// Bands, drawn behind the data. The part of a band outside the range is
/// not drawn.
void chartPaintBands(Canvas canvas, ChartScale scale, ChartReferences refs,
    Color defaultColor, Color labelColor) {
  for (final band in refs.bands) {
    final from = math.max(band.from, scale.lo);
    final to = math.min(band.to, scale.hi);
    if (to <= from) continue;
    final rect = Rect.fromLTRB(
        scale.plot.left, scale.y(to), scale.plot.right, scale.y(from));
    canvas.drawRect(
      rect,
      Paint()
        ..color = band.color ?? defaultColor.withValues(alpha: 0.12)
        ..style = PaintingStyle.fill,
    );
    final label = band.label;
    if (label != null) {
      _paintLabel(canvas, label, labelColor,
          Offset(scale.plot.right - 4, rect.top + 2), above: false);
    }
  }
}

/// Lines, drawn above the data. A line outside the range is not drawn.
void chartPaintLines(Canvas canvas, ChartScale scale, ChartReferences refs,
    Color defaultColor, Color labelColor) {
  for (final line in refs.lines) {
    if (line.value < scale.lo || line.value > scale.hi) continue;
    final y = scale.y(line.value);
    final color = line.color ?? defaultColor;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    if (line.dashed) {
      const dash = 6.0;
      const gap = 4.0;
      for (var x = scale.plot.left; x < scale.plot.right; x += dash + gap) {
        canvas.drawLine(Offset(x, y),
            Offset(math.min(x + dash, scale.plot.right), y), paint);
      }
    } else {
      canvas.drawLine(
          Offset(scale.plot.left, y), Offset(scale.plot.right, y), paint);
    }
    final label = line.label;
    if (label != null) {
      _paintLabel(canvas, label, color, Offset(scale.plot.right - 4, y - 2),
          above: true);
    }
  }
}

/// Right-aligned label ending at [anchor]; [above] puts it over the anchor.
void _paintLabel(Canvas canvas, String text, Color color, Offset anchor,
    {required bool above}) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w600),
    ),
    textDirection: ui.TextDirection.ltr,
  )..layout();
  painter.paint(
    canvas,
    Offset(anchor.dx - painter.width,
        above ? anchor.dy - painter.height : anchor.dy),
  );
}
