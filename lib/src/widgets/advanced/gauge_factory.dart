import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'dart:math' as math;
import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'plot/plot_axis.dart';
import 'plot/plot_measure.dart';
import 'plot/plot_paint.dart';
import 'plot/plot_runtime.dart';

/// Factory for Gauge widgets
class GaugeWidgetFactory extends WidgetFactory {
  /// Keys added by §10.9 for measured values. A gauge that uses none of them
  /// takes the original drawing path unchanged.
  static const measureKeys = [
    'measure',
    'unit',
    'decimals',
    'normal',
    'limits',
    'deadband',
    'setpoint',
    'ticks',
    'quality',
    'timestamp',
    'staleAfter',
    'onLimit',
  ];

  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    if (measureKeys.any((k) => properties[k] != null)) {
      return applyCommonWrappers(
          _buildMeasured(properties, context), properties, context);
    }

    // Extract properties
    final value = context.resolve<num>(properties['value'] ?? 0).toDouble();
    final minValue = numberOf(properties['min'], context) ?? 0.0;
    final maxValue = numberOf(properties['max'], context) ?? 100.0;
    final size = numberOf(properties['size'], context) ?? 200.0;
    final strokeWidth = numberOf(properties['strokeWidth'], context) ?? 10.0;
    // The gauge's background arc ("track") falls back to the theme's
    // divider slot so it stays subtle in both light and dark modes
    // (previously a hardcoded `Colors.grey[300]` that blended with
    // dark surfaces).
    final backgroundColor =
        parseColor(context.resolve(properties['backgroundColor']), context) ??
            context.themeManager.colorOr('outlineVariant', Colors.grey[300]!);
    final valueColor =
        parseColor(context.resolve(properties['valueColor']), context) ??
            context.themeManager.colorOr('primary', Colors.blue);
    final showLabel = boolOf(properties['showLabel'], context) ?? true;
    final labelFormat =
        stringOf(properties['labelFormat'], context) ?? '{value}%';
    final startAngle = numberOf(properties['startAngle'], context) ?? -220.0;
    final sweepAngle = numberOf(properties['sweepAngle'], context) ?? 260.0;
    final segments = _segments(properties, context);

    // Calculate normalized value
    final normalizedValue =
        ((value - minValue) / (maxValue - minValue)).clamp(0.0, 1.0);

    Widget gauge = SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: GaugePainter(
          value: normalizedValue,
          backgroundColor: backgroundColor,
          valueColor: valueColor,
          strokeWidth: strokeWidth,
          startAngle: startAngle,
          sweepAngle: sweepAngle,
          segments: segments,
          minValue: minValue,
          maxValue: maxValue,
        ),
        child: showLabel
            ? Center(
                child: Text(
                  labelFormat.replaceAll('{value}', value.toStringAsFixed(0)),
                  style: TextStyle(
                    fontSize: size * 0.15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              )
            : null,
      ),
    );

