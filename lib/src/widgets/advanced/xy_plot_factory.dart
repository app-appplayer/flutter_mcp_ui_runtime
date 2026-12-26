import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'chart_plot.dart';
import 'plot/plot_axis.dart';
import 'plot/plot_paint.dart';
import 'plot/plot_runtime.dart';
import 'plot/plot_stats.dart';

/// Factory for `xyPlot` (spec §10.35): one quantity against another, with
/// numeric x and y axes (either may be logarithmic).
class XyPlotWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    Object? r(String key) => context.resolve<Object?>(properties[key]);

    final reference = context.themeManager
        .colorOr('onSurfaceVariant', PlotFallbackColors.grey)
        .withValues(alpha: 0.7);
    final series = <XySeries>[];
    final rawSeries = listOf(properties['series'], context) ?? const [];
    var colourIndex = 0;
    for (final raw in rawSeries) {
      if (raw is! Map) continue;
      final isReference = context.resolve<Object?>(raw['role']) == 'reference';
      final explicit = parseColor(context.resolve(raw['color']), context);
      final Color color;
      if (explicit != null) {
        color = explicit;
      } else if (isReference) {
        color = reference;
      } else {
        color = PlotFallbackColors
            .series[colourIndex % PlotFallbackColors.series.length];
      }
      if (!isReference) colourIndex++;
      final line = readBool(raw['line'], context) ?? true;
      final label = readString(raw['label'], context);
      series.add(XySeries(
        // A series the document left unnamed has no label (spec 12 §12.11).
        label: label ?? '',
        hasLabel: label != null && label.isNotEmpty,
        points: xyParsePoints(context.resolve<Object?>(raw['data'])),
        color: color,
        line: line,
        points0: ChartPoints.parse(readEnum(raw['points'], context)) ??
            (line ? ChartPoints.none : ChartPoints.all),
        pointRadius: readNumber(raw['pointRadius'], context) ?? 3,
        strokeWidth: readNumber(raw['strokeWidth'], context) ?? 2,
        curve: readEnum(raw['curve'], context) == 'step'
            ? ChartCurve.step
            : ChartCurve.linear,
        reference: isReference,
      ));
    }

    final markers = <XyMarker>[];
    final rawMarkers = r('markers');
    if (rawMarkers is List) {
      for (final m in rawMarkers) {
        if (m is! Map) continue;
        final x = plotNum(context.resolve<Object?>(m['x']));
        if (x == null) continue;
        final label = context.resolve<Object?>(m['label']);
        markers.add(XyMarker(
          x: x,
          label: label is String && label.isNotEmpty ? label : null,
          color: parseColor(context.resolve(m['color']), context),
        ));
      }
    }

    final rawLegend = r('legend');
    final legend = rawLegend is Map ? rawLegend['position'] : null;
    final cursor = readEnum(properties['cursor'], context) ?? 'single';
    final labelColor = parseColor(r('labelColor'), context) ??
        context.themeManager
            .colorOr('onSurfaceVariant', PlotFallbackColors.grey);
    final labelSpec = PlotTextSpec.fromRaw(r('axisLabel'));

    final config = XyPlotConfig(
      series: series,
      xAxis: PlotAxisSpec.fromMap(r('xAxis')),
      yAxis: PlotAxisSpec.fromMap(r('yAxis')),
      padding: PlotPaddingSpec.parse(r('padding')) ?? PlotPaddingSpec.autoAll,
      labelSpec: labelSpec,
      labelColor: labelSpec.color == null
          ? labelColor
          : (parseColor(context.resolve(labelSpec.color), context) ??
              labelColor),
      showGrid: boolOf(properties['showGrid'], context) ?? true,
      gridColor: parseColor(r('gridColor'), context) ??
          context.themeManager
              .colorOr('outlineVariant', PlotFallbackColors.grey300),
      references: ChartReferences.fromRaw(r('referenceLines'),
          r('referenceBands'), (raw) => parseColor(raw, context)),
      markers: markers,
      legend: legend == 'bottom'
          ? 'bottom'
          : legend == 'none'
              ? 'none'
              : 'top',
      cursor: cursor == 'dual' || cursor == 'none' ? cursor : 'single',
      zoom: boolOf(properties['zoom'], context) ?? true,
      width: numberOf(properties['width'], context),
      height: numberOf(properties['height'], context) ?? 240,
      summaryTo: stringOf(properties['summaryTo'], context),
      title: stringOf(properties['label'], context) ??
          stringOf(properties['title'], context),
      cursorColor:
          context.themeManager.colorOr('onSurface', PlotFallbackColors.black87),
      refColor: context.themeManager
          .colorOr('onSurfaceVariant', PlotFallbackColors.grey),
      panelColor: context.themeManager
          .colorOr('surfaceContainerHighest', PlotFallbackColors.grey300),
    );
    return applyCommonWrappers(
        XyPlotView(config: config, context: context), properties, context);
  }
}

