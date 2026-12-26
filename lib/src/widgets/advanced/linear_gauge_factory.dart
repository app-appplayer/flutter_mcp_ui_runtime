import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'plot/plot_axis.dart';
import 'plot/plot_measure.dart';
import 'plot/plot_paint.dart';
import 'plot/plot_runtime.dart';

/// Factory for `linearGauge` (spec §10.34): a straight scale with a pointer,
/// the analog indicator of a high-performance HMI (ISA-101). Normal readings
/// are neutral; colour appears only at a limit.
class LinearGaugeWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    final measure = plotMeasureOf(properties, context);
    final rawValue = context.resolve<Object?>(properties['value']);
    final value = plotNum(rawValue is Map ? rawValue['value'] : rawValue);
    final lo = measure.min ?? 0.0;
    var hi = measure.max ?? 100.0;
    if (hi <= lo) hi = lo + 1;
    final labelColor =
        parseColor(context.resolve(properties['labelColor']), context) ??
            context.themeManager
                .colorOr('onSurfaceVariant', PlotFallbackColors.grey);

    final config = LinearGaugeConfig(
      value: value,
      min: lo,
      max: hi,
      measure: measure,
      format: PlotNumberFormat(decimals: measure.decimals),
      setpoint: numberOf(properties['setpoint'], context),
      vertical: readEnum(properties['orientation'], context) == 'vertical',
      label: stringOf(properties['label'], context),
      showValue: boolOf(properties['showValue'], context) ?? true,
      showScale: boolOf(properties['showScale'], context) ?? true,
      thickness: math.max(2, numberOf(properties['thickness'], context) ?? 12),
      width: numberOf(properties['width'], context),
      height: numberOf(properties['height'], context),
      quality: SampleQuality.parse(readEnum(properties['quality'], context)),
      timestamp: plotTime(context.resolve<Object?>(properties['timestamp'])),
      staleAfter: numberOf(properties['staleAfter'], context),
      onLimit: actionOf(properties['onLimit'], context),
      alarm: plotAlarmColorsOf(context),
      trackColor: context.themeManager
          .colorOr('surfaceContainerHighest', PlotFallbackColors.grey300),
      pointerColor:
          context.themeManager.colorOr('onSurface', PlotFallbackColors.black87),
      labelColor: labelColor,
      labelSpec: PlotTextSpec.fromRaw(
          context.resolve<Object?>(properties['axisLabel'])),
    );
    return applyCommonWrappers(
        LinearGaugeView(config: config, context: context), properties, context);
  }
}

/// Everything a linear gauge draws, resolved from the document.
class LinearGaugeConfig {
  const LinearGaugeConfig({
    required this.value,
    required this.min,
    required this.max,
    required this.measure,
    required this.format,
    required this.setpoint,
    required this.vertical,
    required this.label,
    required this.showValue,
    required this.showScale,
    required this.thickness,
    required this.width,
    required this.height,
    required this.quality,
    required this.timestamp,
    required this.staleAfter,
    required this.onLimit,
    required this.alarm,
    required this.trackColor,
    required this.pointerColor,
    required this.labelColor,
    required this.labelSpec,
  });

  final double? value;
  final double min;
  final double max;
  final PlotMeasure measure;
  final PlotNumberFormat format;
  final double? setpoint;
  final bool vertical;
  final String? label;
  final bool showValue;
  final bool showScale;
  final double thickness;
  final double? width;
  final double? height;
  final SampleQuality quality;
  final double? timestamp;
  final double? staleAfter;
  final Map<String, dynamic>? onLimit;
  final PlotAlarmColors alarm;
  final Color trackColor;
  final Color pointerColor;
  final Color labelColor;
  final PlotTextSpec labelSpec;
}

/// The gauge. Its State keeps the alarm level, so the deadband holds across
/// rebuilds of the page, and the time the reading arrived for staleness.
class LinearGaugeView extends StatefulWidget {
  const LinearGaugeView(
      {super.key, required this.config, required this.context});

  final LinearGaugeConfig config;
  final RenderContext context;

  @override
  State<LinearGaugeView> createState() => LinearGaugeViewState();
}

class LinearGaugeViewState extends State<LinearGaugeView> {
  late final AlarmTracker _tracker;
  double? _receivedAt;
  Timer? _staleTimer;

  /// The current alarm level.
  @visibleForTesting
  AlarmLevel get level => _tracker.level;

