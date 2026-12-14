import 'dart:math' as math;

/// Axis rules shared by every plotting widget (spec §10.2.2): tick steps,
/// scale type and number format. Pure functions over numbers, so the
/// conformance vectors in `conformance/plot.yaml` test them directly.

/// Value scale of an axis.
enum PlotScaleType {
  linear,
  log;

  static PlotScaleType? parse(Object? raw) => switch (raw) {
        'linear' => PlotScaleType.linear,
        'log' => PlotScaleType.log,
        _ => null,
      };
}

/// Which labels an axis draws.
enum PlotLabelMode {
  auto,
  all,
  none;

  static PlotLabelMode? parse(Object? raw) => switch (raw) {
        'auto' => PlotLabelMode.auto,
        'all' => PlotLabelMode.all,
        'none' => PlotLabelMode.none,
        _ => null,
      };
}

double? plotNum(Object? raw) {
  if (raw is num) return raw.toDouble();
  if (raw is String) return double.tryParse(raw.trim());
  return null;
}

/// Rounds away binary noise (0.1 * 3 = 0.30000000000000004).
double plotClean(double v) {
  if (v == 0 || !v.isFinite) return v;
  return double.parse(v.toStringAsPrecision(12));
}

/// The smallest of 1, 2, 5 or 10 times the power of ten at or below
/// `span / intervals` that is not smaller than it.
double plotNiceStep(double span, num intervals) {
  if (span <= 0 || intervals <= 0) return 1;
  final raw = span / intervals;
  final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  final norm = raw / mag;
  final double factor;
  if (norm <= 1 + 1e-9) {
    factor = 1;
  } else if (norm <= 2 + 1e-9) {
    factor = 2;
  } else if (norm <= 5 + 1e-9) {
    factor = 5;
  } else {
    factor = 10;
  }
  return plotClean(factor * mag);
}

/// Every multiple of [step] inside `[lo, hi]`.
List<double> plotStepTicks(double lo, double hi, double step) {
  if (step <= 0 || hi < lo || !step.isFinite) return const [];
  final first = (lo / step - 1e-9).ceil();
  final last = (hi / step + 1e-9).floor();
  if (last - first > 1000) return const [];
  return [for (var k = first; k <= last; k++) plotClean(k * step)];
}

/// One tick per power of ten inside `[lo, hi]` (positive range only).
List<double> plotLogTicks(double lo, double hi) {
  if (lo <= 0 || hi <= 0 || hi < lo) return const [];
  final first = (math.log(lo) / math.ln10 - 1e-9).ceil();
  final last = (math.log(hi) / math.ln10 + 1e-9).floor();
  return [
    for (var e = first; e <= last; e++) plotClean(math.pow(10, e).toDouble()),
  ];
}

/// Five equal parts — what `chart` and `graph` have always drawn.
List<double> plotEqualTicks(double lo, double hi, [int parts = 5]) =>
    [for (var i = 0; i <= parts; i++) lo + (hi - lo) * i / parts];

/// Digits after the point that write [step] exactly (at most 6).
int plotStepDecimals(double step) {
  final s = step.abs();
  if (s == 0 || !s.isFinite) return 0;
  for (var d = 0; d <= 6; d++) {
    final scaled = s * math.pow(10, d);
    if ((scaled - scaled.roundToDouble()).abs() < 1e-6 * math.max(1, scaled)) {
      return d;
    }
  }
  return 6;
}

const Map<int, String> _siPrefixes = {
  -12: 'p',
  -9: 'n',
  -6: 'µ',
  -3: 'm',
  0: '',
  3: 'k',
  6: 'M',
  9: 'G',
  12: 'T',
};

String _trimZeros(String s) {
  if (!s.contains('.')) return s;
  var out = s;
  while (out.endsWith('0')) {
    out = out.substring(0, out.length - 1);
  }
  if (out.endsWith('.')) out = out.substring(0, out.length - 1);
  return out;
}

String _group(String s, String separator) {
  final negative = s.startsWith('-');
  final body = negative ? s.substring(1) : s;
  final dot = body.indexOf('.');
  final intPart = dot < 0 ? body : body.substring(0, dot);
  final frac = dot < 0 ? '' : body.substring(dot);
  final buf = StringBuffer();
  for (var i = 0; i < intPart.length; i++) {
    if (i > 0 && (intPart.length - i) % 3 == 0) buf.write(separator);
    buf.write(intPart[i]);
  }
  return '${negative ? '-' : ''}$buf$frac';
}

