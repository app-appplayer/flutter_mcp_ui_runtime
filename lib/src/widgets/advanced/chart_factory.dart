import 'package:flutter/material.dart';
import 'dart:math' as math;
import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'chart_plot.dart';
import 'plot/plot_axis.dart';
import 'plot/plot_paint.dart';
import 'plot/plot_stats.dart';

/// Factory for Chart widgets (Advanced conformance level)
/// Supports line, bar, pie, scatter, area, and radar charts
/// with single data and multi-dataset structures
class ChartWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Extract chart properties
    final chartType =
        context.resolve<String>(properties['chartType'] ?? 'line');
    final rawData = properties['data'];
    final title = context.resolve<String?>(properties['title']);
    final width = readDimension(properties['width'], context);
    final height = readDimension(properties['height'], context) ?? 300.0;

    // Extract visual properties
    final showGrid = context.resolve<bool>(properties['showGrid'] ?? true);
    final showLabels = context.resolve<bool>(properties['showLabels'] ?? true);
    // `options.legend.position` — `top` (default) · `bottom` · `left` ·
    // `right` · `none`. The factory used to read only `showLegend`, a name
    // that appears nowhere in the spec, and defaulted it to false: a chart
    // written the documented way declared its dataset labels and drew no
    // legend at all. `showLegend` stays as a legacy override.
    final options = context.resolve(properties['options']);
    // `options.animation.duration` (ms, default 1000) and
    // `options.responsive` (default true). Both were declared in the registry,
    // documented in the prose example, and read by nobody: a chart asking for
    // a one-second reveal appeared instantly, and `responsive: false` filled
    // its parent exactly like `true`.
    final animation = options is Map ? options['animation'] : null;
    final animationMs = animation is Map
        ? (readNumber(animation['duration'], context) ?? 1000).round()
        : 1000;
    final responsive = options is Map
        ? (readBool(options['responsive'], context) ?? true)
        : true;
    final legendPosition = (() {
      final legend = options is Map ? options['legend'] : null;
      final declared = legend is Map ? legend['position'] : null;
      if (declared is String && declared.isNotEmpty) return declared;
      return 'top';
    })();
    // The spec property decides when it is present; `showLegend` is only
    // consulted when it is not. A document that says `position: "none"` and
    // also carries a legacy flag means the position — reading them the other
    // way round would let a stale key override the documented one.
    final legend = options is Map ? options['legend'] : null;
    final positionDeclared = legend is Map && legend['position'] is String;
    final legacyShowLegend = properties['showLegend'];
    final showLegend = positionDeclared
        ? legendPosition != 'none'
        : (legacyShowLegend == null
            ? true
            : context.resolve<bool?>(legacyShowLegend) ?? false);

    // Value axis, joins, markers and references (§10.2.1).
    final optionMap = options is Map ? options : const <String, dynamic>{};
    final valueAxis = PlotAxisSpec.fromMap(optionMap['yAxis']);
    // Layout, axes and numbers (§10.2.2).
    final xAxis = PlotAxisSpec.fromMap(optionMap['xAxis']);
    final plotPadding = PlotPaddingSpec.parse(optionMap['padding']);
    final frame = PlotFrame.fromRaw(optionMap['frame']);
    final axisLabel = PlotTextSpec.fromRaw(optionMap['axisLabel']);
    final rawStroke = readNumber(optionMap['strokeWidth'], context);
    final strokeWidth = rawStroke != null && rawStroke > 0 ? rawStroke : 2.0;
    final curve = ChartCurve.parse(optionMap['curve']) ?? ChartCurve.linear;
    final points = ChartPoints.parse(optionMap['points']);
    final references = ChartReferences.fromRaw(
      optionMap['referenceLines'],
      optionMap['referenceBands'],
      (raw) => parseColor(raw, context),
    );

    // Extract colors — theme-adaptive defaults. `gridColor` and
    // `labelColor` fall back to the active theme so gridlines and axis
    // labels stay visible in dark mode without the author setting them
    // explicitly.
    final primaryColor =
        parseColor(context.resolve(properties['primaryColor']), context) ??
            context.themeManager.colorOr('primary', Colors.blue);
    final colors = _parseColors(properties['colors'], context);
    final gridColor = parseColor(
            context.resolve(properties['gridColor']), context) ??
        context.themeManager.colorOr('outlineVariant', Colors.grey.shade300);
    final backgroundColor =
        parseColor(context.resolve(properties['backgroundColor']), context);
    final labelColor =
        parseColor(context.resolve(properties['labelColor']), context) ??
            context.themeManager.colorOr('onSurface', Colors.black87);

    // Determine if multi-dataset or single data
    final bool isMultiDataset =
        rawData is Map && rawData.containsKey('datasets');
    final List<ChartDataset> datasets;
    final List<ChartDataPoint> chartData;
    final List<String> dataLabels;

    if (isMultiDataset) {
      datasets = _parseDatasets(rawData, context);
      dataLabels = _parseLabels(rawData, context);
      // Convert first dataset to ChartDataPoint for backward compat
      chartData = _datasetToPoints(
          datasets.isNotEmpty ? datasets.first : null, dataLabels);
    } else {
      // `data` is `object | array`. An object without `datasets` reached the
      // list cast and threw — a shapeless object is schema-legal, so it draws
      // an empty chart rather than taking the page down with it.
      final resolvedData =
          rawData is Map ? null : context.resolve<Object?>(rawData ?? []);
      final data = resolvedData is List ? resolvedData : const <dynamic>[];
      chartData = _parseChartData(data, chartType);
      datasets = [];
      dataLabels = chartData.map((p) => p.label).toList();
    }

    // M3 — chart container is an elevated panel; `surface` collapses
    // into the scaffold tone, so prefer `surfaceContainer` for visible
    // separation. Falls back through surface → white for legacy themes.
    final effectiveBackground = backgroundColor ??
        context.themeManager.colorOr('surfaceContainer',
            context.themeManager.getColorValue('surface') ?? Colors.white);
    final effectiveBorder =
        context.themeManager.colorOr('outlineVariant', Colors.grey.shade200);
    // `options.frame` (§10.2.2): each part of the panel can be replaced, and
    // `false` drops all three so a chart sits flat inside a card.
    final frameBackground = frame.noBackground
        ? Colors.transparent
        : (parseColor(context.resolve(frame.background), context) ??
            effectiveBackground);
    final frameBorder =
        frame.border ? Border.all(color: effectiveBorder) : null;
    final axisLabelColor = axisLabel.color == null
        ? labelColor.withValues(alpha: 0.6)
        : (parseColor(context.resolve(axisLabel.color), context) ??
            labelColor.withValues(alpha: 0.6));

    if (chartData.isEmpty && datasets.isEmpty) {
      // A chart with no data keeps its frame and size. What it says is the
      // host's word for `chart.empty` (spec 12 §12.11); with no word the
      // frame is empty.
      final emptyWord = context.word('chart.empty');
      return applyCommonWrappers(
        Container(
          width: width,
          height: height,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border.all(color: effectiveBorder),
            borderRadius: BorderRadius.circular(8),
            color: effectiveBackground,
          ),
          child: emptyWord.isEmpty
              ? null
              : Text(
                  emptyWord,
                  style: TextStyle(color: labelColor.withValues(alpha: 0.6)),
                ),
        ),
        properties,
        context,
      );
    }

    // Build chart widget. `responsive: false` means "do not resize with the
    // container", so a chart that declared no width takes a fixed one instead
    // of filling whatever it is put in.
    Widget chart = Container(
      width: width ?? (responsive ? null : 300.0),
      height: height,
      decoration: BoxDecoration(
        border: frameBorder,
        borderRadius: BorderRadius.circular(8),
        color: frameBackground,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: labelColor,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          if (showLegend && legendPosition == 'top')
            _buildLegend(chartData, datasets, colors, primaryColor, labelColor),
          Expanded(
            child: Padding(
              padding: EdgeInsets.all(frame.padding),
              child: _ChartReveal(
                duration: Duration(milliseconds: animationMs.clamp(0, 60000)),
                builder: (progress) => Builder(
                    builder: (buildContext) => CustomPaint(
                          painter: _ChartPainter(
                            progress: progress,
                            chartType: chartType,
                            data: chartData,
                            datasets: datasets,
                            dataLabels: dataLabels,
                            showGrid: showGrid,
                            showLabels: showLabels,
                            primaryColor: primaryColor,
                            colors: colors,
                            gridColor: gridColor,
                            labelColor: labelColor,
                            backgroundColor: effectiveBackground,
                            valueAxis: valueAxis,
                            xAxis: xAxis,
                            padding: plotPadding,
                            labelStyle: PlotLabelStyle(
                              color: axisLabelColor,
                              fontSize: MediaQuery.textScalerOf(buildContext)
                                  .scale(axisLabel.size ?? 10),
                            ),
                            strokeWidth: strokeWidth,
                            curve: curve,
                            points: points,
                            references: references,
                          ),
                          size: Size.infinite,
                        )),
              ),
            ),
          ),
          // `left` / `right` fall to the bottom rail rather than being
          // dropped: the painter owns the horizontal box, and a legend that
          // silently disappears is worse than one on the wrong edge.
          if (showLegend && legendPosition != 'top')
            _buildLegend(chartData, datasets, colors, primaryColor, labelColor),
        ],
      ),
    );

    // A text summary for assistive technology (§10.2.7). A series the
    // document left unnamed is read by the host's word for it (spec 12
    // §12.11), or by nothing.
    final seriesWord = context.word('a11y.series');
    final summary = [
      if (datasets.isNotEmpty)
        for (final ds in datasets)
          plotSummaryEntry(
            label: ds.label.isEmpty ? seriesWord : ds.label,
            stats: PlotStats.of(ds.data),
            unit: valueAxis.unit,
          )
      else
        plotSummaryEntry(
          label: seriesWord,
          stats: PlotStats.of(chartData.map((p) => p.value)),
          unit: valueAxis.unit,
        ),
    ];
    chart = Semantics(
      label: plotSemanticsText(
          title, summary, valueAxis.format, context.word),
      child: chart,
    );

    return applyCommonWrappers(chart, properties, context);
  }

  List<Color> _parseColors(dynamic colorsData, RenderContext context) {
    if (colorsData == null) return _defaultColors;
    if (colorsData is! List) return _defaultColors;

    final List<Color> colors = [];
    for (var colorData in colorsData) {
      final color = parseColor(context.resolve(colorData), context);
      if (color != null) {
        colors.add(color);
      }
    }
    return colors.isEmpty ? _defaultColors : colors;
  }

  static const List<Color> _defaultColors = [
    Colors.blue,
    Colors.red,
    Colors.green,
    Colors.orange,
    Colors.purple,
    Colors.teal,
    Colors.pink,
    Colors.indigo,
  ];

  List<String> _parseLabels(dynamic rawData, RenderContext context) {
    if (rawData is! Map) return [];
    final labels = context.resolve<Object?>(rawData['labels']);
    if (labels is! List) return [];
    return labels
        .map((l) => context.resolve<Object?>(l)?.toString() ?? '')
        .toList();
  }

  List<ChartDataset> _parseDatasets(dynamic rawData, RenderContext context) {
    if (rawData is! Map) return [];
    // One resolve for the whole list: `resolve` walks maps and lists, so this
    // covers `datasets: "{{series}}"` and a literal list whose dataset values
    // are themselves bindings. Reading the raw map — which is what this did —
    // meant a chart fed from state drew nothing at all.
    final resolved = context.resolve<Object?>(rawData['datasets']);
    if (resolved is! List || resolved.isEmpty) return [];

    return resolved
        .map((ds) {
          if (ds is! Map) return null;
          final dsMap = Map<String, dynamic>.from(ds);
          final rawValues = dsMap['data'];
          final values = <double>[];
          if (rawValues is List) {
            for (final value in rawValues) {
              // A live feed carries gaps and strings. One of them must not
              // throw the page away — the point that cannot be read is the
              // only thing lost.
              if (value is num) {
                values.add(value.toDouble());
              } else if (value is String) {
                final parsed = double.tryParse(value);
                if (parsed != null) values.add(parsed);
              }
            }
          }
          // `borderColor` is the line, `backgroundColor` is the
          // fill. `color` is neither — it is a legacy spelling this factory
          // invented, kept as a fallback so documents carrying it still draw.
          final legacy = parseColor(dsMap['color'], context);
          final radius = dsMap['pointRadius'];
          final stroke = dsMap['strokeWidth'];
          return ChartDataset(
            label: dsMap['label']?.toString() ?? '',
            data: values,
            color: parseColor(dsMap['backgroundColor'], context) ?? legacy,
            borderColor: parseColor(dsMap['borderColor'], context) ?? legacy,
            fill: dsMap['fill'] == true,
            curve: ChartCurve.parse(dsMap['curve']),
            points: ChartPoints.parse(dsMap['points']),
            pointRadius: radius is num ? radius.toDouble() : null,
            strokeWidth: stroke is num && stroke > 0 ? stroke.toDouble() : null,
          );
        })
        .whereType<ChartDataset>()
        .toList();
  }

  List<ChartDataPoint> _datasetToPoints(
      ChartDataset? dataset, List<String> labels) {
    if (dataset == null) return [];
    return List.generate(dataset.data.length, (i) {
      return ChartDataPoint(
        value: dataset.data[i],
        label: i < labels.length ? labels[i] : '${i + 1}',
      );
    });
  }

  List<ChartDataPoint> _parseChartData(List<dynamic> data, String chartType) {
    final List<ChartDataPoint> points = [];

    for (int i = 0; i < data.length; i++) {
      final item = data[i];

      if (item is num) {
        points.add(ChartDataPoint(
          value: item.toDouble(),
          label: '${i + 1}',
        ));
      } else if (item is Map) {
        points.add(ChartDataPoint(
          value: (item['value'] as num?)?.toDouble() ?? 0.0,
          label: item['label']?.toString() ?? '${i + 1}',
          x: (item['x'] as num?)?.toDouble(),
          y: (item['y'] as num?)?.toDouble(),
        ));
      }
    }

    return points;
  }

  Widget _buildLegend(List<ChartDataPoint> data, List<ChartDataset> datasets,
      List<Color> colors, Color primaryColor, Color labelColor) {
    // Use dataset labels if multi-dataset, otherwise point labels
    final legendItems = datasets.isNotEmpty
        ? datasets.asMap().entries.map((entry) {
            final ds = entry.value;
            final color = ds.color ?? colors[entry.key % colors.length];
            return _LegendItem(label: ds.label, color: color);
          }).toList()
        : data.asMap().entries.map((entry) {
            final color = colors[entry.key % colors.length];
            return _LegendItem(label: entry.value.label, color: color);
          }).toList();

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Wrap(
        spacing: 16,
        runSpacing: 8,
        alignment: WrapAlignment.center,
        children: legendItems.map((item) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: item.color,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                item.label,
                style: TextStyle(
                  fontSize: 12,
                  color: labelColor,
                ),
              ),
            ],
          );
        }).toList(),
      ),
    );
  }
}

