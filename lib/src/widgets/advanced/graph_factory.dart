import 'package:flutter/material.dart';
import 'dart:math' as math;
import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'chart_plot.dart';

/// Factory for Graph widgets (simple line/bar chart)
class GraphWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Extract properties
    final data =
        listOf(properties['data'], context) ??
            [];
    // Canonical `chartType`; `type` kept as legacy alias but
    // collides with the widget-type discriminator, so `chartType` is the
    // preferred form.
    final type =
        readEnum(properties['chartType'] ?? properties['type'], context) ?? 'line';
    final width = numberOf(properties['width'], context) ?? 300.0;
    final height = numberOf(properties['height'], context) ?? 200.0;
    final showGrid = boolOf(properties['showGrid'], context) ?? true;
    final showLabels = boolOf(properties['showLabels'], context) ?? true;
    final themePrimary =
        context.themeManager.colorOr('primary', Colors.blue);
    final lineColor =
        parseColor(context.resolve(properties['lineColor']), context) ??
            themePrimary;
    final fillColor = parseColor(context.resolve(properties['fillColor']), context) ??
        themePrimary.withValues(alpha: 0.3);
    final gridColor = parseColor(context.resolve(properties['gridColor']), context) ??
        context.themeManager.colorOr('outlineVariant', Colors.grey[300]!);
    // Axis label colour — onSurface at reduced alpha so numbers remain
    // legible on both light and dark chart backgrounds without drowning
    // out the series itself.
    final labelColor = parseColor(
            context.resolve(properties['labelColor']), context) ??
        context.themeManager.colorOr('onSurface', Colors.grey[600]!);
    final strokeWidth = numberOf(properties['strokeWidth'], context) ?? 2.0;
    // Value axis, joins, markers and references (§10.2.1 via §10.12).
    final valueAxis =
        ChartValueAxis.fromMap(context.resolve<Object?>(properties['yAxis']));
    final curve =
        ChartCurve.parse(readEnum(properties['curve'], context)) ??
            ChartCurve.linear;
    final points = ChartPoints.parse(readEnum(properties['points'], context)) ??
        (type == 'area' ? ChartPoints.none : ChartPoints.all);
    final pointRadius = numberOf(properties['pointRadius'], context) ?? 4.0;
    final references = ChartReferences.fromRaw(
      context.resolve<Object?>(properties['referenceLines']),
      context.resolve<Object?>(properties['referenceBands']),
      (raw) => parseColor(raw, context),
    );

    // Parse data points
    List<double> values = [];
    List<String> labels = [];

    for (var item in data) {
      if (item is num) {
        values.add(item.toDouble());
        labels.add('');
      } else if (item is Map) {
        // `{x, y}` is the first documented form and this read only
        // `{label, value}`, so a graph written the documented way plotted a
        // flat line of zeros. Both forms are read now.
        final value = item['value'] ?? item['y'];
        values.add(value is num ? value.toDouble() : 0.0);
        labels.add((item['label'] ?? item['x'])?.toString() ?? '');
      }
    }

    if (values.isEmpty) {
      return const SizedBox();
    }

    Widget graph = SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _GraphPainter(
          values: values,
          labels: labels,
          type: type,
          showGrid: showGrid,
          showLabels: showLabels,
          lineColor: lineColor,
          fillColor: fillColor,
          gridColor: gridColor,
          labelColor: labelColor,
          strokeWidth: strokeWidth,
          valueAxis: valueAxis,
          curve: curve,
          points: points,
          pointRadius: pointRadius,
          references: references,
        ),
      ),
    );

    return applyCommonWrappers(graph, properties, context);
  }
}

class _GraphPainter extends CustomPainter {
  final List<double> values;
  final List<String> labels;
  final String type;
  final bool showGrid;
  final bool showLabels;
  final Color lineColor;
  final Color fillColor;
  final Color gridColor;
  final Color labelColor;
  final double strokeWidth;
  final ChartValueAxis valueAxis;
  final ChartCurve curve;
  final ChartPoints points;
  final double pointRadius;
  final ChartReferences references;

