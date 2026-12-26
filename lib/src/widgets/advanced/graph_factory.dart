import 'package:flutter/material.dart';
import 'dart:math' as math;
import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'chart_plot.dart';
import 'plot/plot_axis.dart';
import 'plot/plot_measure.dart';
import 'plot/plot_paint.dart';
import 'plot/plot_stats.dart';

/// Factory for Graph widgets (simple line/bar chart)
class GraphWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Extract properties
    final data = listOf(properties['data'], context) ?? [];
    // Canonical `chartType`; `type` kept as legacy alias but
    // collides with the widget-type discriminator, so `chartType` is the
    // preferred form.
    final type =
        readEnum(properties['chartType'] ?? properties['type'], context) ??
            'line';
    // `width: "fill"` takes the parent's width (§10.12).
    final rawWidth = context.resolve<Object?>(properties['width']);
    final fillWidth = rawWidth == 'fill';
    final width = fillWidth ? null : numberOf(properties['width'], context);
    final height = numberOf(properties['height'], context) ?? 200.0;
    final showGrid = boolOf(properties['showGrid'], context) ?? true;
    final showLabels = boolOf(properties['showLabels'], context) ?? true;
    final themePrimary = context.themeManager.colorOr('primary', Colors.blue);
    final lineColor =
        parseColor(context.resolve(properties['lineColor']), context) ??
            themePrimary;
    final fillColor =
        parseColor(context.resolve(properties['fillColor']), context) ??
            themePrimary.withValues(alpha: 0.3);
    final gridColor =
        parseColor(context.resolve(properties['gridColor']), context) ??
            context.themeManager.colorOr('outlineVariant', Colors.grey[300]!);
    // Axis label colour — onSurface at reduced alpha so numbers remain
    // legible on both light and dark chart backgrounds without drowning
    // out the series itself.
    final labelColor =
        parseColor(context.resolve(properties['labelColor']), context) ??
            context.themeManager.colorOr('onSurface', Colors.grey[600]!);
    final strokeWidth = numberOf(properties['strokeWidth'], context) ?? 2.0;
    // Joins, markers and references (§10.2.1 via §10.12).
    final curve = ChartCurve.parse(readEnum(properties['curve'], context)) ??
        ChartCurve.linear;
    final points = ChartPoints.parse(readEnum(properties['points'], context)) ??
        (type == 'area' ? ChartPoints.none : ChartPoints.all);
    final pointRadius = numberOf(properties['pointRadius'], context) ?? 4.0;
    final references = ChartReferences.fromRaw(
      context.resolve<Object?>(properties['referenceLines']),
      context.resolve<Object?>(properties['referenceBands']),
      (raw) => parseColor(raw, context),
    );

    // Measure (§10.2.3): unit, range and decimals fill the axis; limits and
    // the normal band become references.
    final measure =
        PlotMeasure.fromMap(context.resolve<Object?>(properties['measure']));
    final rawAxis = context.resolve<Object?>(properties['yAxis']);
    final axis = PlotAxisSpec.fromMap(rawAxis).withDefaults(
        min: measure.min,
        max: measure.max,
        unit: measure.unit,
        decimals: measure.decimals);
    final xAxis =
        PlotAxisSpec.fromMap(context.resolve<Object?>(properties['xAxis']));
    final padding =
        PlotPaddingSpec.parse(context.resolve<Object?>(properties['padding']));
    final labelSpec =
        PlotTextSpec.fromRaw(context.resolve<Object?>(properties['axisLabel']));
    final alarmColors = PlotAlarmColors(
      neutral: context.themeManager.colorOr('onSurfaceVariant', Colors.grey),
      warning: context.themeManager.colorOr('warning', Colors.orange),
      error: context.themeManager.colorOr('error', Colors.red),
      normalBand: context.themeManager
          .colorOr('onSurface', Colors.black)
          .withValues(alpha: 0.06),
    );
    final allReferences =
        plotMeasureReferences(measure, alarmColors, references);
    final axisLabelColor = labelSpec.color == null
        ? labelColor.withValues(alpha: 0.7)
        : (parseColor(context.resolve(labelSpec.color), context) ??
            labelColor.withValues(alpha: 0.7));

    // Parse data points. A sample `{ t?, v, q? }` (§10.2.5) carries its
    // quality: `bad` breaks the line, `uncertain` is drawn dashed.
    List<double> values = [];
    List<String> labels = [];
    List<SampleQuality> quality = [];

    for (var item in data) {
      if (item is num) {
        values.add(item.toDouble());
        labels.add('');
        quality.add(SampleQuality.good);
      } else if (item is Map) {
        // `{x, y}` is the first documented form and this read only
        // `{label, value}`, so a graph written the documented way plotted a
        // flat line of zeros. Both forms are read now, and samples too.
        final q = SampleQuality.parse(item['q']);
        final value = item['value'] ?? item['y'] ?? item['v'];
        values.add(q == SampleQuality.bad
            ? double.nan
            : (value is num ? value.toDouble() : 0.0));
        labels.add((item['label'] ?? item['x'])?.toString() ?? '');
        quality.add(q);
      }
    }

    if (values.isEmpty) {
      return const SizedBox();
    }

    Widget plotFor(double w) => SizedBox(
          width: w,
          height: height,
          child: Builder(
            builder: (buildContext) => CustomPaint(
              painter: _GraphPainter(
                values: values,
                labels: labels,
                quality: quality,
                type: type,
                showGrid: showGrid,
                showLabels: showLabels,
                lineColor: lineColor,
                fillColor: fillColor,
                gridColor: gridColor,
                labelColor: labelColor,
                strokeWidth: strokeWidth,
                axis: axis,
                xAxis: xAxis,
                padding: padding,
                labelStyle: PlotLabelStyle(
                  color: axisLabelColor,
                  fontSize: MediaQuery.textScalerOf(buildContext)
                      .scale(labelSpec.size ?? 10),
                ),
                curve: curve,
                points: points,
                pointRadius: pointRadius,
                references: allReferences,
              ),
            ),
          ),
        );

    final Widget graph = fillWidth
        ? LayoutBuilder(
            builder: (_, c) =>
                plotFor(c.maxWidth.isFinite ? c.maxWidth : (width ?? 300.0)),
          )
        : plotFor(width ?? 300.0);

    return applyCommonWrappers(
      Semantics(
        label: plotSemanticsText(
          null,
          [
            plotSummaryEntry(
              label: context.word('a11y.graph'),
              stats: PlotStats.of(values),
              unit: axis.unit,
            ),
          ],
          axis.format,
          context.word,
        ),
        child: graph,
      ),
      properties,
      context,
    );
  }
}