  @override
  void initState() {
    super.initState();
    final m = widget.config.measure;
    _tracker = AlarmTracker(m.limits, deadband: m.deadband);
    _receivedAt = DateTime.now().millisecondsSinceEpoch.toDouble();
    _feed();
  }

  @override
  void didUpdateWidget(LinearGaugeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final m = widget.config.measure;
    _tracker
      ..limits = m.limits
      ..deadband = m.deadband;
    if (oldWidget.config.value != widget.config.value ||
        oldWidget.config.quality != widget.config.quality) {
      _receivedAt = DateTime.now().millisecondsSinceEpoch.toDouble();
    }
    _feed();
  }

  void _feed() {
    final c = widget.config;
    final v = c.value;
    if (v == null || !v.isFinite || c.quality == SampleQuality.bad) return;
    final previous = _tracker.level;
    final level = _tracker.update(v);
    if (level != previous) {
      plotFireLimit(widget.context, c.onLimit, level, previous, v);
    }
  }

  @override
  void dispose() {
    _staleTimer?.cancel();
    super.dispose();
  }

  bool _stale() {
    final c = widget.config;
    final left = plotSecondsUntilStale(
        c.timestamp ?? _receivedAt, c.staleAfter, DateTime.now());
    _staleTimer?.cancel();
    _staleTimer = null;
    if (left == null) return false;
    if (left <= 0) return true;
    _staleTimer = Timer(Duration(milliseconds: (left * 1000).ceil() + 1), () {
      if (mounted) setState(() {});
    });
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.config;
    final stale = _stale();
    final level = _tracker.level;
    final readout =
        plotReadoutText(c.value, c.quality, c.format, c.measure.unit);
    final levelColor = level == AlarmLevel.normal ? null : c.alarm.of(level);
    final style = plotLabelStyleOf(context, c.labelSpec, c.labelColor);

    // The stale mark is the host's word (spec 12 §12.11); with none the
    // reading stands without it.
    final staleWord = stale ? widget.context.word('gauge.stale') : '';

    final header = <Widget>[
      if (c.label != null)
        Text(
          c.label!,
          style: TextStyle(color: c.labelColor, fontSize: 13),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      if (c.showValue)
        Text(
          readout,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: levelColor,
          ),
          maxLines: 1,
        ),
      if (staleWord.isNotEmpty)
        Text(staleWord, style: TextStyle(color: c.labelColor, fontSize: 11)),
    ];

    final painter = LinearGaugePainter(
      value: c.value,
      min: c.min,
      max: c.max,
      quality: c.quality,
      level: level,
      vertical: c.vertical,
      thickness: c.thickness,
      normalFrom: c.measure.normalFrom,
      normalTo: c.measure.normalTo,
      limits: c.measure.limits,
      setpoint: c.setpoint,
      showScale: c.showScale,
      format: c.format,
      alarm: c.alarm,
      trackColor: c.trackColor,
      pointerColor: c.pointerColor,
      style: style,
    );
    final extent = painter.crossExtent();

    Widget body;
    if (c.vertical) {
      final h = c.height ?? 200.0;
      body = SizedBox(
        width: c.width,
        height: h,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ...header,
            if (header.isNotEmpty) const SizedBox(height: 4),
            Expanded(
              child: SizedBox(
                width: extent,
                child: CustomPaint(painter: painter),
              ),
            ),
          ],
        ),
      );
    } else {
      // Without `width` the gauge fills its parent's width; an unbounded
      // parent (a row) gets a fixed 240.
      final column = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header.isNotEmpty)
            Row(
              children: [
                if (c.label != null) Flexible(child: header.first),
                const Spacer(),
                ...header
                    .skip(c.label != null ? 1 : 0)
                    .expand((w) => [const SizedBox(width: 6), w]),
              ],
            ),
          if (header.isNotEmpty) const SizedBox(height: 4),
          SizedBox(height: extent, child: CustomPaint(painter: painter)),
        ],
      );
      body = LayoutBuilder(
        builder: (_, constraints) => SizedBox(
          width: c.width ??
              (constraints.maxWidth.isFinite ? constraints.maxWidth : 240.0),
          height: c.height,
          child: column,
        ),
      );
    }
    if (stale) body = Opacity(opacity: 0.45, child: body);

    final sem = StringBuffer();
    if (c.label != null) sem.write('${c.label}: ');
    sem.write(readout);
    // The setpoint is read under the host's word for `plot.setpoint` (spec
    // 12 §12.11); a bare second number would read as another value, so with
    // no word it is left out.
    final setpointWord = widget.context.word('plot.setpoint');
    if (c.setpoint != null && setpointWord.isNotEmpty) {
      sem.write(', $setpointWord ${c.format.readout(c.setpoint!)}');
    }
    final alarmWord = widget.context.word('plot.alarm');
    if (level != AlarmLevel.normal) {
      sem.write(
          alarmWord.isEmpty ? ', ${level.name}' : ', $alarmWord ${level.name}');
    }
    if (staleWord.isNotEmpty) sem.write(', $staleWord');
    return Semantics(
      container: true,
      label: sem.toString(),
      child: ExcludeSemantics(child: body),
    );
  }
}