    return applyCommonWrappers(gauge, properties, context);
  }

  /// Parse segments: List of {from, to, color}
  List<GaugeSegment> _segments(
      Map<String, dynamic> properties, RenderContext context) {
    final segmentsData = entriesOf(properties['segments'], context);
    final List<GaugeSegment> segments = [];
    if (segmentsData != null) {
      for (final seg in segmentsData) {
        if (seg is Map<String, dynamic>) {
          final from = (seg['from'] as num?)?.toDouble() ?? 0.0;
          final to = (seg['to'] as num?)?.toDouble() ?? 0.0;
          final segColor =
              parseColor(context.resolve(seg['color']), context) ?? Colors.blue;
          segments.add(GaugeSegment(from: from, to: to, color: segColor));
        }
      }
    }
    return segments;
  }

  /// A gauge of a measured value (§10.9 measure keys, §10.2.3–§10.2.5).
  Widget _buildMeasured(
      Map<String, dynamic> properties, RenderContext context) {
    final measure = plotMeasureOf(properties, context);
    final rawValue = context.resolve<Object?>(properties['value']);
    final value = plotNum(rawValue is Map ? rawValue['value'] : rawValue);
    final minValue = measure.min ?? 0.0;
    var maxValue = measure.max ?? 100.0;
    if (maxValue <= minValue) maxValue = minValue + 1;
    final rawTicks = context.resolve<Object?>(properties['ticks']);
    final explicitFormat = stringOf(properties['labelFormat'], context);
    final unit = measure.unit;
    final alarm = plotAlarmColorsOf(context);
    final explicitValueColor =
        parseColor(context.resolve(properties['valueColor']), context);

    return MeasuredGaugeView(
      config: MeasuredGaugeConfig(
        value: value,
        minValue: minValue,
        maxValue: maxValue,
        size: numberOf(properties['size'], context) ?? 200.0,
        strokeWidth: numberOf(properties['strokeWidth'], context) ?? 10.0,
        backgroundColor: parseColor(
                context.resolve(properties['backgroundColor']), context) ??
            context.themeManager.colorOr('outlineVariant', Colors.grey[300]!),
        valueColor: explicitValueColor ??
            context.themeManager.colorOr('primary', Colors.blue),
        explicitValueColor: explicitValueColor,
        showLabel: boolOf(properties['showLabel'], context) ?? true,
        labelFormat:
            explicitFormat ?? (unit != null ? '{value} {unit}' : '{value}%'),
        startAngle: numberOf(properties['startAngle'], context) ?? -220.0,
        sweepAngle: numberOf(properties['sweepAngle'], context) ?? 260.0,
        segments: _segments(properties, context),
        measure: measure,
        format: PlotNumberFormat(decimals: measure.decimals),
        // Without `decimals` or a `measure` the label keeps its original
        // whole-number form.
        wholeNumberLabel: measure.decimals == null &&
            context.resolve<Object?>(properties['measure']) == null,
        setpoint: numberOf(properties['setpoint'], context),
        tickStep: rawTicks is Map ? plotNum(rawTicks['step']) : null,
        tickMinor: rawTicks is Map ? plotNum(rawTicks['minor'])?.round() : null,
        quality: SampleQuality.parse(readEnum(properties['quality'], context)),
        timestamp: plotTime(context.resolve<Object?>(properties['timestamp'])),
        staleAfter: numberOf(properties['staleAfter'], context),
        onLimit: actionOf(properties['onLimit'], context),
        alarm: alarm,
        tickColor:
            context.themeManager.colorOr('onSurfaceVariant', Colors.grey),
        setpointColor: context.themeManager.colorOr('onSurface', Colors.black),
      ),
      context: context,
    );
  }
}

/// Data class for a colored gauge segment
class GaugeSegment {
  final double from;
  final double to;
  final Color color;

  GaugeSegment({required this.from, required this.to, required this.color});

  @override
  bool operator ==(Object other) =>
      other is GaugeSegment &&
      other.from == from &&
      other.to == to &&
      other.color == color;

  @override
  int get hashCode => Object.hash(from, to, color);
}

/// Everything a measured gauge draws, resolved from the document.
class MeasuredGaugeConfig {
  const MeasuredGaugeConfig({
    required this.value,
    required this.minValue,
    required this.maxValue,
    required this.size,
    required this.strokeWidth,
    required this.backgroundColor,
    required this.valueColor,
    required this.explicitValueColor,
    required this.showLabel,
    required this.labelFormat,
    required this.startAngle,
    required this.sweepAngle,
    required this.segments,
    required this.measure,
    required this.format,
    required this.wholeNumberLabel,
    required this.setpoint,
    required this.tickStep,
    required this.tickMinor,
    required this.quality,
    required this.timestamp,
    required this.staleAfter,
    required this.onLimit,
    required this.alarm,
    required this.tickColor,
    required this.setpointColor,
  });

  final double? value;
  final double minValue;
  final double maxValue;
  final double size;
  final double strokeWidth;
  final Color backgroundColor;
  final Color valueColor;
  final Color? explicitValueColor;
  final bool showLabel;
  final String labelFormat;
  final double startAngle;
  final double sweepAngle;
  final List<GaugeSegment> segments;
  final PlotMeasure measure;
  final PlotNumberFormat format;
  final bool wholeNumberLabel;
  final double? setpoint;
  final double? tickStep;
  final int? tickMinor;
  final SampleQuality quality;
  final double? timestamp;
  final double? staleAfter;
  final Map<String, dynamic>? onLimit;
  final PlotAlarmColors alarm;
  final Color tickColor;
  final Color setpointColor;
}

/// A gauge with a measure: keeps the alarm level (with deadband) and the
/// time the reading arrived across rebuilds.
class MeasuredGaugeView extends StatefulWidget {
  const MeasuredGaugeView(
      {super.key, required this.config, required this.context});

