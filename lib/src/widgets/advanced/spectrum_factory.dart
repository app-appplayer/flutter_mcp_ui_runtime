import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'chart_plot.dart';
import 'plot/plot_axis.dart';
import 'plot/plot_fft.dart';
import 'plot/plot_paint.dart';
import 'plot/plot_reduce.dart';
import 'plot/plot_runtime.dart';

/// Factory for `spectrum` (spec §10.36): magnitude against frequency, with
/// an optional waterfall of recent spectra.
class SpectrumWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    Object? r(String key) => context.resolve<Object?>(properties[key]);

    List<double>? numbers(Object? raw) {
      if (raw is! List) return null;
      return [for (final e in raw) plotNum(e) ?? double.nan];
    }

    final rawRange = r('colorRange');
    final labelSpec = PlotTextSpec.fromRaw(r('axisLabel'));
    final labelColor = parseColor(r('labelColor'), context) ??
        context.themeManager
            .colorOr('onSurfaceVariant', PlotFallbackColors.grey);
    final primary =
        context.themeManager.colorOr('primary', PlotFallbackColors.blue);
    final view = readEnum(properties['view'], context);
    final rows = numberOf(properties['waterfallRows'], context);
    final peaks = numberOf(properties['peaks'], context);
    final averaging = numberOf(properties['averaging'], context);
    final reference = numberOf(properties['reference'], context);

    final config = SpectrumConfig(
      samples: numbers(r('samples')),
      sampleRate: numberOf(properties['sampleRate'], context),
      bins: numbers(r('bins')),
      binWidth: numberOf(properties['binWidth'], context),
      window: SpectrumWindow.parse(readEnum(properties['window'], context)),
      db: switch (readEnum(properties['magnitude'], context)) {
        'linear' => false,
        'db' || _ => true,
      },
      reference: reference != null && reference > 0 ? reference : 1,
      averaging: averaging != null && averaging >= 1 ? averaging.round() : 1,
      xAxis: PlotAxisSpec.fromMap(r('xAxis')),
      yAxis: PlotAxisSpec.fromMap(r('yAxis')),
      peaks: peaks != null && peaks > 0 ? peaks.round() : 0,
      view: view == 'waterfall' || view == 'both' ? view! : 'spectrum',
      waterfallRows: rows != null && rows >= 1 ? rows.round() : 60,
      lowColor: (rawRange is Map
              ? parseColor(context.resolve(rawRange['low']), context)
              : null) ??
          context.themeManager
              .colorOr('surfaceContainerHighest', PlotFallbackColors.grey300),
      highColor: (rawRange is Map
              ? parseColor(context.resolve(rawRange['high']), context)
              : null) ??
          primary,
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
      lineColor: parseColor(r('color'), context) ?? primary,
      peakColor:
          context.themeManager.colorOr('onSurface', PlotFallbackColors.black87),
      width: numberOf(properties['width'], context),
      height: numberOf(properties['height'], context) ?? 240,
      summaryTo: stringOf(properties['summaryTo'], context),
      title: stringOf(properties['label'], context) ??
          stringOf(properties['title'], context),
    );
    return applyCommonWrappers(
        SpectrumView(config: config, context: context), properties, context);
  }
}

/// Everything a spectrum draws, resolved from the document.
class SpectrumConfig {
  const SpectrumConfig({
    required this.samples,
    required this.sampleRate,
    required this.bins,
    required this.binWidth,
    required this.window,
    required this.db,
    required this.reference,
    required this.averaging,
    required this.xAxis,
    required this.yAxis,
    required this.peaks,
    required this.view,
    required this.waterfallRows,
    required this.lowColor,
    required this.highColor,
    required this.padding,
    required this.labelSpec,
    required this.labelColor,
    required this.showGrid,
    required this.gridColor,
    required this.lineColor,
    required this.peakColor,
    required this.width,
    required this.height,
    required this.summaryTo,
    required this.title,
  });