/// Points of an xy series: `{ x, y }` objects or `[x, y]` pairs, in the
/// given order. An entry without both numbers is a break (NaN).
List<Offset> xyParsePoints(Object? raw) {
  if (raw is! List) return const [];
  final out = <Offset>[];
  for (final e in raw) {
    double? x;
    double? y;
    if (e is List && e.length >= 2) {
      x = plotNum(e[0]);
      y = plotNum(e[1]);
    } else if (e is Map) {
      x = plotNum(e['x']);
      y = plotNum(e['y']);
    }
    out.add(Offset(x ?? double.nan, y ?? double.nan));
  }
  return out;
}

/// One plotted series.
class XySeries {
  const XySeries({
    required this.label,
    required this.hasLabel,
    required this.points,
    required this.color,
    required this.line,
    required this.points0,
    required this.pointRadius,
    required this.strokeWidth,
    required this.curve,
    required this.reference,
  });

  final String label;
  final bool hasLabel;

  /// Data points as (x, y) values, not pixels.
  final List<Offset> points;
  final Color color;
  final bool line;

  /// Which markers are drawn.
  final ChartPoints points0;
  final double pointRadius;
  final double strokeWidth;
  final ChartCurve curve;
  final bool reference;
}

/// A vertical marker line.
class XyMarker {
  const XyMarker({required this.x, this.label, this.color});

  final double x;
  final String? label;
  final Color? color;
}

/// Everything an xy plot draws, resolved from the document.
class XyPlotConfig {
  const XyPlotConfig({
    required this.series,
    required this.xAxis,
    required this.yAxis,
    required this.padding,
    required this.labelSpec,
    required this.labelColor,
    required this.showGrid,
    required this.gridColor,
    required this.references,
    required this.markers,
    required this.legend,
    required this.cursor,
    required this.zoom,
    required this.width,
    required this.height,
    required this.summaryTo,
    required this.title,
    required this.cursorColor,
    required this.refColor,
    required this.panelColor,
  });

  final List<XySeries> series;
  final PlotAxisSpec xAxis;
  final PlotAxisSpec yAxis;
  final PlotPaddingSpec padding;
  final PlotTextSpec labelSpec;
  final Color labelColor;
  final bool showGrid;
  final Color gridColor;
  final ChartReferences references;
  final List<XyMarker> markers;
  final String legend;
  final String cursor;
  final bool zoom;
  final double? width;
  final double height;
  final String? summaryTo;
  final String? title;
  final Color cursorColor;
  final Color refColor;
  final Color panelColor;
}

/// A view window in fractions of the full axis range (log space on a log
/// axis): `[x0, x1]` × `[y0, y1]`, each inside 0..1.
class XyWindow {
  const XyWindow(this.x0, this.x1, this.y0, this.y1);

  final double x0;
  final double x1;
  final double y0;
  final double y1;

  static const full = XyWindow(0, 1, 0, 1);

  static (double, double) _fit(double a, double b) {
    var w = (b - a).clamp(1e-6, 1.0);
    var lo = (a + b) / 2 - w / 2;
    if (lo < 0) lo = 0;
    if (lo + w > 1) lo = 1 - w;
    return (lo, lo + w);
  }

  XyWindow fitted() {
    final x = _fit(x0, x1);
    final y = _fit(y0, y1);
    return XyWindow(x.$1, x.$2, y.$1, y.$2);
  }
}

/// The geometry of one frame: plot rectangle, axis ranges, ticks and the
/// scales between values and pixels.
class XyPlotLayout {
  XyPlotLayout._({
    required this.plot,
    required this.x,
    required this.y,
    required this.xTicks,
    required this.xStep,
    required this.yTicks,
    required this.yStep,
    required this.fullX,
    required this.fullY,
  });