  final MeasuredGaugeConfig config;
  final RenderContext context;

  @override
  State<MeasuredGaugeView> createState() => _MeasuredGaugeViewState();
}

class _MeasuredGaugeViewState extends State<MeasuredGaugeView> {
  late final AlarmTracker _tracker;
  double? _receivedAt;
  Timer? _staleTimer;

  @override
  void initState() {
    super.initState();
    final m = widget.config.measure;
    _tracker = AlarmTracker(m.limits, deadband: m.deadband);
    _receivedAt = DateTime.now().millisecondsSinceEpoch.toDouble();
    _feed();
  }

  @override
  void didUpdateWidget(MeasuredGaugeView oldWidget) {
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
    final v = c.value;
    final known = v != null && v.isFinite && c.quality != SampleQuality.bad;
    final level = _tracker.level;
    final hasLimits = !c.measure.limits.isEmpty;
    final range = c.maxValue - c.minValue;
    final normalized = known ? ((v - c.minValue) / range).clamp(0.0, 1.0) : 0.0;

    // With limits and no segments the arc is neutral and turns to the level
    // colour at a limit (§10.9, §10.2.4).
    final arcColor = hasLimits && c.segments.isEmpty
        ? c.alarm.of(level, c.explicitValueColor ?? c.alarm.neutral)
        : c.valueColor;

    final number = !known
        ? '—'
        : (c.wholeNumberLabel ? v.toStringAsFixed(0) : c.format.readout(v));
    // A bad or missing reading shows only `—` (§10.2.5), without the
    // pattern's unit or per-cent sign.
    var text = known
        ? c.labelFormat
            .replaceAll('{value}', number)
            .replaceAll('{unit}', c.measure.unit ?? '')
            .trimRight()
        : '—';
    if (known && c.quality == SampleQuality.uncertain) text = '$text ?';

    final ticks = <GaugeTick>[];
    final step = c.tickStep;
    if (step != null && step > 0) {
      final majors = plotStepTicks(c.minValue, c.maxValue, step);
      for (final t in majors) {
        ticks.add(GaugeTick(t, major: true));
      }
      final minor = c.tickMinor ?? 0;
      if (minor > 0) {
        final sub = step / (minor + 1);
        final first = (c.minValue / step).floor() * step;
        for (var base = first; base < c.maxValue; base += step) {
          for (var k = 1; k <= minor; k++) {
            final t = base + sub * k;
            if (t > c.minValue && t < c.maxValue) {
              ticks.add(GaugeTick(t, major: false));
            }
          }
        }
      }
    }

    final semantics = StringBuffer(
        known ? plotReadoutText(v, c.quality, c.format, c.measure.unit) : '—');
    // The setpoint is read under the host's word for `plot.setpoint` (spec
    // 12 §12.11); a bare second number would read as another value, so with
    // no word it is left out.
    final setpointWord = widget.context.word('plot.setpoint');
    if (c.setpoint != null && setpointWord.isNotEmpty) {
      semantics.write(', $setpointWord ${c.format.readout(c.setpoint!)}');
    }
    // The alarm and stale words are the host's (spec 12 §12.11); with no
    // word the level is read alone and the stale mark is left out.
    final alarmWord = widget.context.word('plot.alarm');
    final staleWord = stale ? widget.context.word('gauge.stale') : '';
    if (level != AlarmLevel.normal) {
      semantics.write(
          alarmWord.isEmpty ? ', ${level.name}' : ', $alarmWord ${level.name}');
    }
    if (staleWord.isNotEmpty) semantics.write(', $staleWord');

    Widget gauge = SizedBox(
      width: c.size,
      height: c.size,
      child: CustomPaint(
        painter: GaugePainter(
          value: normalized,
          backgroundColor: c.backgroundColor,
          valueColor: arcColor,
          strokeWidth: c.strokeWidth,
          startAngle: c.startAngle,
          sweepAngle: c.sweepAngle,
          segments: c.segments,
          minValue: c.minValue,
          maxValue: c.maxValue,
          showValue: known,
          valueAlpha: c.quality == SampleQuality.uncertain ? 0.5 : 1.0,
          normalFrom: c.measure.normalFrom,
          normalTo: c.measure.normalTo,
          normalColor: c.alarm.neutral.withValues(alpha: 0.45),
          limits: [
            for (final l in const [
              AlarmLevel.lowLow,
              AlarmLevel.low,
              AlarmLevel.high,
              AlarmLevel.highHigh,
            ])
              if (c.measure.limits.limitOf(l) != null)
                (value: c.measure.limits.limitOf(l)!, color: c.alarm.of(l)),
          ],
          setpoint: c.setpoint,
          setpointColor: c.setpointColor,
          ticks: ticks,
          tickColor: c.tickColor,
        ),
        child: c.showLabel
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      text,
                      style: TextStyle(
                        fontSize: c.size * 0.15,
                        fontWeight: FontWeight.bold,
                        color: level == AlarmLevel.normal
                            ? null
                            : c.alarm.of(level),
                      ),
                    ),
                    if (staleWord.isNotEmpty)
                      Text(
                        staleWord,
                        style: TextStyle(
                          fontSize: math.max(10, c.size * 0.06),
                          color: c.tickColor,
                        ),
                      ),
                  ],
                ),
              )
            : null,
      ),
    );
    if (stale) gauge = Opacity(opacity: 0.45, child: gauge);
    return Semantics(
      label: semantics.toString(),
      container: true,
      child: ExcludeSemantics(child: gauge),
    );
  }
}

