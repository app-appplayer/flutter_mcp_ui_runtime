import 'plot_axis.dart';

/// Measures, alarm levels, quality and samples (spec §10.2.3–§10.2.5).

/// Alarm level of a reading.
enum AlarmLevel {
  lowLow,
  low,
  normal,
  high,
  highHigh;

  /// Distance from normal: 0 normal, 1 low/high, 2 lowLow/highHigh.
  int get rank => switch (this) {
        AlarmLevel.normal => 0,
        AlarmLevel.low || AlarmLevel.high => 1,
        AlarmLevel.lowLow || AlarmLevel.highHigh => 2,
      };

  /// -1 low side, 0 normal, 1 high side.
  int get side => switch (this) {
        AlarmLevel.normal => 0,
        AlarmLevel.low || AlarmLevel.lowLow => -1,
        AlarmLevel.high || AlarmLevel.highHigh => 1,
      };
}

/// Alarm limits of a measure.
class PlotLimits {
  const PlotLimits({this.lowLow, this.low, this.high, this.highHigh});

  final double? lowLow;
  final double? low;
  final double? high;
  final double? highHigh;

  static const none = PlotLimits();

  bool get isEmpty =>
      lowLow == null && low == null && high == null && highHigh == null;

  factory PlotLimits.fromMap(Object? raw) {
    if (raw is! Map) return none;
    return PlotLimits(
      lowLow: plotNum(raw['lowLow']),
      low: plotNum(raw['low']),
      high: plotNum(raw['high']),
      highHigh: plotNum(raw['highHigh']),
    );
  }

  double? limitOf(AlarmLevel level) => switch (level) {
        AlarmLevel.lowLow => lowLow,
        AlarmLevel.low => low,
        AlarmLevel.high => high,
        AlarmLevel.highHigh => highHigh,
        AlarmLevel.normal => null,
      };

  /// The level [v] is at without hysteresis.
  AlarmLevel rawLevel(double v) {
    final hh = highHigh;
    final h = high;
    final ll = lowLow;
    final l = low;
    if (hh != null && v > hh) return AlarmLevel.highHigh;
    if (h != null && v > h) return AlarmLevel.high;
    if (ll != null && v < ll) return AlarmLevel.lowLow;
    if (l != null && v < l) return AlarmLevel.low;
    return AlarmLevel.normal;
  }
}

/// One measured quantity, described once (§10.2.3).
class PlotMeasure {
  const PlotMeasure({
    this.unit,
    this.min,
    this.max,
    this.decimals,
    this.normalFrom,
    this.normalTo,
    this.limits = PlotLimits.none,
    this.deadband = 0,
  });

  final String? unit;
  final double? min;
  final double? max;
  final int? decimals;
  final double? normalFrom;
  final double? normalTo;
  final PlotLimits limits;
  final double deadband;

  static const none = PlotMeasure();

  bool get hasNormal => normalFrom != null && normalTo != null;

  factory PlotMeasure.fromMap(Object? raw) {
    if (raw is! Map) return none;
    final unit = raw['unit'];
    final d = plotNum(raw['decimals']);
    final normal = raw['normal'];
    final db = plotNum(raw['deadband']);
    return PlotMeasure(
      unit: unit is String && unit.isNotEmpty ? unit : null,
      min: plotNum(raw['min']),
      max: plotNum(raw['max']),
      decimals: d != null && d >= 0 ? d.round() : null,
      normalFrom: normal is Map ? plotNum(normal['from']) : null,
      normalTo: normal is Map ? plotNum(normal['to']) : null,
      limits: PlotLimits.fromMap(raw['limits']),
      deadband: db != null && db > 0 ? db : 0,
    );
  }

  /// This measure with properties a widget sets itself taking precedence.
  PlotMeasure override({
    String? unit,
    double? min,
    double? max,
    int? decimals,
    Object? normal,
    Object? limits,
    double? deadband,
  }) {
    final n = normal is Map ? normal : null;
    final l = limits is Map ? PlotLimits.fromMap(limits) : null;
    return PlotMeasure(
      unit: unit ?? this.unit,
      min: min ?? this.min,
      max: max ?? this.max,
      decimals: decimals ?? this.decimals,
      normalFrom: n != null ? plotNum(n['from']) : normalFrom,
      normalTo: n != null ? plotNum(n['to']) : normalTo,
      limits: l ?? this.limits,
      deadband: deadband ?? this.deadband,
    );
  }
}

/// Tracks the alarm level of a series of readings with deadband (§10.2.4).
class AlarmTracker {
  AlarmTracker(this.limits, {this.deadband = 0});

  PlotLimits limits;
  double deadband;
  AlarmLevel level = AlarmLevel.normal;

  bool _held(AlarmLevel l, double v) {
    final limit = limits.limitOf(l);
    if (limit == null) return false;
    return l.side > 0 ? v > limit - deadband : v < limit + deadband;
  }

  static const _highDown = [AlarmLevel.highHigh, AlarmLevel.high];
  static const _lowDown = [AlarmLevel.lowLow, AlarmLevel.low];

  /// Feeds [v] and returns the level after it.
  AlarmLevel update(double v) {
    if (!v.isFinite) return level;
    final raw = limits.rawLevel(v);
    final current = level;
    if (raw.side != 0 &&
        (raw.side != current.side || raw.rank > current.rank)) {
      level = raw;
      return level;
    }
    if (current.side == 0) {
      level = raw;
      return level;
    }
    final chain = current.side > 0 ? _highDown : _lowDown;
    for (final l in chain) {
      if (l.rank > current.rank) continue;
      if (_held(l, v)) {
        level = l;
        return level;
      }
    }
    level = raw;
    return level;
  }
}

/// OPC UA quality class of a sample (§10.2.5).
enum SampleQuality {
  good,
  uncertain,
  bad;

  static SampleQuality parse(Object? raw) => switch (raw) {
        'uncertain' => SampleQuality.uncertain,
        'bad' => SampleQuality.bad,
        // 'good' and anything unknown read as good (§10.2.5).
        'good' || _ => SampleQuality.good,
      };
}

/// Epoch milliseconds from a number (ms) or an ISO 8601 string.
double? plotTime(Object? raw) {
  if (raw is num) return raw.toDouble();
  if (raw is String) {
    final n = double.tryParse(raw);
    if (n != null) return n;
    final d = DateTime.tryParse(raw);
    return d?.millisecondsSinceEpoch.toDouble();
  }
  if (raw is DateTime) return raw.millisecondsSinceEpoch.toDouble();
  return null;
}

/// A timed reading.
class PlotSample {
  const PlotSample(this.t, this.v, [this.q = SampleQuality.good]);

  /// Epoch milliseconds.
  final double t;
  final double v;
  final SampleQuality q;
}

/// Reads a sample `{ t?, v, q? }` (also `{ value }` / `{ y }`); a bare number
/// has no time of its own. Returns null for anything without a value.
({double? t, double v, SampleQuality q})? plotParseSample(Object? raw) {
  if (raw is num) return (t: null, v: raw.toDouble(), q: SampleQuality.good);
  if (raw is Map) {
    final v = plotNum(raw['v'] ?? raw['value'] ?? raw['y']);
    final q = SampleQuality.parse(raw['q']);
    if (v == null) {
      if (q == SampleQuality.bad) {
        return (t: plotTime(raw['t']), v: double.nan, q: q);
      }
      return null;
    }
    return (t: plotTime(raw['t']), v: v, q: q);
  }
  return null;
}