  final List<double>? samples;
  final double? sampleRate;
  final List<double>? bins;
  final double? binWidth;
  final SpectrumWindow window;
  final bool db;
  final double reference;
  final int averaging;
  final PlotAxisSpec xAxis;
  final PlotAxisSpec yAxis;
  final int peaks;
  final String view;
  final int waterfallRows;
  final Color lowColor;
  final Color highColor;
  final PlotPaddingSpec padding;
  final PlotTextSpec labelSpec;
  final Color labelColor;
  final bool showGrid;
  final Color gridColor;
  final Color lineColor;
  final Color peakColor;
  final double? width;
  final double height;
  final String? summaryTo;
  final String? title;

  /// The input block that makes one spectrum: `bins` when given, else
  /// `samples` with a sample rate.
  bool get usesBins => bins != null && binWidth != null && binWidth! > 0;
}

/// One block's magnitudes with the width of a bin.
class SpectrumBlock {
  const SpectrumBlock(this.magnitudes, this.binWidth);

  /// Linear magnitudes from 0 Hz.
  final List<double> magnitudes;
  final double binWidth;
}

/// The spectrum of a config's input block, or null when it has none.
SpectrumBlock? spectrumOf(SpectrumConfig c) {
  if (c.usesBins) {
    final b = c.bins!;
    if (b.isEmpty) return null;
    return SpectrumBlock(
        [for (final v in b) v.isFinite ? v.abs() : 0.0], c.binWidth!);
  }
  final s = c.samples;
  final fs = c.sampleRate;
  if (s == null || s.isEmpty || fs == null || fs <= 0) return null;
  final mags = plotMagnitudeSpectrum(s, c.window);
  return SpectrumBlock(mags, fs / plotNextPow2(s.length));
}

/// A labelled peak.
typedef SpectrumPeak = ({double frequency, double magnitude});

/// The view. Its State keeps the averaged spectrum and the waterfall history
/// across rebuilds.
class SpectrumView extends StatefulWidget {
  const SpectrumView({super.key, required this.config, required this.context});

  final SpectrumConfig config;
  final RenderContext context;

  @override
  State<SpectrumView> createState() => SpectrumViewState();
}

class SpectrumViewState extends State<SpectrumView> {
  List<double>? _average;
  double _binWidth = 1;
  final List<List<double>> _rows = [];
  List<double>? _lastInput;
  final PlotSummaryWriter _summary = PlotSummaryWriter();

  /// Spectra kept for the waterfall, newest first.
  @visibleForTesting
  int get rowCount => _rows.length;

  /// The averaged linear magnitudes.
  @visibleForTesting
  List<double>? get averaged => _average;

  /// Hz per bin of the current spectrum.
  @visibleForTesting
  double get binWidth => _binWidth;

  @override
  void initState() {
    super.initState();
    _ingest();
  }

  @override
  void didUpdateWidget(SpectrumView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _ingest();
  }

  @override
  void dispose() {
    _summary.dispose();
    super.dispose();
  }