  final Rect plot;
  final PlotScale1D x;
  final PlotScale1D y;
  final List<double> xTicks;
  final double? xStep;
  final List<double> yTicks;
  final double? yStep;
  final ({double lo, double hi}) fullX;
  final ({double lo, double hi}) fullY;

  static ({double lo, double hi}) _range(
      PlotAxisSpec axis, Iterable<double> values) {
    var lo = double.infinity;
    var hi = double.negativeInfinity;
    for (final v in values) {
      if (!v.isFinite) continue;
      if (axis.isLog && v <= 0) continue;
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    if (!lo.isFinite) {
      lo = axis.isLog ? 1 : 0;
      hi = axis.isLog ? 10 : 1;
    }
    return axis.resolve(lo, hi);
  }

  static ({double lo, double hi}) _window(
      ({double lo, double hi}) full, bool log, double t0, double t1) {
    final s = PlotScale1D(full.lo, full.hi, 0, 1, log: log);
    return (lo: s.invert(t0), hi: s.invert(t1));
  }

  static XyPlotLayout compute(
      XyPlotConfig c, Size size, PlotLabelStyle style, XyWindow? window) {
    final fullX = _range(c.xAxis, [
      for (final s in c.series)
        for (final p in s.points) p.dx,
    ]);
    final fullY = _range(c.yAxis, [
      for (final s in c.series)
        for (final p in s.points) p.dy,
    ]);
    final w = window ?? XyWindow.full;
    final xr =
        window == null ? fullX : _window(fullX, c.xAxis.isLog, w.x0, w.x1);
    final yr =
        window == null ? fullY : _window(fullY, c.yAxis.isLog, w.y0, w.y1);

    final labelH = style.measure('0').height;
    final yt = c.yAxis.tickValues(yr.lo, yr.hi,
        legacyEqual: false,
        lengthPx: math.max(1, size.height - labelH * 2 - 8));
    final showY = c.yAxis.labels != PlotLabelMode.none;
    final yLabels = showY
        ? [for (final t in yt.values) c.yAxis.tickLabel(t, yt.step)]
        : const <String>[];
    final xt0 = c.xAxis.tickValues(xr.lo, xr.hi,
        legacyEqual: false, lengthPx: math.max(1, size.width * 0.8));
    final showX = c.xAxis.labels != PlotLabelMode.none;
    final needed = plotAutoInsets(
      style: style,
      yLabels: yLabels,
      xLabels: showX,
      lastXLabel: showX && xt0.values.isNotEmpty
          ? c.xAxis.tickLabel(xt0.values.last, xt0.step)
          : null,
    );
    final insets = plotClampInsets(c.padding.resolve(needed, needed), size);
    final plot = Rect.fromLTRB(insets.left, insets.top,
        size.width - insets.right, size.height - insets.bottom);
    final xt = c.xAxis.tickValues(xr.lo, xr.hi,
        legacyEqual: false, lengthPx: math.max(1, plot.width));
    return XyPlotLayout._(
      plot: plot,
      x: PlotScale1D(xr.lo, xr.hi, plot.left, plot.right, log: c.xAxis.isLog),
      y: PlotScale1D(yr.lo, yr.hi, plot.bottom, plot.top, log: c.yAxis.isLog),
      xTicks: xt.values,
      xStep: xt.step,
      yTicks: yt.values,
      yStep: yt.step,
      fullX: fullX,
      fullY: fullY,
    );
  }
}

/// A point a cursor sits on.
typedef XyHit = ({int series, int index});

/// The plot. Its State keeps the zoom window, the cursors and the summary
/// writer across rebuilds.
class XyPlotView extends StatefulWidget {
  const XyPlotView({super.key, required this.config, required this.context});

  final XyPlotConfig config;
  final RenderContext context;

  @override
  State<XyPlotView> createState() => XyPlotViewState();
}

class XyPlotViewState extends State<XyPlotView> {
  XyWindow? _window;
  final List<XyHit> _cursors = [];
  final PlotSummaryWriter _summary = PlotSummaryWriter();
  XyPlotLayout? _layout;

  XyWindow? _startWindow;
  Offset _startFocal = Offset.zero;

  /// The zoom window; null shows the full range.
  @visibleForTesting
  XyWindow? get window => _window;