/// Number format of an axis or readout (spec §10.2.2 `format`).
class PlotNumberFormat {
  const PlotNumberFormat({this.decimals, this.si = false, this.grouping = false});

  final int? decimals;
  final bool si;
  final bool grouping;

  static const plain = PlotNumberFormat();

  factory PlotNumberFormat.fromMap(Object? raw, {int? decimals}) {
    if (raw is! Map) {
      return decimals == null ? plain : PlotNumberFormat(decimals: decimals);
    }
    final d = plotNum(raw['decimals']);
    return PlotNumberFormat(
      decimals: d != null && d >= 0 ? d.round().clamp(0, 12) : decimals,
      si: raw['prefix'] == 'si',
      grouping: raw['grouping'] == true,
    );
  }

  PlotNumberFormat withDecimals(int? d) => d == null || decimals != null
      ? this
      : PlotNumberFormat(decimals: d, si: si, grouping: grouping);

  /// A tick label: [step] decides the digits when no `decimals` is set.
  String tick(double value, double? step) {
    if (si) return _si(value);
    final d = decimals ?? (step == null ? 0 : plotStepDecimals(step));
    return _fixed(value, d);
  }

  /// A readout: at most two digits after the point, without trailing zeros,
  /// unless `decimals` says otherwise.
  String readout(double value) {
    if (!value.isFinite) return '—';
    if (si) return _si(value);
    final d = decimals;
    if (d != null) return _fixed(value, d);
    var s = _trimZeros(value.toStringAsFixed(2));
    if (s == '-0') s = '0';
    return grouping ? _group(s, ',') : s;
  }

  String _fixed(double value, int d) {
    var s = value.toStringAsFixed(d);
    if (double.parse(s) == 0) s = (0.0).toStringAsFixed(d);
    return grouping ? _group(s, ',') : s;
  }

  String _si(double value) {
    if (value == 0 || !value.isFinite) return value == 0 ? '0' : '—';
    final exp = ((math.log(value.abs()) / math.ln10) / 3).floor() * 3;
    final e = exp.clamp(-12, 12);
    final scaled = value / math.pow(10, e);
    final d = decimals;
    final text = d != null
        ? scaled.toStringAsFixed(d)
        : _trimZeros(_precision3(scaled));
    return '$text${_siPrefixes[e] ?? ''}';
  }

  static String _precision3(double v) {
    final s = v.toStringAsPrecision(3);
    if (!s.contains('e')) return s;
    return v.toStringAsFixed(0);
  }
}

/// One axis as a document describes it (spec §10.2.2 Axis).
class PlotAxisSpec {
  const PlotAxisSpec({
    this.min,
    this.max,
    this.minSpan,
    this.unit,
    this.step,
    this.ticks,
    this.scale = PlotScaleType.linear,
    this.format = PlotNumberFormat.plain,
    this.labels = PlotLabelMode.auto,
    this.labelEvery,
    this.timeFormat,
  });

  final double? min;
  final double? max;
  final double? minSpan;
  final String? unit;
  final double? step;
  final int? ticks;
  final PlotScaleType scale;
  final PlotNumberFormat format;
  final PlotLabelMode labels;
  final int? labelEvery;

  /// `relative`, `clock` or `elapsed` on a time axis.
  final String? timeFormat;

  static const none = PlotAxisSpec();

  factory PlotAxisSpec.fromMap(Object? raw) {
    if (raw is! Map) return none;
    final unit = raw['unit'];
    final span = plotNum(raw['minSpan']);
    final step = plotNum(raw['step']);
    final ticks = plotNum(raw['ticks']);
    final every = plotNum(raw['labelEvery']);
    final fmt = raw['format'];
    return PlotAxisSpec(
      min: plotNum(raw['min']),
      max: plotNum(raw['max']),
      minSpan: span != null && span > 0 ? span : null,
      unit: unit is String && unit.isNotEmpty ? unit : null,
      step: step != null && step > 0 ? step : null,
      ticks: ticks != null && ticks >= 1 ? ticks.round() : null,
      scale: PlotScaleType.parse(raw['scale']) ?? PlotScaleType.linear,
      format: PlotNumberFormat.fromMap(fmt),
      labels: PlotLabelMode.parse(raw['labels']) ?? PlotLabelMode.auto,
      labelEvery: every != null && every >= 1 ? every.round() : null,
      timeFormat: fmt is String ? fmt : null,
    );
  }