class _GraphPainter extends CustomPainter {
  final List<double> values;
  final List<String> labels;
  final List<SampleQuality> quality;
  final String type;
  final bool showGrid;
  final bool showLabels;
  final Color lineColor;
  final Color fillColor;
  final Color gridColor;
  final Color labelColor;
  final double strokeWidth;
  final PlotAxisSpec axis;
  final PlotAxisSpec xAxis;
  final PlotPaddingSpec? padding;
  final PlotLabelStyle labelStyle;
  final ChartCurve curve;
  final ChartPoints points;
  final double pointRadius;
  final ChartReferences references;

  _GraphPainter({
    required this.values,
    required this.labels,
    required this.quality,
    required this.type,
    required this.showGrid,
    required this.showLabels,
    required this.lineColor,
    required this.fillColor,
    required this.gridColor,
    required this.labelColor,
    required this.strokeWidth,
    required this.axis,
    required this.xAxis,
    required this.padding,
    required this.labelStyle,
    required this.curve,
    required this.points,
    required this.pointRadius,
    required this.references,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width <= 0 || size.height <= 0) return;

    final isBar = type == 'bar';
    final finite = [
      for (final v in values)
        if (v.isFinite) v
    ];
    if (finite.isEmpty) return;
    final range = axis.resolve(finite.reduce(math.min), finite.reduce(math.max),
        includeZero: isBar);
    final legacyTicks = axis.step == null && axis.ticks == null;
    final tickSet = axis.tickValues(range.lo, range.hi,
        legacyEqual: legacyTicks, lengthPx: size.height);
    String yText(double v) =>
        axis.tickLabel(v, tickSet.step, legacy: legacyTicks);

    // Padding (§10.2.2): legacy uniform padding unless the document set one;
    // never more than half of either dimension, so a small graph still draws.
    final legacy = plotLegacyPadding(size, showLabels);
    EdgeInsets needed;
    if (showLabels && axis.labels != PlotLabelMode.none) {
      var widest = 0.0;
      for (final t in tickSet.values) {
        widest = math.max(widest, labelStyle.measure(yText(t)).width);
      }
      final h = labelStyle.measure('0').height;
      final hasX =
          labels.any((l) => l.isNotEmpty) && xAxis.labels != PlotLabelMode.none;
      needed = EdgeInsets.fromLTRB(
          widest + 6,
          math.max(h / 2, pointRadius + strokeWidth),
          math.max(4, pointRadius + strokeWidth),
          hasX ? h + 6 : math.max(h / 2, pointRadius + strokeWidth));
    } else {
      final edge = math.max(2.0, pointRadius + strokeWidth / 2);
      needed = EdgeInsets.all(edge);
    }
    final insets = plotClampInsets(
        padding?.resolve(needed, EdgeInsets.all(legacy)) ??
            EdgeInsets.all(legacy),
        size);
    final plot = Rect.fromLTRB(insets.left, insets.top,
        size.width - insets.right, size.height - insets.bottom);
    if (plot.width <= 0 || plot.height <= 0) return;

    final scale = ChartScale(plot, range.lo, range.hi, log: axis.isLog);

    if (showGrid) {
      plotPaintGrid(
        canvas,
        plot,
        [for (final t in tickSet.values) scale.y(t)],
        [for (int i = 0; i < values.length; i++) scale.x(i, values.length)],
        gridColor,
      );
    }

    chartPaintBands(canvas, scale, references, lineColor, labelColor);

    final offsets = [
      for (int i = 0; i < values.length; i++)
        Offset(scale.x(i, values.length),
            values[i].isFinite ? scale.y(values[i]) : double.nan),
    ];

    // Runs of drawable points; a bad sample (NaN) breaks the line.
    final runs = <List<int>>[];
    var run = <int>[];
    for (var i = 0; i < offsets.length; i++) {
      if (offsets[i].dy.isFinite) {
        run.add(i);
      } else if (run.isNotEmpty) {
        runs.add(run);
        run = <int>[];
      }
    }
    if (run.isNotEmpty) runs.add(run);

    canvas.save();
    canvas.clipRect(plot);
    if (type == 'line' || type == 'area') {
      for (final r in runs) {
        final pts = [for (final i in r) offsets[i]];
        canvas.drawPath(
          chartFillPath(pts, curve, plot.bottom),
          Paint()
            ..color = fillColor
            ..style = PaintingStyle.fill,
        );
        if (pts.length > 1) {
          final uncertain = r.any((i) => quality[i] == SampleQuality.uncertain);
          final paint = Paint()
            ..color = lineColor
            ..strokeWidth = strokeWidth
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round;
          if (!uncertain) {
            canvas.drawPath(chartLinePath(pts, curve), paint);
          } else {
            // Uncertain samples are drawn dashed (§10.2.5), segment by
            // segment so certain stretches stay solid.
            for (var k = 1; k < r.length; k++) {
              final a = offsets[r[k - 1]];
              final b = offsets[r[k]];
              final dashed = quality[r[k - 1]] == SampleQuality.uncertain ||
                  quality[r[k]] == SampleQuality.uncertain;
              if (!dashed) {
                canvas.drawLine(a, b, paint);
              } else {
                _dash(canvas, a, b, paint);
              }
            }
          }
        }
      }
    } else if (isBar) {
      final spacing =
          values.length > 1 ? plot.width / (values.length - 1) : plot.width;
      final barWidth = (spacing * 0.6).clamp(1.0, 40.0);
      final baseY = scale.y(0.0.clamp(range.lo, range.hi));
      final barPaint = Paint()
        ..color = lineColor
        ..style = PaintingStyle.fill;
      for (final o in offsets) {
        if (!o.dy.isFinite) continue;
        final rect = Rect.fromLTRB(o.dx - barWidth / 2, math.min(baseY, o.dy),
            o.dx + barWidth / 2, math.max(baseY, o.dy));
        canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(2)), barPaint);
      }
    }
    canvas.restore();

    // Clipped values are marked on the edge they leave (§10.2.6).
    plotPaintClipMarks(
      canvas,
      plot,
      [
        for (var i = 0; i < values.length; i++)
          if (values[i].isFinite && values[i] > range.hi)
            (x: offsets[i].dx, top: true)
          else if (values[i].isFinite && values[i] < range.lo)
            (x: offsets[i].dx, top: false),
      ],
      lineColor,
    );

    chartPaintLines(canvas, scale, references, lineColor, labelColor);

    if (!isBar) {
      // `scatter` is markers only, so it always draws every point.
      final mode = type == 'scatter' ? ChartPoints.all : points;
      final inRange = [
        for (int i = 0; i < values.length; i++)
          if (values[i].isFinite &&
              values[i] >= range.lo &&
              values[i] <= range.hi)
            offsets[i],
      ];
      final lastVisible = values.last.isFinite &&
          values.last >= range.lo &&
          values.last <= range.hi;
      if (mode != ChartPoints.last || lastVisible) {
        chartDrawPoints(
          canvas,
          mode == ChartPoints.last ? [offsets.last] : inRange,
          mode,
          pointRadius,
          Paint()
            ..color = lineColor
            ..style = PaintingStyle.fill,
        );
      }
    }

    if (showLabels) {
      if (axis.labels != PlotLabelMode.none) {
        plotPaintYLabels(
            canvas, plot, tickSet.values, scale.y, yText, labelStyle);
      }
      final xs = <double>[];
      final texts = <String>[];
      for (int i = 0; i < labels.length && i < values.length; i++) {
        xs.add(offsets[i].dx);
        texts.add(labels[i]);
      }
      plotPaintXLabels(canvas, plot, size, xs, texts, labelStyle, xAxis.labels,
          xAxis.labelEvery);
    }
  }

  void _dash(Canvas canvas, Offset a, Offset b, Paint paint) {
    final d = b - a;
    final len = d.distance;
    if (len == 0) return;
    final u = d / len;
    for (var t = 0.0; t < len; t += 7) {
      canvas.drawLine(a + u * t, a + u * math.min(t + 4, len), paint);
    }
  }

  @override
  bool shouldRepaint(_GraphPainter oldDelegate) {
    return true;
  }
}