  /// The geometry of the last frame.
  @visibleForTesting
  XyPlotLayout? get layout => _layout;

  /// The points the cursors sit on.
  @visibleForTesting
  List<XyHit> get cursors => List.unmodifiable(_cursors);

  @override
  void didUpdateWidget(XyPlotView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _cursors.removeWhere((h) =>
        h.series >= widget.config.series.length ||
        h.index >= widget.config.series[h.series].points.length);
  }

  @override
  void dispose() {
    _summary.dispose();
    super.dispose();
  }

  String _fmt(PlotAxisSpec axis, double v) {
    final t = axis.format.readout(v);
    return axis.unit == null ? t : '$t ${axis.unit}';
  }

  XyHit? _nearest(Offset local) {
    final l = _layout;
    if (l == null) return null;
    XyHit? best;
    var bestD = double.infinity;
    final series = widget.config.series;
    for (var s = 0; s < series.length; s++) {
      final pts = series[s].points;
      for (var i = 0; i < pts.length; i++) {
        final px = l.x.map(pts[i].dx);
        final py = l.y.map(pts[i].dy);
        if (!px.isFinite || !py.isFinite) continue;
        if (!l.plot.inflate(1).contains(Offset(px, py))) continue;
        final d = (Offset(px, py) - local).distanceSquared;
        if (d < bestD) {
          bestD = d;
          best = (series: s, index: i);
        }
      }
    }
    return best;
  }

  void _tap(Offset local) {
    final c = widget.config;
    if (c.cursor == 'none') return;
    final hit = _nearest(local);
    if (hit == null) return;
    setState(() {
      if (c.cursor == 'single') {
        _cursors
          ..clear()
          ..add(hit);
      } else {
        if (_cursors.length >= 2) _cursors.removeAt(0);
        _cursors.add(hit);
      }
    });
  }

  void _scaleStart(ScaleStartDetails d) {
    _startWindow = _window ?? XyWindow.full;
    _startFocal = d.localFocalPoint;
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    final l = _layout;
    final start = _startWindow;
    if (!widget.config.zoom ||
        l == null ||
        start == null ||
        l.plot.width <= 0 ||
        l.plot.height <= 0) {
      return;
    }
    final sx = d.pointerCount > 1 ? d.horizontalScale : 1.0;
    final sy = d.pointerCount > 1 ? d.verticalScale : 1.0;
    // Fractions of the start window under the start focal point.
    final fx = ((_startFocal.dx - l.plot.left) / l.plot.width).clamp(0.0, 1.0);
    final fy =
        ((l.plot.bottom - _startFocal.dy) / l.plot.height).clamp(0.0, 1.0);
    final wx = (start.x1 - start.x0) / (sx <= 0 ? 1 : sx);
    final wy = (start.y1 - start.y0) / (sy <= 0 ? 1 : sy);
    final move = d.localFocalPoint - _startFocal;
    final ax = start.x0 +
        (start.x1 - start.x0) * fx -
        wx * fx -
        move.dx / l.plot.width * wx;
    final ay = start.y0 +
        (start.y1 - start.y0) * fy -
        wy * fy +
        move.dy / l.plot.height * wy;
    final next = XyWindow(ax, ax + wx, ay, ay + wy).fitted();
    final unchanged = next.x0 <= 1e-9 &&
        next.x1 >= 1 - 1e-9 &&
        next.y0 <= 1e-9 &&
        next.y1 >= 1 - 1e-9;
    setState(() => _window = unchanged ? null : next);
  }

  void _reset() {
    if (_window == null) return;
    setState(() => _window = null);
  }

  String _readout() {
    final c = widget.config;
    String one(XyHit h) {
      final s = c.series[h.series];
      final p = s.points[h.index];
      return '${s.hasLabel ? '${s.label}  ' : ''}'
          'x ${_fmt(c.xAxis, p.dx)}  y ${_fmt(c.yAxis, p.dy)}';
    }

    if (_cursors.isEmpty) return '';
    if (_cursors.length == 1) return one(_cursors.first);
    final a = c.series[_cursors[0].series].points[_cursors[0].index];
    final b = c.series[_cursors[1].series].points[_cursors[1].index];
    return '${one(_cursors[0])}\n${one(_cursors[1])}\n'
        'Δx ${_fmt(c.xAxis, b.dx - a.dx)}  Δy ${_fmt(c.yAxis, b.dy - a.dy)}';
  }

