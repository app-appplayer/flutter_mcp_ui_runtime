import 'dart:math' as math;

import 'plot_axis.dart';
import 'plot_measure.dart';

/// Window statistics and the plot summary (spec §10.2.7).
class PlotStats {
  const PlotStats({
    required this.count,
    required this.last,
    required this.min,
    required this.max,
    required this.avg,
    required this.rms,
    required this.trend,
  });

  final int count;
  final double last;
  final double min;
  final double max;
  final double avg;
  final double rms;

  /// `rising`, `falling` or `steady`.
  final String trend;

  double get pp => max - min;

  static PlotStats? of(Iterable<double> values) {
    final v = [
      for (final x in values)
        if (x.isFinite) x,
    ];
    if (v.isEmpty) return null;
    var lo = v.first;
    var hi = v.first;
    var sum = 0.0;
    var sq = 0.0;
    for (final x in v) {
      lo = math.min(lo, x);
      hi = math.max(hi, x);
      sum += x;
      sq += x * x;
    }
    final n = v.length;
    final part = math.max(1, n ~/ 10);
    double mean(Iterable<double> xs) =>
        xs.fold<double>(0, (a, b) => a + b) / xs.length;
    final change = mean(v.sublist(n - part)) - mean(v.sublist(0, part));
    final span = hi - lo;
    final trend = n < 2 || span == 0 || change.abs() < 0.1 * span
        ? 'steady'
        : (change > 0 ? 'rising' : 'falling');
    return PlotStats(
      count: n,
      last: v.last,
      min: lo,
      max: hi,
      avg: sum / n,
      rms: math.sqrt(sq / n),
      trend: trend,
    );
  }

  double value(String key) => switch (key) {
        'min' => min,
        'max' => max,
        'avg' => avg,
        'rms' => rms,
        'pp' => pp,
        _ => last,
      };
}

/// One series' summary entry.
Map<String, Object?> plotSummaryEntry({
  required String label,
  required PlotStats? stats,
  String? unit,
  AlarmLevel level = AlarmLevel.normal,
  bool stale = false,
}) =>
    {
      'label': label,
      'last': stats?.last,
      'min': stats?.min,
      'max': stats?.max,
      'avg': stats?.avg,
      'trend': stats?.trend ?? 'steady',
      'level': level.name,
      'stale': stale,
      'unit': unit,
    };

/// The assistive-technology text for a plot (§10.2.7).
String plotSemanticsText(String? title, List<Map<String, Object?>> series,
    PlotNumberFormat format) {
  final parts = <String>[if (title != null && title.isNotEmpty) title];
  for (final s in series) {
    final unit = s['unit'] is String ? ' ${s['unit']}' : '';
    String n(Object? v) => v is double ? format.readout(v) : '—';
    final b = StringBuffer('${s['label']}: ${n(s['last'])}$unit');
    if (s['min'] != null) {
      b.write(', min ${n(s['min'])}, max ${n(s['max'])}');
    }
    b.write(', ${s['trend']}');
    if (s['level'] != 'normal') b.write(', alarm ${s['level']}');
    if (s['stale'] == true) b.write(', stale');
    parts.add(b.toString());
  }
  return parts.join('. ');
}