  _GraphPainter({
    required this.values,
    required this.labels,
    required this.type,
    required this.showGrid,
    required this.showLabels,
    required this.lineColor,
    required this.fillColor,
    required this.gridColor,
    required this.labelColor,
    required this.strokeWidth,
    required this.valueAxis,
    required this.curve,
    required this.points,
    required this.pointRadius,
    required this.references,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;

    final padding = showLabels ? 40.0 : 20.0;
    final graphWidth = size.width - padding * 2;
    final graphHeight = size.height - padding * 2;
    if (graphWidth <= 0 || graphHeight <= 0) return;

    final isBar = type == 'bar';
    final range = valueAxis.resolve(
        values.reduce(math.min), values.reduce(math.max),
        includeZero: isBar);
    final plot = Rect.fromLTWH(padding, padding, graphWidth, graphHeight);
    final scale = ChartScale(plot, range.lo, range.hi);

    if (showGrid) {
      final gridPaint = Paint()
        ..color = gridColor
        ..strokeWidth = 1;
      for (int i = 0; i <= 5; i++) {
        final y = padding + (graphHeight * i / 5);
        canvas.drawLine(
            Offset(padding, y), Offset(padding + graphWidth, y), gridPaint);
      }
      for (int i = 0; i < values.length; i++) {
        final x = scale.x(i, values.length);
        canvas.drawLine(
            Offset(x, padding), Offset(x, padding + graphHeight), gridPaint);
      }
    }

    chartPaintBands(canvas, scale, references, lineColor, labelColor);

    final offsets = [
      for (int i = 0; i < values.length; i++)
        Offset(scale.x(i, values.length), scale.y(values[i])),
    ];

    canvas.save();
    canvas.clipRect(plot);
    if (type == 'line' || type == 'area') {
      canvas.drawPath(
        chartFillPath(offsets, curve, plot.bottom),
        Paint()
          ..color = fillColor
          ..style = PaintingStyle.fill,
      );
      if (offsets.length > 1) {
        canvas.drawPath(
          chartLinePath(offsets, curve),
          Paint()
            ..color = lineColor
            ..strokeWidth = strokeWidth
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
    } else if (isBar) {
      final spacing =
          values.length > 1 ? graphWidth / (values.length - 1) : graphWidth;
      final barWidth = (spacing * 0.6).clamp(10.0, 40.0);
      final baseY = scale.y(0.0.clamp(range.lo, range.hi));
      final barPaint = Paint()
        ..color = lineColor
        ..style = PaintingStyle.fill;
      for (final o in offsets) {
        final rect = Rect.fromLTRB(o.dx - barWidth / 2, math.min(baseY, o.dy),
            o.dx + barWidth / 2, math.max(baseY, o.dy));
        canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(2)), barPaint);
      }
    }
    canvas.restore();

    chartPaintLines(canvas, scale, references, lineColor, labelColor);

    if (!isBar) {
      // `scatter` is markers only, so it always draws every point.
      final mode = type == 'scatter' ? ChartPoints.all : points;
      final inRange = [
        for (int i = 0; i < values.length; i++)
          if (values[i] >= range.lo && values[i] <= range.hi) offsets[i],
      ];
      final lastVisible =
          values.last >= range.lo && values.last <= range.hi;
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
      final textPainter = TextPainter(textDirection: TextDirection.ltr);
      for (int i = 0; i <= 5; i++) {
        final value = range.lo + ((range.hi - range.lo) * (5 - i) / 5);
        textPainter.text = TextSpan(
          text: valueAxis.label(value),
          style: TextStyle(
              color: labelColor.withValues(alpha: 0.7), fontSize: 10),
        );
        textPainter.layout();
        final y = padding + (graphHeight * i / 5) - textPainter.height / 2;
        textPainter.paint(canvas, Offset(padding - textPainter.width - 5, y));
      }
      for (int i = 0; i < labels.length && i < values.length; i++) {
        if (labels[i].isEmpty) continue;
        textPainter.text = TextSpan(
          text: labels[i],
          style: TextStyle(
              color: labelColor.withValues(alpha: 0.7), fontSize: 10),
        );
        textPainter.layout();
        textPainter.paint(
            canvas,
            Offset(offsets[i].dx - textPainter.width / 2,
                padding + graphHeight + 5));
      }
    }
  }

  @override
  bool shouldRepaint(_GraphPainter oldDelegate) {
    return true;
  }
}