  static bool _same(List<double>? a, List<double>? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x != y && !(x.isNaN && y.isNaN)) return false;
    }
    return true;
  }

  /// Takes a new block: the same input again is not a new block.
  void _ingest() {
    final c = widget.config;
    final input = c.usesBins ? c.bins : c.samples;
    if (_same(input, _lastInput) && _average != null) {
      _trimRows();
      return;
    }
    _lastInput = input == null ? null : List.of(input);
    final block = spectrumOf(c);
    if (block == null) return;
    final avg = _average;
    if (avg == null ||
        avg.length != block.magnitudes.length ||
        _binWidth != block.binWidth) {
      _average = List.of(block.magnitudes);
      _rows.clear();
    } else {
      // Exponential average over `averaging` blocks.
      final k = 1 / c.averaging;
      for (var i = 0; i < avg.length; i++) {
        avg[i] += (block.magnitudes[i] - avg[i]) * k;
      }
    }
    _binWidth = block.binWidth;
    _rows.insert(0, List.of(_average!));
    _trimRows();
  }

  void _trimRows() {
    final max = widget.config.waterfallRows;
    if (_rows.length > max) _rows.removeRange(max, _rows.length);
  }

  double _display(double v) {
    final c = widget.config;
    return c.db ? plotDb(v, c.reference) : v;
  }

  List<SpectrumPeak> _peaks(int count) {
    final avg = _average;
    if (avg == null || count <= 0) return const [];
    return [
      for (final i in plotSpectrumPeaks(avg, count))
        (frequency: i * _binWidth, magnitude: _display(avg[i])),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.config;
    final style = plotLabelStyleOf(context, c.labelSpec, c.labelColor);
    final labelled = _peaks(c.peaks);
    // The summary lists the labelled peaks, or the highest one when none
    // are labelled.
    final summaryPeaks = c.peaks > 0 ? labelled : _peaks(1);
    _summary.write(widget.context, c.summaryTo, {
      'peaks': [
        for (final p in summaryPeaks)
          {'frequency': p.frequency, 'magnitude': p.magnitude},
      ],
    });

    final unit = c.db ? 'dB' : (c.yAxis.unit ?? '');
    // The name is the document's title, else the host's word for
    // `a11y.spectrum` (spec 12 §12.11); with neither the summary carries the
    // peaks alone.
    final name = c.title ?? widget.context.word('a11y.spectrum');
    // A peak is introduced by the host's word for `plot.peak`; with no word
    // its frequency and magnitude are read alone.
    final peakWord = widget.context.word('plot.peak');
    final sem = [
      if (name.isNotEmpty) name,
      for (final p in summaryPeaks)
        '${peakWord.isEmpty ? '' : '$peakWord '}'
            '${c.xAxis.format.readout(p.frequency)} Hz, '
            '${c.yAxis.format.readout(p.magnitude)}'
            '${unit.isEmpty ? '' : ' $unit'}',
    ].join('. ');

    final avg = _average;
    final plot = LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth.isFinite ? box.maxWidth : 300,
          box.maxHeight.isFinite ? box.maxHeight : c.height);
      return CustomPaint(
        size: size,
        painter: SpectrumPainter(
          config: c,
          style: style,
          display: avg == null ? const [] : [for (final v in avg) _display(v)],
          rows: [
            for (final row in _rows) [for (final v in row) _display(v)],
          ],
          binWidth: _binWidth,
          peaks: labelled,
          peakUnit: unit,
        ),
      );
    });

    return Semantics(
      container: true,
      label: sem.isEmpty ? null : sem,
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (_, box) => SizedBox(
            width: c.width ?? (box.maxWidth.isFinite ? box.maxWidth : 300.0),
            height: c.height,
            child: plot,
          ),
        ),
      ),
    );
  }
}

/// Paints the spectrum line, the waterfall, peaks and axes.
class SpectrumPainter extends CustomPainter {
  SpectrumPainter({
    required this.config,
    required this.style,
    required this.display,
    required this.rows,
    required this.binWidth,
    required this.peaks,
    required this.peakUnit,
  });

  final SpectrumConfig config;
  final PlotLabelStyle style;

  /// Magnitudes in display units (dB or linear), from 0 Hz.
  final List<double> display;

  /// Waterfall rows in display units, newest first.
  final List<List<double>> rows;
  final double binWidth;
  final List<SpectrumPeak> peaks;
  final String peakUnit;

  /// The floor `plotDb` writes for a zero magnitude: no signal, so it does
  /// not set the automatic range.
  static const _dbFloor = -200.0;

