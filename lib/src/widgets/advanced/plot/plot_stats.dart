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
///
/// [words] answers the words of spec 12 §12.11 by key (`plot.min`,
/// `plot.max`, `plot.alarm`, `plot.stale`, `plot.steady`, `plot.rising`,
/// `plot.falling`), empty where the host gives none. The runtime carries no
/// word of its own: a number with no word is read alone, a bare status with
/// no word is left out, and a series the document left unnamed is read by
/// the host's word for `a11y.series`, or starts with its reading.
String plotSemanticsText(String? title, List<Map<String, Object?>> series,
    PlotNumberFormat format, String Function(String key) words) {
  String named(String key, String value) {
    final word = words(key);
    return word.isEmpty ? value : '$word $value';
  }

  final parts = <String>[if (title != null && title.isNotEmpty) title];
  for (final s in series) {
    final unit = s['unit'] is String ? ' ${s['unit']}' : '';
    String n(Object? v) => v is double ? format.readout(v) : '—';
    final given = s['label'];
    final label = given is String && given.isNotEmpty
        ? given
        : words('a11y.series');
    final reading = '${n(s['last'])}$unit';
    final items = <String>[
      label.isNotEmpty ? '$label: $reading' : reading,
    ];
    if (s['min'] != null) {
      items.add(named('plot.min', n(s['min'])));
      items.add(named('plot.max', n(s['max'])));
    }
    final trend = words('plot.${s['trend']}');
    if (trend.isNotEmpty) items.add(trend);
    if (s['level'] != 'normal') {
      items.add(named('plot.alarm', '${s['level']}'));
    }
    if (s['stale'] == true) {
      final stale = words('plot.stale');
      if (stale.isNotEmpty) items.add(stale);
    }
    parts.add(items.join(', '));
  }
  return parts.join('. ');
}