/// Paints the scale, normal band, limit marks, setpoint and pointer.
class LinearGaugePainter extends CustomPainter {
  LinearGaugePainter({
    required this.value,
    required this.min,
    required this.max,
    required this.quality,
    required this.level,
    required this.vertical,
    required this.thickness,
    required this.normalFrom,
    required this.normalTo,
    required this.limits,
    required this.setpoint,
    required this.showScale,
    required this.format,
    required this.alarm,
    required this.trackColor,
    required this.pointerColor,
    required this.style,
  });

  final double? value;
  final double min;
  final double max;
  final SampleQuality quality;
  final AlarmLevel level;
  final bool vertical;
  final double thickness;
  final double? normalFrom;
  final double? normalTo;
  final PlotLimits limits;
  final double? setpoint;
  final bool showScale;
  final PlotNumberFormat format;
  final PlotAlarmColors alarm;
  final Color trackColor;
  final Color pointerColor;
  final PlotLabelStyle style;

  static const double _pointer = 7;

  double get _labelHeight => style.measure('0').height;

  /// Size across the bar: pointer room, the bar, ticks and scale labels.
  double crossExtent() {
    final labels = showScale
        ? (vertical
            ? math.max(style.measure(format.tick(max, null)).width,
                    style.measure(format.tick(min, null)).width) +
                12
            : _labelHeight + 6)
        : 0.0;
    return _pointer + thickness + 4 + labels;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final length = vertical ? size.height : size.width;
    if (length <= 0) return;
    // Room at the ends for half a label so end labels are not cut.
    final inset = showScale
        ? (vertical
            ? _labelHeight / 2
            : math.max(style.measure(format.tick(min, null)).width,
                    style.measure(format.tick(max, null)).width) /
                2)
        : _pointer;
    final start = math.min(inset, length / 4);
    final end = length - start;
    // Pixel position along the bar; vertical grows upward.
    final scale = vertical
        ? PlotScale1D(min, max, end, start)
        : PlotScale1D(min, max, start, end);
    double pos(double v) => scale.map(v.clamp(min, max));

    Rect along(double a, double b, double crossFrom, double crossTo) => vertical
        ? Rect.fromLTRB(crossFrom, math.min(a, b), crossTo, math.max(a, b))
        : Rect.fromLTRB(math.min(a, b), crossFrom, math.max(a, b), crossTo);

    const barFrom = _pointer;
    final barTo = _pointer + thickness;

    // Track.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          along(start, end, barFrom, barTo), const Radius.circular(2)),
      Paint()..color = trackColor,
    );

    // Normal band, muted.
    final nf = normalFrom;
    final nt = normalTo;
    if (nf != null && nt != null) {
      canvas.drawRect(
        along(pos(math.min(nf, nt)), pos(math.max(nf, nt)), barFrom + 2,
            barTo - 2),
        Paint()..color = alarm.neutral.withValues(alpha: 0.35),
      );
    }

    // Limits: marks across the bar in their level colour.
    for (final l in const [
      AlarmLevel.lowLow,
      AlarmLevel.low,
      AlarmLevel.high,
      AlarmLevel.highHigh,
    ]) {
      final v = limits.limitOf(l);
      if (v == null || v < min || v > max) continue;
      final p = pos(v);
      final paint = Paint()
        ..color = alarm.of(l)
        ..strokeWidth = 2.5;
      canvas.drawLine(_pt(p, barFrom - 2), _pt(p, barTo + 2), paint);
    }