  /// This axis with the gaps a measure fills: range, unit and decimals.
  PlotAxisSpec withDefaults({
    double? min,
    double? max,
    String? unit,
    int? decimals,
  }) =>
      PlotAxisSpec(
        min: this.min ?? min,
        max: this.max ?? max,
        minSpan: minSpan,
        unit: this.unit ?? unit,
        step: step,
        ticks: ticks,
        scale: scale,
        format: format.withDecimals(decimals),
        labels: labels,
        labelEvery: labelEvery,
        timeFormat: timeFormat,
      );

  bool get isLog => scale == PlotScaleType.log;

  /// The drawn range for data spanning [dataMin]..[dataMax] (§10.2.1 rules;
  /// a log axis keeps to positive values).
  ({double lo, double hi}) resolve(double dataMin, double dataMax,
      {bool includeZero = false}) {
    var fixedMin = min;
    var fixedMax = max;
    if (fixedMin != null && fixedMax != null && fixedMax <= fixedMin) {
      fixedMin = null;
      fixedMax = null;
    }
    if (isLog) {
      var lo = fixedMin ?? dataMin;
      var hi = fixedMax ?? dataMax;
      if (lo <= 0) lo = hi > 0 ? hi / 1000 : 1;
      if (hi <= lo) hi = lo * 10;
      if (fixedMin == null) {
        lo = math.pow(10, (math.log(lo) / math.ln10).floor()).toDouble();
      }
      if (fixedMax == null) {
        hi = math.pow(10, (math.log(hi) / math.ln10).ceil()).toDouble();
      }
      if (hi <= lo) hi = lo * 10;
      return (lo: lo, hi: hi);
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
      lo -= 1;
      hi += 1;
    }
    return (lo: lo, hi: hi);
  }

  /// Tick values for `[lo, hi]`. [lengthPx] is the axis length; without
  /// `step` or `ticks`, [legacyEqual] gives five equal parts, otherwise a nice
  /// step that leaves at least 40 px between ticks.
  ({List<double> values, double? step}) tickValues(
    double lo,
    double hi, {
    required bool legacyEqual,
    double lengthPx = 200,
  }) {
    if (isLog) return (values: plotLogTicks(lo, hi), step: null);
    final s = step;
    if (s != null) return (values: plotStepTicks(lo, hi, s), step: s);
    final n = ticks;
    if (n != null) {
      final nice = plotNiceStep(hi - lo, n);
      return (values: plotStepTicks(lo, hi, nice), step: nice);
    }
    if (legacyEqual) {
      return (values: plotEqualTicks(lo, hi), step: (hi - lo) / 5);
    }
    final count = math.max(1, (lengthPx / 40).floor());
    final nice = plotNiceStep(hi - lo, count);
    return (values: plotStepTicks(lo, hi, nice), step: nice);
  }

  /// Tick label text with the unit.
  String tickLabel(double value, double? step, {bool legacy = false}) {
    final text = legacy && format == PlotNumberFormat.plain
        ? _legacyNumber(value)
        : format.tick(value, isLog ? null : step);
    return unit == null ? text : '$text $unit';
  }

  static String _legacyNumber(num value) =>
      value == value.roundToDouble()
          ? value.toStringAsFixed(0)
          : value.toStringAsFixed(1);
}

/// Maps one axis' values onto pixels between [start] and [end] (end may be
/// smaller than start, as on a y axis that grows upward).
class PlotScale1D {
  const PlotScale1D(this.lo, this.hi, this.start, this.end, {this.log = false});

  final double lo;
  final double hi;
  final double start;
  final double end;
  final bool log;

  double _t(double v) {
    if (log) {
      if (v <= 0) return double.nan;
      final a = math.log(lo) / math.ln10;
      final b = math.log(hi) / math.ln10;
      return ((math.log(v) / math.ln10) - a) / (b - a);
    }
    return (v - lo) / (hi - lo);
  }

  double map(double v) => start + (end - start) * _t(v);

  double invert(double px) {
    final t = (px - start) / (end - start);
    if (log) {
      final a = math.log(lo) / math.ln10;
      final b = math.log(hi) / math.ln10;
      return math.pow(10, a + (b - a) * t).toDouble();
    }
    return lo + (hi - lo) * t;
  }

  bool contains(double v) => v >= lo && v <= hi;
}