/// A scale mark on the dial.
class GaugeTick {
  const GaugeTick(this.value, {required this.major});

  final double value;
  final bool major;

  @override
  bool operator ==(Object other) =>
      other is GaugeTick && other.value == value && other.major == major;

  @override
  int get hashCode => Object.hash(value, major);
}

/// Paints the dial. Without the measure fields it draws exactly the
/// original gauge.
class GaugePainter extends CustomPainter {
  final double value;
  final Color backgroundColor;
  final Color valueColor;
  final double strokeWidth;
  final double startAngle;
  final double sweepAngle;
  final List<GaugeSegment> segments;
  final double minValue;
  final double maxValue;

  /// False when the reading is bad or missing: no value arc or indicator.
  final bool showValue;
  final double valueAlpha;
  final double? normalFrom;
  final double? normalTo;
  final Color? normalColor;
  final List<({double value, Color color})> limits;
  final double? setpoint;
  final Color? setpointColor;
  final List<GaugeTick> ticks;
  final Color? tickColor;

  GaugePainter({
    required this.value,
    required this.backgroundColor,
    required this.valueColor,
    required this.strokeWidth,
    required this.startAngle,
    required this.sweepAngle,
    required this.segments,
    required this.minValue,
    required this.maxValue,
    this.showValue = true,
    this.valueAlpha = 1.0,
    this.normalFrom,
    this.normalTo,
    this.normalColor,
    this.limits = const [],
    this.setpoint,
    this.setpointColor,
    this.ticks = const [],
    this.tickColor,
  });

  double _fraction(double v) =>
      ((v - minValue) / (maxValue - minValue)).clamp(0.0, 1.0);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - strokeWidth / 2;