    // Scale ticks and labels.
    if (showScale) {
      final ticks = PlotAxisSpec(format: format)
          .tickValues(min, max, legacyEqual: false, lengthPx: length * 0.6);
      final tickPaint = Paint()
        ..color = style.color
        ..strokeWidth = 1;
      final painters = [
        for (final t in ticks.values) style.layout(format.tick(t, ticks.step)),
      ];
      final centres = [for (final t in ticks.values) pos(t)];
      final keep = vertical
          ? [for (var i = 0; i < centres.length; i++) i]
          : plotVisibleLabels(centres, [for (final p in painters) p.width],
              PlotLabelMode.auto, null);
      for (var i = 0; i < centres.length; i++) {
        canvas.drawLine(
            _pt(centres[i], barTo), _pt(centres[i], barTo + 4), tickPaint);
      }
      for (final i in keep) {
        final p = painters[i];
        final c = centres[i];
        final offset = vertical
            ? Offset(barTo + 7, c - p.height / 2)
            : Offset(c - p.width / 2, barTo + 5);
        p.paint(canvas, offset);
      }
    }

    // Setpoint: an open diamond on the bar.
    final sp = setpoint;
    if (sp != null) {
      final p = pos(sp);
      final mid = (barFrom + barTo) / 2;
      final r = math.min(thickness / 2 + 1, 6.0);
      final path = Path()
        ..moveTo(_pt(p, mid - r).dx, _pt(p, mid - r).dy)
        ..lineTo(_pt(p + r, mid).dx, _pt(p + r, mid).dy)
        ..lineTo(_pt(p, mid + r).dx, _pt(p, mid + r).dy)
        ..lineTo(_pt(p - r, mid).dx, _pt(p - r, mid).dy)
        ..close();
      canvas.drawPath(
          path,
          Paint()
            ..color = pointerColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5);
    }

    // Pointer: a triangle above the bar and a line across it. Neutral when
    // normal, the level colour at a limit; hollow when uncertain; none when
    // bad.
    final v = value;
    if (v != null && v.isFinite && quality != SampleQuality.bad) {
      final p = pos(v);
      final color = alarm.of(level, pointerColor);
      final tri = Path()
        ..moveTo(_pt(p, barFrom).dx, _pt(p, barFrom).dy)
        ..lineTo(_pt(p - _pointer * 0.7, 0).dx, _pt(p - _pointer * 0.7, 0).dy)
        ..lineTo(_pt(p + _pointer * 0.7, 0).dx, _pt(p + _pointer * 0.7, 0).dy)
        ..close();
      final uncertain = quality == SampleQuality.uncertain;
      canvas.drawPath(
          tri,
          Paint()
            ..color = color
            ..style = uncertain ? PaintingStyle.stroke : PaintingStyle.fill
            ..strokeWidth = 1.5);
      canvas.drawLine(
          _pt(p, barFrom),
          _pt(p, barTo),
          Paint()
            ..color = color
            ..strokeWidth = uncertain ? 1.5 : 3);
      // A value off the scale is marked at the end it left (§10.2.6).
      if (v > max || v < min) {
        final atEnd = pos(v > max ? max : min);
        final dir = (v > max) != vertical ? 1.0 : -1.0;
        final mid = (barFrom + barTo) / 2;
        final arrow = Path()
          ..moveTo(_pt(atEnd + dir * 5, mid).dx, _pt(atEnd + dir * 5, mid).dy)
          ..lineTo(_pt(atEnd, mid - 4).dx, _pt(atEnd, mid - 4).dy)
          ..lineTo(_pt(atEnd, mid + 4).dx, _pt(atEnd, mid + 4).dy)
          ..close();
        canvas.drawPath(arrow, Paint()..color = color);
      }
    }
  }

  /// A point at [along] on the scale axis and [cross] across it.
  Offset _pt(double along, double cross) =>
      vertical ? Offset(cross, along) : Offset(along, cross);

  @override
  bool shouldRepaint(LinearGaugePainter old) =>
      old.value != value ||
      old.min != min ||
      old.max != max ||
      old.quality != quality ||
      old.level != level ||
      old.vertical != vertical ||
      old.thickness != thickness ||
      old.normalFrom != normalFrom ||
      old.normalTo != normalTo ||
      old.limits.lowLow != limits.lowLow ||
      old.limits.low != limits.low ||
      old.limits.high != limits.high ||
      old.limits.highHigh != limits.highHigh ||
      old.setpoint != setpoint ||
      old.showScale != showScale ||
      old.format.decimals != format.decimals ||
      old.format.si != format.si ||
      old.format.grouping != format.grouping ||
      old.trackColor != trackColor ||
      old.pointerColor != pointerColor ||
      old.style.color != style.color ||
      old.style.fontSize != style.fontSize ||
      old.alarm.warning != alarm.warning ||
      old.alarm.error != alarm.error ||
      old.alarm.neutral != alarm.neutral;
}