  List<Map<String, Object?>> _summaryEntries(XyPlotLayout l) {
    final c = widget.config;
    final out = <Map<String, Object?>>[];
    for (final s in c.series) {
      if (s.reference) continue;
      final ys = [
        for (final p in s.points)
          if (p.dx.isFinite &&
              p.dy.isFinite &&
              p.dx >= math.min(l.x.lo, l.x.hi) &&
              p.dx <= math.max(l.x.lo, l.x.hi))
            p.dy,
      ];
      out.add(plotSummaryEntry(
          label: s.label, stats: PlotStats.of(ys), unit: c.yAxis.unit));
    }
    return out;
  }

  Widget _legend() {
    final c = widget.config;
    final style = TextStyle(color: c.labelColor, fontSize: 12);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        children: [
          for (final s in c.series)
            if (s.hasLabel)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 12, height: 3, color: s.color),
                  const SizedBox(width: 4),
                  Text(s.label, style: style),
                ],
              ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.config;
    final style = plotLabelStyleOf(context, c.labelSpec, c.labelColor);
    final showLegend = c.legend != 'none' && c.series.any((s) => s.hasLabel);

    final plotArea = LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth.isFinite ? box.maxWidth : 300,
          box.maxHeight.isFinite ? box.maxHeight : c.height);
      final layout = XyPlotLayout.compute(c, size, style, _window);
      _layout = layout;
      final entries = _summaryEntries(layout);
      _summary.write(widget.context, c.summaryTo, {'series': entries});
      final readout = _readout();

      Widget child = CustomPaint(
        size: size,
        painter: XyPlotPainter(
          config: c,
          layout: layout,
          style: style,
          cursors: [
            for (final h in _cursors) c.series[h.series].points[h.index],
          ],
        ),
      );
      child = Stack(
        children: [
          child,
          if (readout.isNotEmpty)
            Positioned(
              left: layout.plot.left + 4,
              top: layout.plot.top + 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                color: c.panelColor.withValues(alpha: 0.85),
                child: Text(
                  readout,
                  style: TextStyle(color: c.cursorColor, fontSize: 12),
                ),
              ),
            ),
        ],
      );
      child = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: c.cursor == 'none' ? null : (d) => _tap(d.localPosition),
        onDoubleTap: c.zoom ? _reset : null,
        onScaleStart: c.zoom ? _scaleStart : null,
        onScaleUpdate: c.zoom ? _scaleUpdate : null,
        child: child,
      );
      return Semantics(
        container: true,
        label: plotSemanticsText(
            c.title, entries, c.yAxis.format, widget.context.word),
        child: ExcludeSemantics(child: child),
      );
    });

    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showLegend && c.legend == 'top') _legend(),
        Expanded(child: plotArea),
        if (showLegend && c.legend == 'bottom') _legend(),
      ],
    );
    return LayoutBuilder(
      builder: (_, box) => SizedBox(
        width: c.width ?? (box.maxWidth.isFinite ? box.maxWidth : 300.0),
        height: c.height,
        child: column,
      ),
    );
  }
}

/// Paints grid, references, series, markers, cursors and axis labels.
class XyPlotPainter extends CustomPainter {
  XyPlotPainter({
    required this.config,
    required this.layout,
    required this.style,
    required this.cursors,
  });

  final XyPlotConfig config;
  final XyPlotLayout layout;
  final PlotLabelStyle style;
  final List<Offset> cursors;