class _LegendItem {
  final String label;
  final Color color;
  _LegendItem({required this.label, required this.color});
}

/// Data point for charts
class ChartDataPoint {
  final double value;
  final String label;
  final double? x;
  final double? y;

  ChartDataPoint({
    required this.value,
    required this.label,
    this.x,
    this.y,
  });
}

/// Dataset for multi-series charts
class ChartDataset {
  final String label;
  final List<double> data;
  final Color? color;
  final Color? borderColor;
  final bool fill;

  /// Join, markers and marker radius this dataset declared; `null` falls
  /// back to the chart's `options`.
  final ChartCurve? curve;
  final ChartPoints? points;
  final double? pointRadius;

  /// Line width this dataset declared; `null` takes `options.strokeWidth`.
  final double? strokeWidth;

  ChartDataset({
    required this.label,
    required this.data,
    this.color,
    this.borderColor,
    this.fill = false,
    this.curve,
    this.points,
    this.pointRadius,
    this.strokeWidth,
  });
}

/// One drawn series of a `line` or `area` chart.
class _Series {
  const _Series({
    required this.values,
    required this.lineColor,
    required this.markerColor,
    required this.fillColor,
    required this.curve,
    required this.points,
    required this.radius,
    this.strokeWidth = 2,
  });

  final List<double> values;
  final double strokeWidth;
  final Color lineColor;
  final Color markerColor;