    // Draw background arc
    final backgroundPaint = Paint()
      ..color = backgroundColor
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      _degreesToRadians(startAngle),
      _degreesToRadians(sweepAngle),
      false,
      backgroundPaint,
    );

    _paintNormalBand(canvas, center, radius);

    final arcColor = valueAlpha < 1
        ? valueColor.withValues(alpha: valueColor.a * valueAlpha)
        : valueColor;

    if (segments.isNotEmpty) {
      // Draw colored segments
      final range = maxValue - minValue;
      for (final segment in segments) {
        final segStart = ((segment.from - minValue) / range).clamp(0.0, 1.0);
        final segEnd = ((segment.to - minValue) / range).clamp(0.0, 1.0);
        final segPaint = Paint()
          ..color = segment.color
          ..strokeWidth = strokeWidth
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.butt;

        canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius),
          _degreesToRadians(startAngle + sweepAngle * segStart),
          _degreesToRadians(sweepAngle * (segEnd - segStart)),
          false,
          segPaint,
        );
      }

      if (showValue) {
        // Draw value indicator line on top of segments
        final valuePaint = Paint()
          ..color = arcColor
          ..strokeWidth = strokeWidth + 2
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;

        // Draw a small arc at the value position as indicator
        final indicatorSweep = sweepAngle * 0.02;
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius),
          _degreesToRadians(
              startAngle + sweepAngle * value - indicatorSweep / 2),
          _degreesToRadians(indicatorSweep),
          false,
          valuePaint,
        );
      }
    } else if (showValue) {
      // Draw value arc (original behavior)
      final valuePaint = Paint()
        ..color = arcColor
        ..strokeWidth = strokeWidth
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        _degreesToRadians(startAngle),
        _degreesToRadians(sweepAngle * value),
        false,
        valuePaint,
      );
    }

    _paintTicks(canvas, center, radius);
    _paintLimits(canvas, center, radius);
    _paintSetpoint(canvas, center, radius);
  }

  Offset _polar(Offset c, double r, double fraction) {
    final a = _degreesToRadians(startAngle + sweepAngle * fraction);
    return Offset(c.dx + r * math.cos(a), c.dy + r * math.sin(a));
  }

  /// The normal band: a thin muted arc just inside the track.
  void _paintNormalBand(Canvas canvas, Offset center, double radius) {
    final from = normalFrom;
    final to = normalTo;
    final color = normalColor;
    if (from == null || to == null || color == null) return;
    final a = _fraction(math.min(from, to));
    final b = _fraction(math.max(from, to));
    if (b <= a) return;
    final r = radius - strokeWidth / 2 - 3;
    if (r <= 0) return;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: r),
      _degreesToRadians(startAngle + sweepAngle * a),
      _degreesToRadians(sweepAngle * (b - a)),
      false,
      Paint()
        ..color = color
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
  }

  void _paintTicks(Canvas canvas, Offset center, double radius) {
    final color = tickColor;
    if (ticks.isEmpty || color == null) return;
    final inner = radius - strokeWidth / 2 - 6;
    final paint = Paint()
      ..color = color
      ..strokeCap = StrokeCap.butt;
    for (final t in ticks) {
      if (t.value < minValue || t.value > maxValue) continue;
      final f = _fraction(t.value);
      final len = t.major ? 8.0 : 4.0;
      paint.strokeWidth = t.major ? 1.5 : 1.0;
      canvas.drawLine(
          _polar(center, inner, f), _polar(center, inner - len, f), paint);
    }
  }

  /// Limits: a short radial line across the track in the level colour.
  void _paintLimits(Canvas canvas, Offset center, double radius) {
    for (final l in limits) {
      if (l.value < minValue || l.value > maxValue) continue;
      final f = _fraction(l.value);
      canvas.drawLine(
        _polar(center, radius + strokeWidth / 2 + 2, f),
        _polar(center, radius - strokeWidth / 2 - 2, f),
        Paint()
          ..color = l.color
          ..strokeWidth = 2.5,
      );
    }
  }

  /// Setpoint: a triangle outside the track pointing at the target.
  void _paintSetpoint(Canvas canvas, Offset center, double radius) {
    final sp = setpoint;
    final color = setpointColor;
    if (sp == null || color == null) return;
    final f = _fraction(sp);
    final tip = _polar(center, radius + strokeWidth / 2 + 1, f);
    final a = _degreesToRadians(startAngle + sweepAngle * f);
    final outward = Offset(math.cos(a), math.sin(a));
    final side = Offset(-outward.dy, outward.dx);
    final base = tip + outward * 7;
    final path = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(base.dx + side.dx * 4, base.dy + side.dy * 4)
      ..lineTo(base.dx - side.dx * 4, base.dy - side.dy * 4)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  double _degreesToRadians(double degrees) {
    return degrees * (math.pi / 180);
  }

  @override
  bool shouldRepaint(GaugePainter oldDelegate) {
    // Every field that changes a pixel. Segments are compared by content: a
    // live document that recolours or moves its segments keeps their count.
    return oldDelegate.value != value ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.valueColor != valueColor ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.startAngle != startAngle ||
        oldDelegate.sweepAngle != sweepAngle ||
        oldDelegate.minValue != minValue ||
        oldDelegate.maxValue != maxValue ||
        !listEquals(oldDelegate.segments, segments) ||
        oldDelegate.showValue != showValue ||
        oldDelegate.valueAlpha != valueAlpha ||
        oldDelegate.normalFrom != normalFrom ||
        oldDelegate.normalTo != normalTo ||
        oldDelegate.normalColor != normalColor ||
        !listEquals(oldDelegate.limits, limits) ||
        oldDelegate.setpoint != setpoint ||
        oldDelegate.setpointColor != setpointColor ||
        !listEquals(oldDelegate.ticks, ticks) ||
        oldDelegate.tickColor != tickColor;
  }
}