  @override
  void paint(Canvas canvas, Size size) {
    final c = config;
    final l = layout;
    final plot = l.plot;
    if (plot.width <= 0 || plot.height <= 0) return;

    if (c.showGrid) {
      plotPaintGrid(canvas, plot, [for (final t in l.yTicks) l.y.map(t)],
          [for (final t in l.xTicks) l.x.map(t)], c.gridColor);
    }
    final chartScale = ChartScale(plot, l.y.lo, l.y.hi, log: c.yAxis.isLog);
    chartPaintBands(canvas, chartScale, c.references, c.refColor, c.labelColor);

    canvas.save();
    canvas.clipRect(plot.inflate(1));
    for (final s in c.series) {
      _paintSeries(canvas, s);
    }
    canvas.restore();
    _paintClipMarks(canvas);

    chartPaintLines(canvas, chartScale, c.references, c.refColor, c.labelColor);
    for (final m in c.markers) {
      plotPaintVerticalLine(
          canvas, plot, l.x.map(m.x), m.color ?? c.refColor, m.label, style);
    }

    final cursorPaint = Paint()
      ..color = c.cursorColor.withValues(alpha: 0.5)
      ..strokeWidth = 1;
    for (final p in cursors) {
      final o = Offset(l.x.map(p.dx), l.y.map(p.dy));
      if (!o.dx.isFinite || !o.dy.isFinite) continue;
      canvas.drawLine(
          Offset(o.dx, plot.top), Offset(o.dx, plot.bottom), cursorPaint);
      canvas.drawLine(
          Offset(plot.left, o.dy), Offset(plot.right, o.dy), cursorPaint);
      canvas.drawCircle(
          o,
          5,
          Paint()
            ..color = c.cursorColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5);
    }

    if (c.yAxis.labels != PlotLabelMode.none) {
      plotPaintYLabels(canvas, plot, l.yTicks, l.y.map,
          (t) => c.yAxis.tickLabel(t, l.yStep), style);
    }
    if (c.xAxis.labels != PlotLabelMode.none) {
      plotPaintXLabels(
          canvas,
          plot,
          size,
          [for (final t in l.xTicks) l.x.map(t)],
          [for (final t in l.xTicks) c.xAxis.tickLabel(t, l.xStep)],
          style,
          c.xAxis.labels,
          c.xAxis.labelEvery);
    }
  }

  void _paintSeries(Canvas canvas, XySeries s) {
    final l = layout;
    // Split at points that cannot be drawn (missing values, values at or
    // below zero on a log axis), so the line breaks around them.
    final runs = <List<Offset>>[];
    var run = <Offset>[];
    for (final p in s.points) {
      final o = Offset(l.x.map(p.dx), l.y.map(p.dy));
      if (o.dx.isFinite && o.dy.isFinite) {
        run.add(o);
      } else if (run.isNotEmpty) {
        runs.add(run);
        run = <Offset>[];
      }
    }
    if (run.isNotEmpty) runs.add(run);

    if (s.line) {
      final paint = Paint()
        ..color = s.color
        ..strokeWidth =
            s.reference ? math.max(1, s.strokeWidth * 0.75) : s.strokeWidth
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round;
      for (final r in runs) {
        if (r.length > 1) canvas.drawPath(chartLinePath(r, s.curve), paint);
      }
    }
    final fill = Paint()
      ..color = s.color
      ..style = PaintingStyle.fill;
    if (s.points0 == ChartPoints.last) {
      if (runs.isNotEmpty) {
        chartDrawPoints(
            canvas, [runs.last.last], ChartPoints.last, s.pointRadius, fill);
      }
    } else {
      for (final r in runs) {
        chartDrawPoints(canvas, r, s.points0, s.pointRadius, fill);
      }
    }
  }

  /// Marks on the plot edge where a point lies above or below the y range
  /// (§10.2.6).
  void _paintClipMarks(Canvas canvas) {
    final l = layout;
    final lo = math.min(l.y.lo, l.y.hi);
    final hi = math.max(l.y.lo, l.y.hi);
    final marks = <({double x, bool top})>[];
    for (final s in config.series) {
      if (s.reference) continue;
      for (final p in s.points) {
        if (!p.dx.isFinite || !p.dy.isFinite) continue;
        final x = l.x.map(p.dx);
        if (!x.isFinite || x < l.plot.left || x > l.plot.right) continue;
        if (p.dy > hi) marks.add((x: x, top: true));
        if (p.dy < lo && !(config.yAxis.isLog && p.dy <= 0)) {
          marks.add((x: x, top: false));
        }
      }
    }
    if (marks.isNotEmpty) {
      plotPaintClipMarks(canvas, l.plot, marks, config.cursorColor);
    }
  }

  @override
  bool shouldRepaint(XyPlotPainter old) =>
      old.config != config ||
      old.layout != layout ||
      old.style.color != style.color ||
      old.style.fontSize != style.fontSize ||
      old.cursors.length != cursors.length ||
      !_sameOffsets(old.cursors, cursors);

  static bool _sameOffsets(List<Offset> a, List<Offset> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