  ({double lo, double hi}) _yRange() {
    var lo = double.infinity;
    var hi = double.negativeInfinity;
    final c = config;
    for (final v in display) {
      if (!v.isFinite || (c.db && v <= _dbFloor)) continue;
      if (c.yAxis.isLog && v <= 0) continue;
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    if (!lo.isFinite) {
      lo = c.db ? -100 : 0;
      hi = c.db ? 0 : 1;
    }
    return c.yAxis.resolve(lo, hi, includeZero: !c.db && !c.yAxis.isLog);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final c = config;
    if (display.isEmpty) return;
    final n = display.length;
    final fMax = (n - 1) * binWidth;
    final xr = c.xAxis.resolve(c.xAxis.isLog ? binWidth : 0, fMax);
    final yr = _yRange();
    final showSpectrum = c.view != 'waterfall';
    final showWaterfall = c.view != 'spectrum';

    final labelH = style.measure('0').height;
    final yt = c.yAxis.tickValues(yr.lo, yr.hi,
        legacyEqual: false,
        lengthPx: math.max(
            1,
            (size.height - labelH * 2) *
                (showWaterfall && showSpectrum ? 0.6 : 1)));
    final showY = showSpectrum && c.yAxis.labels != PlotLabelMode.none;
    final showX = c.xAxis.labels != PlotLabelMode.none;
    final xt0 = c.xAxis.tickValues(xr.lo, xr.hi,
        legacyEqual: false, lengthPx: size.width * 0.8);
    final needed = plotAutoInsets(
      style: style,
      yLabels: showY
          ? [for (final t in yt.values) c.yAxis.tickLabel(t, yt.step)]
          : const [],
      xLabels: showX,
      lastXLabel: showX && xt0.values.isNotEmpty
          ? c.xAxis.tickLabel(xt0.values.last, xt0.step)
          : null,
    );
    final insets = plotClampInsets(c.padding.resolve(needed, needed), size);
    final area = Rect.fromLTRB(insets.left, insets.top,
        size.width - insets.right, size.height - insets.bottom);
    if (area.width <= 0 || area.height <= 0) return;

    Rect? spectrumRect;
    Rect? waterfallRect;
    if (showSpectrum && showWaterfall) {
      final split = area.top + area.height * 0.6;
      spectrumRect = Rect.fromLTRB(area.left, area.top, area.right, split - 3);
      waterfallRect =
          Rect.fromLTRB(area.left, split + 3, area.right, area.bottom);
    } else if (showSpectrum) {
      spectrumRect = area;
    } else {
      waterfallRect = area;
    }

    final x =
        PlotScale1D(xr.lo, xr.hi, area.left, area.right, log: c.xAxis.isLog);
    final xt = c.xAxis
        .tickValues(xr.lo, xr.hi, legacyEqual: false, lengthPx: area.width);
    final xs = [for (final t in xt.values) x.map(t)];

    if (spectrumRect != null) {
      _paintSpectrum(canvas, spectrumRect, x, yr, yt.values, xs);
      if (showY) {
        final y = PlotScale1D(
            yr.lo, yr.hi, spectrumRect.bottom, spectrumRect.top,
            log: c.yAxis.isLog);
        plotPaintYLabels(canvas, spectrumRect, yt.values, y.map,
            (t) => c.yAxis.tickLabel(t, yt.step), style);
      }
    }
    if (waterfallRect != null) {
      _paintWaterfall(canvas, waterfallRect, x, yr);
    }
    if (showX) {
      plotPaintXLabels(
          canvas,
          area,
          size,
          xs,
          [for (final t in xt.values) c.xAxis.tickLabel(t, xt.step)],
          style,
          c.xAxis.labels,
          c.xAxis.labelEvery);
    }
  }

  void _paintSpectrum(Canvas canvas, Rect plot, PlotScale1D x,
      ({double lo, double hi}) yr, List<double> yTicks, List<double> xs) {
    final c = config;
    final y =
        PlotScale1D(yr.lo, yr.hi, plot.bottom, plot.top, log: c.yAxis.isLog);
    if (c.showGrid) {
      plotPaintGrid(
          canvas, plot, [for (final t in yTicks) y.map(t)], xs, c.gridColor);
    }
    final n = display.length;
    double px(int i) => x.map(i * binWidth);
    double py(int i) {
      final v = display[i];
      final m = y.map(v.clamp(yr.lo, yr.hi));
      return m;
    }

    // Bins that cannot be placed (0 Hz on a log axis) are left out.
    final first = c.xAxis.isLog ? 1 : 0;
    final count = n - first;
    if (count <= 0) return;
    final keep = count > plot.width
        ? plotReduceMinMax(count, (i) => px(i + first), (i) {
            final v = display[i + first];
            return v.isFinite ? v : double.nan;
          })
        : [for (var i = 0; i < count; i++) i];
    final pts = <Offset>[
      for (final k in keep)
        if (px(k + first).isFinite && py(k + first).isFinite)
          Offset(px(k + first), py(k + first)),
    ];
    if (pts.isEmpty) return;
    canvas.save();
    canvas.clipRect(plot);
    canvas.drawPath(
        chartFillPath(pts, ChartCurve.linear, plot.bottom),
        Paint()
          ..color = c.lineColor.withValues(alpha: 0.15)
          ..style = PaintingStyle.fill);
    canvas.drawPath(
        chartLinePath(pts, ChartCurve.linear),
        Paint()
          ..color = c.lineColor
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round);
    canvas.restore();

    for (final p in peaks) {
      final ox = x.map(p.frequency);
      final oy = y.map(p.magnitude.clamp(yr.lo, yr.hi));
      if (!ox.isFinite || !oy.isFinite) continue;
      canvas.drawCircle(Offset(ox, oy), 3, Paint()..color = c.peakColor);
      final f = style.layout('${c.xAxis.format.readout(p.frequency)} Hz',
          color: c.peakColor);
      final m = style.layout(
          '${c.yAxis.format.readout(p.magnitude)}'
          '${peakUnit.isEmpty ? '' : ' $peakUnit'}',
          color: c.peakColor);
      final w = math.max(f.width, m.width);
      final double left = (ox - w / 2)
          .clamp(plot.left, math.max(plot.left, plot.right - w))
          .toDouble();
      var top = oy - 5 - f.height - m.height;
      if (top < plot.top) top = oy + 5;
      f.paint(canvas, Offset(left, top));
      m.paint(canvas, Offset(left, top + f.height));
    }
  }

  void _paintWaterfall(
      Canvas canvas, Rect plot, PlotScale1D x, ({double lo, double hi}) yr) {
    final c = config;
    if (rows.isEmpty) return;
    final rowH = plot.height / c.waterfallRows;
    final span = yr.hi - yr.lo;
    final paint = Paint()..style = PaintingStyle.fill;
    final width = plot.width.floor();
    for (var r = 0; r < rows.length && r < c.waterfallRows; r++) {
      final row = rows[r];
      final top = plot.top + r * rowH;
      Color? runColor;
      var runStart = plot.left;
      for (var col = 0; col <= width; col++) {
        Color? colour;
        if (col < width) {
          final f0 = x.invert(plot.left + col);
          final f1 = x.invert(plot.left + col + 1);
          // The bins whose span (centre ± half a bin) the column covers.
          var a = (math.min(f0, f1) / binWidth).round();
          var b = (math.max(f0, f1) / binWidth).round();
          a = a.clamp(0, row.length - 1);
          b = b.clamp(0, row.length - 1);
          var v = double.negativeInfinity;
          for (var i = a; i <= b; i++) {
            if (row[i].isFinite) v = math.max(v, row[i]);
          }
          final t = span <= 0 || !v.isFinite
              ? 0.0
              : ((v - yr.lo) / span).clamp(0.0, 1.0);
          colour = Color.lerp(c.lowColor, c.highColor, t);
        }
        if (colour != runColor || col == width) {
          if (runColor != null) {
            paint.color = runColor;
            canvas.drawRect(
                Rect.fromLTRB(runStart, top, plot.left + col, top + rowH + 0.5),
                paint);
          }
          runColor = colour;
          runStart = plot.left + col;
        }
      }
    }
  }

  @override
  bool shouldRepaint(SpectrumPainter old) => true;
}