  /// `null` draws no fill.
  final Color? fillColor;
  final ChartCurve curve;
  final ChartPoints points;
  final double radius;
}

/// Runs the entry reveal once, and keeps its progress across rebuilds.
///
/// A `TweenAnimationBuilder` here would restart on every rebuild — the runtime
/// rebuilds a page whenever its state changes — and the chart would draw
/// itself from the left forever without arriving. The controller lives in a
/// State, so the reveal happens once and stays finished.
class _ChartReveal extends StatefulWidget {
  const _ChartReveal({required this.duration, required this.builder});

  final Duration duration;
  final Widget Function(double progress) builder;

  @override
  State<_ChartReveal> createState() => _ChartRevealState();
}

class _ChartRevealState extends State<_ChartReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: widget.duration == Duration.zero ? 1 : 0,
  );

  @override
  void initState() {
    super.initState();
    if (widget.duration > Duration.zero) _controller.forward();
  }

  @override
  void didUpdateWidget(_ChartReveal old) {
    super.didUpdateWidget(old);
    if (old.duration != widget.duration) {
      _controller.duration = widget.duration;
      if (widget.duration == Duration.zero) {
        _controller.value = 1;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _controller,
        builder: (_, __) => widget.builder(
          Curves.easeOutCubic.transform(_controller.value.clamp(0.0, 1.0)),
        ),
      );
}

/// Custom painter for rendering charts
/// How a number is written on a chart.
///
/// Values were always rounded to whole numbers, so a scrap rate of 1.5 and one
/// of 2.4 both printed `2`. On a bar chart of rates, yields or averages the
/// first decimal IS the reading, and the label is what an author checks the
/// screen against — a wrong number that looks finished. Integers still print
/// as integers; a fraction keeps one place. Same rule the heatmap uses, for
/// the same reason (reported from a factory report where both were on screen).
String chartLabelFor(num value) => value == value.roundToDouble()
    ? value.toStringAsFixed(0)
    : value.toStringAsFixed(1);

class _ChartPainter extends CustomPainter {
  /// 0 → 1 while the chart is revealing. Values are scaled by it, which is
  /// what "the chart animates in" means for every type here.
  final double progress;
  final String chartType;
  final List<ChartDataPoint> data;
  final List<ChartDataset> datasets;
  final List<String> dataLabels;
  final bool showGrid;
  final bool showLabels;
  final Color primaryColor;
  final List<Color> colors;
  final Color gridColor;
  final Color labelColor;

  /// Surface tone of the chart's outer container — used for visual
  /// "cuts" between pie slices so slice boundaries read as gaps in the
  /// background rather than a hardcoded white line. In M3 this is
  /// typically `surfaceContainer`.
  final Color backgroundColor;

  /// `options.yAxis`, `options.curve`, `options.points` and the reference
  /// lines and bands (§10.2.1) — `line`, `area` and `bar` read them.
  final PlotAxisSpec valueAxis;
  final ChartCurve curve;

  /// `options.xAxis`, `options.padding`, axis label style and line width
  /// (§10.2.2).
  final PlotAxisSpec xAxis;
  final PlotPaddingSpec? padding;
  final PlotLabelStyle labelStyle;
  final double strokeWidth;

  /// `null` is the chart type's own default (`all` for line, `none` for area).
  final ChartPoints? points;
  final ChartReferences references;

  _ChartPainter({
    this.progress = 1.0,
    required this.chartType,
    required this.data,
    required this.datasets,
    required this.dataLabels,
    required this.showGrid,
    required this.showLabels,
    required this.primaryColor,
    required this.colors,
    required this.gridColor,
    required this.labelColor,
    required this.backgroundColor,
    this.valueAxis = PlotAxisSpec.none,
    this.xAxis = PlotAxisSpec.none,
    this.padding,
    this.labelStyle =
        const PlotLabelStyle(color: Color(0x99000000), fontSize: 10),
    this.strokeWidth = 2,
    this.curve = ChartCurve.linear,
    this.points,
    this.references = ChartReferences.none,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (data.isEmpty && datasets.isEmpty) return;

    // The reveal: a left-to-right wipe over the whole drawing. One clip
    // rather than a progress term threaded through eleven painters — the
    // effect is the same and there is nowhere for it to be forgotten.
    final revealing = progress < 1.0;
    if (revealing) {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, 0, size.width * progress, size.height));
    }

    switch (chartType.toLowerCase()) {
      case 'bar':
        // The canonical data shape is `{labels, datasets}`, and a bar chart
        // drawn from it used to show the first dataset only — flattened to
        // points, in palette colours, with every other series missing and no
        // sign that anything had been dropped.
        if (datasets.isNotEmpty) {
          _paintGroupedBarChart(canvas, size);
        } else {
          _paintBarChart(canvas, size);
        }
        break;
      case 'pie':
        _paintPieChart(canvas, size);
        break;
      case 'donut':
        // Donut = pie with a central hole. Render the pie body, then
        // mask out the inner radius so the donut ring remains.
        _paintPieChart(canvas, size);
        _paintDonutHole(canvas, size);
        break;
      case 'polar':
        // Polar area — each category occupies an equal sweep but the
        // radius is proportional to the value. Reuses the pie palette.
        _paintPolarChart(canvas, size);
        break;
      case 'scatter':
        _paintScatterChart(canvas, size);
        break;
      case 'bubble':
        // Bubble = scatter with point radius proportional to value.
        _paintBubbleChart(canvas, size);
        break;
      case 'area':
        _paintSeriesChart(canvas, size, area: true);
        break;
      case 'radar':
        _paintRadarChart(canvas, size);
        break;
      case 'line':
      default:
        _paintSeriesChart(canvas, size, area: false);
        break;
    }

    if (revealing) canvas.restore();
  }

  /// `line` and `area`, single series or `datasets`.
  ///
  /// Line: every series is stroked; the bare-series form keeps its light
  /// fill, a dataset is filled only with `fill: true`; markers default to
  /// `all`. Area: every series is filled and stroked, drawn back to front;
  /// markers default to `none`. The value axis, joins, markers and
  /// references follow §10.2.1.
  void _paintSeriesChart(Canvas canvas, Size size, {required bool area}) {
    if (size.width <= 0 || size.height <= 0) return;

    final fallbackPoints =
        points ?? (area ? ChartPoints.none : ChartPoints.all);
    final series = <_Series>[];
    if (datasets.isNotEmpty) {
      for (var i = 0; i < datasets.length; i++) {
        final ds = datasets[i];
        final color = ds.color ?? colors[i % colors.length];
        series.add(_Series(
          values: ds.data,
          lineColor: ds.borderColor ?? color,
          markerColor: color,
          fillColor: area
              ? color.withValues(alpha: 0.4)
              : (ds.fill ? color.withValues(alpha: 0.15) : null),
          curve: ds.curve ?? curve,
          points: ds.points ?? fallbackPoints,
          radius: ds.pointRadius ?? 3,
          strokeWidth: ds.strokeWidth ?? strokeWidth,
        ));
      }
    } else {
      series.add(_Series(
        values: data.map((p) => p.value).toList(),
        lineColor: primaryColor,
        markerColor: primaryColor,
        fillColor: primaryColor.withValues(alpha: area ? 0.4 : 0.2),
        curve: curve,
        points: fallbackPoints,
        radius: 4,
        strokeWidth: strokeWidth,
      ));
    }

    var dataMin = double.infinity;
    var dataMax = double.negativeInfinity;
    for (final s in series) {
      for (final v in s.values) {
        if (v < dataMin) dataMin = v;
        if (v > dataMax) dataMax = v;
      }
    }
    if (dataMin == double.infinity) return;

    final range = valueAxis.resolve(dataMin, dataMax);
    final ticks = _ticks(range.lo, range.hi, size.height);
    final yTexts = [for (final t in ticks.values) _yText(t, ticks.step)];
    final plot = _plotRect(size, yTexts: yTexts);
    if (plot.width <= 0 || plot.height <= 0) return;
    final scale = ChartScale(plot, range.lo, range.hi, log: valueAxis.isLog);

    if (showGrid) {
      _grid(canvas, plot, [for (final t in ticks.values) scale.y(t)]);
    }
    chartPaintBands(canvas, scale, references, primaryColor, labelColor);

    final offsets = [
      for (final s in series)
        [
          for (var i = 0; i < s.values.length; i++)
            Offset(scale.x(i, s.values.length), scale.y(s.values[i])),
        ],
    ];

    // Data outside a fixed range is clipped to the plot, not rescaled.
    canvas.save();
    canvas.clipRect(plot);
    final order = area
        ? [for (var i = series.length - 1; i >= 0; i--) i]
        : [for (var i = 0; i < series.length; i++) i];
    for (final i in order) {
      final s = series[i];
      final pts = offsets[i];
      if (pts.isEmpty) continue;
      final fill = s.fillColor;
      if (fill != null) {
        canvas.drawPath(
          chartFillPath(pts, s.curve, plot.bottom),
          Paint()
            ..color = fill
            ..style = PaintingStyle.fill,
        );
      }
      if (pts.length > 1) {
        canvas.drawPath(
          chartLinePath(pts, s.curve),
          Paint()
            ..color = s.lineColor
            ..strokeWidth = s.strokeWidth
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
    }
    canvas.restore();

    chartPaintLines(canvas, scale, references, primaryColor, labelColor);

    for (var i = 0; i < series.length; i++) {
      final s = series[i];
      final visible = [
        for (var j = 0; j < s.values.length; j++)
          if (s.values[j] >= range.lo && s.values[j] <= range.hi) offsets[i][j],
      ];
      if (s.points == ChartPoints.last &&
          s.values.isNotEmpty &&
          (s.values.last < range.lo || s.values.last > range.hi)) {
        continue;
      }
      chartDrawPoints(
        canvas,
        s.points == ChartPoints.last ? [offsets[i].last] : visible,
        s.points,
        s.radius,
        Paint()
          ..color = s.markerColor
          ..style = PaintingStyle.fill,
      );
    }

    if (!showLabels) return;
    if (valueAxis.labels != PlotLabelMode.none) {
      plotPaintYLabels(canvas, plot, ticks.values, scale.y,
          (v) => _yText(v, ticks.step), labelStyle);
    }
    if (datasets.isNotEmpty) {
      final first = series.first.values.length;
      final n = math.min(first, dataLabels.length);
      plotPaintXLabels(
          canvas,
          plot,
          size,
          [for (var i = 0; i < n; i++) scale.x(i, first)],
          dataLabels.sublist(0, n),
          labelStyle,
          xAxis.labels,
          xAxis.labelEvery);
    } else {
      final pts = offsets.first;
      final n = math.min(data.length, pts.length);
      plotPaintXLabels(
          canvas,
          plot,
          size,
          [for (var i = 0; i < n; i++) pts[i].dx],
          [for (var i = 0; i < n; i++) data[i].label],
          labelStyle,
          xAxis.labels,
          xAxis.labelEvery);
    }
  }

  /// Paint radar (spider) chart
  void _paintRadarChart(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius =
        math.min(size.width, size.height) / 2 - (showLabels ? 50 : 20);

    if (radius <= 0) return;

    // Determine axes count from data or datasets
    final int axisCount;
    final List<String> axisLabels;

    if (datasets.isNotEmpty) {
      axisCount = datasets.map((ds) => ds.data.length).reduce(math.max);
      axisLabels = dataLabels.isNotEmpty
          ? dataLabels
          : List.generate(axisCount, (i) => '${i + 1}');
    } else {
      axisCount = data.length;
      axisLabels = data.map((p) => p.label).toList();
    }

    if (axisCount < 3) return; // Radar needs at least 3 axes

    final angleStep = 2 * math.pi / axisCount;

    // Draw grid rings
    if (showGrid) {
      for (int ring = 1; ring <= 5; ring++) {
        final ringRadius = radius * ring / 5;
        final ringPath = Path();
        for (int i = 0; i <= axisCount; i++) {
          final angle = -math.pi / 2 + i * angleStep;
          final x = center.dx + ringRadius * math.cos(angle);
          final y = center.dy + ringRadius * math.sin(angle);
          if (i == 0) {
            ringPath.moveTo(x, y);
          } else {
            ringPath.lineTo(x, y);
          }
        }

        final ringPaint = Paint()
          ..color = gridColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1;
        canvas.drawPath(ringPath, ringPaint);
      }

      // Draw axis lines
      final axisPaint = Paint()
        ..color = gridColor
        ..strokeWidth = 1;
      for (int i = 0; i < axisCount; i++) {
        final angle = -math.pi / 2 + i * angleStep;
        final x = center.dx + radius * math.cos(angle);
        final y = center.dy + radius * math.sin(angle);
        canvas.drawLine(center, Offset(x, y), axisPaint);
      }
    }

    // Find global max for normalization
    double globalMax = 0;
    if (datasets.isNotEmpty) {
      for (final ds in datasets) {
        for (final v in ds.data) {
          if (v.abs() > globalMax) globalMax = v.abs();
        }
      }
    } else {
      for (final point in data) {
        if (point.value.abs() > globalMax) globalMax = point.value.abs();
      }
    }
    if (globalMax == 0) globalMax = 1;

    if (datasets.isNotEmpty) {
      // Draw each dataset polygon
      for (int dsIdx = 0; dsIdx < datasets.length; dsIdx++) {
        final ds = datasets[dsIdx];
        // `borderColor` first, like every other series type: it is the
        // LINE colour, and a radar polygon is a line. Reading only
        // `backgroundColor` here meant a document that coloured its series
        // the documented way got the palette default on this one chart type.
        final color =
            ds.borderColor ?? ds.color ?? colors[dsIdx % colors.length];
        _drawRadarPolygon(canvas, center, radius, ds.data, globalMax, angleStep,
            color, ds.fill);
      }
    } else {
      // Draw single data polygon
      final values = data.map((p) => p.value).toList();
      _drawRadarPolygon(canvas, center, radius, values, globalMax, angleStep,
          primaryColor, true);
    }

    // Draw axis labels
    if (showLabels) {
      final textPainter = TextPainter(textDirection: TextDirection.ltr);
      for (int i = 0; i < axisCount && i < axisLabels.length; i++) {
        final angle = -math.pi / 2 + i * angleStep;
        final labelRadius = radius + 16;
        final lx = center.dx + labelRadius * math.cos(angle);
        final ly = center.dy + labelRadius * math.sin(angle);

        textPainter.text = TextSpan(
          text: axisLabels[i],
          style:
              TextStyle(color: labelColor.withValues(alpha: 0.6), fontSize: 10),
        );
        textPainter.layout();
        textPainter.paint(
          canvas,
          Offset(lx - textPainter.width / 2, ly - textPainter.height / 2),
        );
      }
    }
  }

  void _drawRadarPolygon(
      Canvas canvas,
      Offset center,
      double radius,
      List<double> values,
      double maxValue,
      double angleStep,
      Color color,
      bool fill) {
    final path = Path();
    final points = <Offset>[];

    for (int i = 0; i < values.length; i++) {
      final normalized = (values[i].abs() / maxValue).clamp(0.0, 1.0);
      final angle = -math.pi / 2 + i * angleStep;
      final x = center.dx + radius * normalized * math.cos(angle);
      final y = center.dy + radius * normalized * math.sin(angle);
      points.add(Offset(x, y));
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();

    // Fill
    if (fill) {
      final fillPaint = Paint()
        ..color = color.withValues(alpha: 0.25)
        ..style = PaintingStyle.fill;
      canvas.drawPath(path, fillPaint);
    }

    // Stroke
    final strokePaint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    canvas.drawPath(path, strokePaint);

    // Draw dots at vertices
    final dotPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    for (final point in points) {
      canvas.drawCircle(point, 3, dotPaint);
    }
  }

  /// Axis gutter, never more than the box can spare.
  ///
  /// This was a flat 40 when labels are shown, and every paint method starts
  /// by returning early if the padding leaves no room. A chart 140 tall with a
  /// legend has 77 for the plot, 40 + 40 takes more than that, and the widget
  /// drew a panel with nothing in it — no error, no warning, just an empty
  /// box. Turning the legend on by default is what pushed the common case
  /// over that line; the flat number was the thing that made it silent.
  double _paddingFor(Size size) {
    final wanted = showLabels ? 40.0 : 20.0;
    // Leave at least half the box to the data. Below that the labels are
    // worth less than the thing they label.
    final affordable = math.min(size.width, size.height) / 4;
    return math.max(4.0, math.min(wanted, affordable));
  }

  bool get _legacyTicks => valueAxis.step == null && valueAxis.ticks == null;

  ({List<double> values, double? step}) _ticks(
          double lo, double hi, double length) =>
      valueAxis.tickValues(lo, hi, legacyEqual: _legacyTicks, lengthPx: length);

  String _yText(double v, double? step) =>
      valueAxis.tickLabel(v, step, legacy: _legacyTicks);

  /// Plot area of an axis chart (§10.2.2): the legacy uniform padding unless
  /// the document set `padding`, never more than half of either dimension.
  Rect _plotRect(Size size,
      {List<String> yTexts = const [], bool xLabels = true}) {
    final legacy = _paddingFor(size);
    final spec = padding;
    var insets = EdgeInsets.all(legacy);
    if (spec != null) {
      final edge = 4.0 + strokeWidth;
      EdgeInsets needed;
      if (showLabels) {
        var widest = 0.0;
        for (final t in yTexts) {
          widest = math.max(widest, labelStyle.measure(t).width);
        }
        final h = labelStyle.measure('0').height;
        needed = EdgeInsets.fromLTRB(
          yTexts.isEmpty ? edge : widest + 6,
          math.max(h / 2, edge),
          edge + 4,
          xLabels ? h + 6 : math.max(h / 2, edge),
        );
      } else {
        needed = EdgeInsets.all(edge);
      }
      insets = spec.resolve(needed, insets);
    }
    insets = plotClampInsets(insets, size);
    return Rect.fromLTRB(insets.left, insets.top, size.width - insets.right,
        size.height - insets.bottom);
  }

  /// Grid: lines at the value ticks and five equal vertical parts.
  void _grid(Canvas canvas, Rect plot, List<double> ys) {
    plotPaintGrid(
        canvas,
        plot,
        ys,
        [for (var i = 0; i <= 5; i++) plot.left + plot.width * i / 5],
        gridColor);
  }

  TextStyle get _axisText => labelStyle.text;

  void _paintBarChart(Canvas canvas, Size size) {
    final values = data.map((p) => p.value).toList();
    final range = valueAxis.resolve(
        values.reduce(math.min), values.reduce(math.max),
        includeZero: true);
    final plot = _plotRect(size);
    final graphWidth = plot.width;
    if (plot.width <= 0 || plot.height <= 0) return;
    final scale = ChartScale(plot, range.lo, range.hi);

    if (showGrid) {
      final ticks = _ticks(range.lo, range.hi, plot.height);
      _grid(canvas, plot, [for (final t in ticks.values) scale.y(t)]);
    }
    chartPaintBands(canvas, scale, references, primaryColor, labelColor);

    final barSpacing = graphWidth / data.length;
    final barWidth = (barSpacing * 0.7).clamp(10.0, 50.0);
    // Bars grow from zero, or from the nearer end when a fixed range
    // leaves zero outside it.
    final baseY = scale.y(0.0.clamp(range.lo, range.hi));

    for (int i = 0; i < data.length; i++) {
      final barPaint = Paint()
        ..color = colors[i % colors.length]
        ..style = PaintingStyle.fill;

      final valueY = scale.y(data[i].value.clamp(range.lo, range.hi));
      final x = plot.left + barSpacing * i + (barSpacing - barWidth) / 2;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTRB(
            x, math.min(baseY, valueY), x + barWidth, math.max(baseY, valueY)),
        const Radius.circular(4),
      );
      canvas.drawRRect(rect, barPaint);

      if (showLabels) {
        final textPainter = TextPainter(
          text: TextSpan(
            text: chartLabelFor(data[i].value),
            style: TextStyle(
              color: labelColor,
              fontSize: labelStyle.fontSize,
            ),
          ),
          textDirection: TextDirection.ltr,
        );
        textPainter.layout();
        textPainter.paint(
          canvas,
          Offset(x + (barWidth - textPainter.width) / 2,
              math.min(baseY, valueY) - textPainter.height - 4),
        );
      }
    }

    chartPaintLines(canvas, scale, references, primaryColor, labelColor);

    if (showLabels) {
      plotPaintXLabels(
          canvas,
          plot,
          size,
          [
            for (int i = 0; i < data.length; i++)
              plot.left + barSpacing * i + barSpacing / 2,
          ],
          [for (final p in data) p.label],
          labelStyle,
          xAxis.labels,
          xAxis.labelEvery);
    }
  }

  /// Bars grouped by label, one colour per dataset.
  ///
  /// `datasets[].backgroundColor` is the fill the spec declares; the palette
  /// only fills in for a dataset that named no colour.
  void _paintGroupedBarChart(Canvas canvas, Size size) {
    final series = datasets.where((d) => d.data.isNotEmpty).toList();
    if (series.isEmpty) return;
    final groups = series.map((d) => d.data.length).reduce(math.max);

    var dataMin = double.infinity;
    var dataMax = double.negativeInfinity;
    for (final d in series) {
      for (final v in d.data) {
        if (v < dataMin) dataMin = v;
        if (v > dataMax) dataMax = v;
      }
    }
    final range = valueAxis.resolve(dataMin, dataMax, includeZero: true);
    final plot = _plotRect(size);
    final graphWidth = plot.width;
    if (plot.width <= 0 || plot.height <= 0) return;
    final scale = ChartScale(plot, range.lo, range.hi);

    if (showGrid) {
      final ticks = _ticks(range.lo, range.hi, plot.height);
      _grid(canvas, plot, [for (final t in ticks.values) scale.y(t)]);
    }
    chartPaintBands(canvas, scale, references, primaryColor, labelColor);

    final groupWidth = graphWidth / groups;
    final barWidth = (groupWidth * 0.8 / series.length).clamp(2.0, 50.0);
    final baseY = scale.y(0.0.clamp(range.lo, range.hi));

    for (var g = 0; g < groups; g++) {
      final groupLeft = plot.left +
          groupWidth * g +
          (groupWidth - barWidth * series.length) / 2;
      for (var s = 0; s < series.length; s++) {
        final ds = series[s];
        if (g >= ds.data.length) continue;
        final paint = Paint()
          ..color = ds.color ?? colors[s % colors.length]
          ..style = PaintingStyle.fill;
        final valueY = scale.y(ds.data[g].clamp(range.lo, range.hi));
        final left = groupLeft + barWidth * s;
        final rect = RRect.fromRectAndRadius(
          Rect.fromLTRB(left, math.min(baseY, valueY), left + barWidth,
              math.max(baseY, valueY)),
          const Radius.circular(2),
        );
        canvas.drawRRect(rect, paint);
      }
    }

    chartPaintLines(canvas, scale, references, primaryColor, labelColor);

    if (showLabels) {
      plotPaintXLabels(
          canvas,
          plot,
          size,
          [
            for (var g = 0; g < groups; g++)
              plot.left + groupWidth * g + groupWidth / 2,
          ],
          [
            for (var g = 0; g < groups; g++)
              g < dataLabels.length ? dataLabels[g] : '${g + 1}',
          ],
          labelStyle,
          xAxis.labels,
          xAxis.labelEvery);
    }
  }

  void _paintPieChart(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius =
        math.min(size.width, size.height) / 2 - (showLabels ? 40 : 20);

    if (radius <= 0) return;

    final total = data.fold<double>(0, (sum, p) => sum + p.value.abs());
    if (total == 0) return;

    double startAngle = -math.pi / 2;

    for (int i = 0; i < data.length; i++) {
      final sweepAngle = (data[i].value.abs() / total) * 2 * math.pi;
      final color = colors[i % colors.length];

      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.fill;

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle,
        true,
        paint,
      );

      // Slice border = chart background color so adjacent slices read
      // as separated by the surface tone, not a hardcoded white line
      // that disappears against light surfaces / glares against dark.
      final borderPaint = Paint()
        ..color = backgroundColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle,
        true,
        borderPaint,
      );

      if (showLabels && sweepAngle > 0.2) {
        final labelAngle = startAngle + sweepAngle / 2;
        final labelRadius = radius * 0.65;
        final labelX = center.dx + labelRadius * math.cos(labelAngle);
        final labelY = center.dy + labelRadius * math.sin(labelAngle);

        final percentage =
            (data[i].value.abs() / total * 100).toStringAsFixed(0);
        final textPainter = TextPainter(
          text: TextSpan(
            text: '$percentage%',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        );
        textPainter.layout();
        textPainter.paint(
          canvas,
          Offset(
              labelX - textPainter.width / 2, labelY - textPainter.height / 2),
        );
      }

      startAngle += sweepAngle;
    }
  }

  void _paintScatterChart(Canvas canvas, Size size) {
    final plot = _plotRect(size);
    final graphWidth = plot.width;
    final graphHeight = plot.height;
    if (graphWidth <= 0 || graphHeight <= 0) return;

    final xValues = data.map((p) => p.x ?? data.indexOf(p).toDouble()).toList();
    final yValues = data.map((p) => p.y ?? p.value).toList();

    final minX = xValues.reduce(math.min);
    final maxX = xValues.reduce(math.max);
    final minY = yValues.reduce(math.min);
    final maxY = yValues.reduce(math.max);

    final xRange = maxX - minX > 0 ? maxX - minX : 1.0;
    final yRange = maxY - minY > 0 ? maxY - minY : 1.0;

    if (showGrid) {
      _grid(canvas, plot,
          [for (var i = 0; i <= 5; i++) plot.top + plot.height * i / 5]);
    }

    for (int i = 0; i < data.length; i++) {
      final xVal = data[i].x ?? i.toDouble();
      final yVal = data[i].y ?? data[i].value;

      final x = plot.left + ((xVal - minX) / xRange) * graphWidth;
      final y = plot.top + graphHeight - ((yVal - minY) / yRange) * graphHeight;

      final color = colors[i % colors.length];

      final pointPaint = Paint()
        ..color = color
        ..style = PaintingStyle.fill;

      canvas.drawCircle(Offset(x, y), 6, pointPaint);

      final borderPaint = Paint()
        ..color = color.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;

      canvas.drawCircle(Offset(x, y), 8, borderPaint);
    }

    if (showLabels) {
      final textPainter = TextPainter(textDirection: TextDirection.ltr);

      for (int i = 0; i <= 5; i++) {
        final value = minY + (yRange * (5 - i) / 5);
        textPainter.text = TextSpan(
          text: chartLabelFor(value),
          style: _axisText,
        );
        textPainter.layout();
        final y = plot.top + (graphHeight * i / 5) - textPainter.height / 2;
        textPainter.paint(canvas, Offset(plot.left - textPainter.width - 5, y));
      }

      for (int i = 0; i <= 5; i++) {
        final value = minX + (xRange * i / 5);
        textPainter.text = TextSpan(
          text: chartLabelFor(value),
          style: _axisText,
        );
        textPainter.layout();
        final x = plot.left + (graphWidth * i / 5) - textPainter.width / 2;
        textPainter.paint(canvas, Offset(x, plot.bottom + 5));
      }
    }
  }

  /// Donut chart — paints over the rendered pie with a hole in the
  /// centre. Hole radius is 50 % of the pie radius.
  void _paintDonutHole(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outer =
        math.min(size.width, size.height) / 2 - (showLabels ? 40 : 20);
    if (outer <= 0) return;
    final paint = Paint()
      ..color = backgroundColor
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, outer * 0.5, paint);
  }

  /// Polar area — equal angular sweeps; per-slice radius scales with
  /// the data value.
  void _paintPolarChart(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outer =
        math.min(size.width, size.height) / 2 - (showLabels ? 40 : 20);
    if (outer <= 0 || data.isEmpty) return;
    final maxV = data.map((p) => p.value.abs()).fold<double>(0, math.max);
    if (maxV == 0) return;
    final sweep = (2 * math.pi) / data.length;
    var start = -math.pi / 2;
    for (var i = 0; i < data.length; i++) {
      final r = outer * (data[i].value.abs() / maxV);
      final color = colors[i % colors.length];
      final paint = Paint()
        ..color = color.withValues(alpha: 0.8)
        ..style = PaintingStyle.fill;
      canvas.drawArc(Rect.fromCircle(center: center, radius: r), start, sweep,
          true, paint);
      final border = Paint()
        ..color = backgroundColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;
      canvas.drawArc(Rect.fromCircle(center: center, radius: r), start, sweep,
          true, border);
      start += sweep;
    }
  }

  /// Bubble — scatter where each marker's radius is proportional to
  /// the data value (relative to the maximum value in the dataset).
  void _paintBubbleChart(Canvas canvas, Size size) {
    final plot = _plotRect(size);
    final w = plot.width;
    final h = plot.height;
    if (w <= 0 || h <= 0 || data.isEmpty) return;
    final xs = data.map((p) => p.x ?? data.indexOf(p).toDouble()).toList();
    final ys = data.map((p) => p.y ?? p.value).toList();
    final values = data.map((p) => p.value.abs()).toList();
    final minX = xs.reduce(math.min);
    final maxX = xs.reduce(math.max);
    final minY = ys.reduce(math.min);
    final maxY = ys.reduce(math.max);
    final maxV = values.fold<double>(0, math.max);
    final xR = maxX - minX > 0 ? maxX - minX : 1.0;
    final yR = maxY - minY > 0 ? maxY - minY : 1.0;
    if (showGrid) {
      _grid(canvas, plot,
          [for (var i = 0; i <= 5; i++) plot.top + plot.height * i / 5]);
    }
    final maxRadius = math.min(w, h) / 12;
    for (var i = 0; i < data.length; i++) {
      final xV = xs[i];
      final yV = ys[i];
      final r = maxV > 0 ? math.max(4.0, maxRadius * (values[i] / maxV)) : 6.0;
      final cx = plot.left + ((xV - minX) / xR) * w;
      final cy = plot.top + h - ((yV - minY) / yR) * h;
      final fill = Paint()
        ..color = colors[i % colors.length].withValues(alpha: 0.6)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(Offset(cx, cy), r, fill);
      final stroke = Paint()
        ..color = colors[i % colors.length]
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawCircle(Offset(cx, cy), r, stroke);
    }
  }

  /// Always repaints. The painter is rebuilt only when the page state changes,
  /// and a live series usually keeps its length while every value moves — a
  /// comparison of counts and flags kept the old drawing on screen.
  @override
  bool shouldRepaint(_ChartPainter oldDelegate) => true;
}
