import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'chart_plot.dart';
import 'plot/plot_axis.dart';
import 'plot/plot_measure.dart';
import 'plot/plot_paint.dart';
import 'plot/plot_reduce.dart';
import 'plot/plot_stats.dart';

/// Factory for the `trend` widget (spec §10.33): live and recent values of
/// measured quantities against time. The document binds the current value of
/// each series; the widget keeps the time-ordered history itself, so the
/// buffer lives in a [State] and survives rebuilds of the page.
class TrendWidgetFactory extends WidgetFactory {
  TrendWidgetFactory({DateTime Function()? clock})
      : clock = clock ?? DateTime.now;

  /// Time source for received values, the rolling view and staleness.
  final DateTime Function() clock;

  static const _palette = [
    Color(0xFF00897B),
    Color(0xFF8E24AA),
    Color(0xFF3949AB),
    Color(0xFF6D4C41),
    Color(0xFF546E7A),
  ];

  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final p = extractProperties(definition);
    final theme = context.themeManager;
    final primary = theme.colorOr('primary', const Color(0xFF1E88E5));
    final onSurface = theme.colorOr('onSurface', const Color(0xFF1C1B1F));
    final onSurfaceVariant =
        theme.colorOr('onSurfaceVariant', const Color(0xFF49454F));
    final outlineVariant =
        theme.colorOr('outlineVariant', const Color(0xFFCAC4D0));
    final warning = theme.colorOr('warning', const Color(0xFFFB8C00));
    final error = theme.colorOr('error', const Color(0xFFE53935));

    final interval = _positive(numberOf(p['interval'], context)) ?? 1.0;
    final series = <TrendSeriesSpec>[];
    final rawSeries = listOf(p['series'], context) ?? const [];
    var paletteIndex = 0;
    for (final raw in rawSeries) {
      if (raw is! Map) continue;
      final role = raw['role'];
      final reference = role == 'reference';
      final explicit = parseColor(raw['color'], context);
      Color color;
      if (explicit != null) {
        color = explicit;
      } else if (reference) {
        color = onSurfaceVariant;
      } else {
        color = paletteIndex == 0
            ? primary
            : _palette[(paletteIndex - 1) % _palette.length];
        paletteIndex++;
      }
      final label = raw['label'];
      final data = raw['data'];
      final sw = plotNum(raw['strokeWidth']);
      final pr = plotNum(raw['pointRadius']);
      series.add(TrendSeriesSpec(
        // A series the document left unnamed has no label (spec 12 §12.11).
        label: label == null ? '' : '$label',
        hasValue: raw.containsKey('value') && raw['value'] != null,
        value: raw['value'],
        time: plotTime(raw['time']),
        quality: SampleQuality.parse(raw['quality']),
        data: data is List ? data : null,
        measure: PlotMeasure.fromMap(raw['measure']),
        right: raw['axis'] == 'right',
        reference: reference,
        color: color,
        strokeWidth: sw != null && sw > 0 ? sw : 2.0,
        curve: ChartCurve.parse(raw['curve']) ?? ChartCurve.linear,
        points: ChartPoints.parse(raw['points']) ?? ChartPoints.last,
        pointRadius: pr != null && pr >= 0 ? pr : 3.0,
      ));
    }

    final legendRaw = context.resolve<Object?>(p['legend']);
    var legendPosition = 'top';
    var legendValues = const ['last'];
    if (legendRaw is Map) {
      final pos = legendRaw['position'];
      if (pos == 'top' || pos == 'bottom' || pos == 'none') {
        legendPosition = pos as String;
      }
      final values = legendRaw['values'];
      if (values is List) {
        legendValues = [
          for (final v in values)
            if (v is String && _legendKeys.contains(v)) v,
        ];
      }
    }

    TrendTrigger? trigger;
    final triggerRaw = context.resolve<Object?>(p['trigger']);
    if (triggerRaw is Map) {
      final level = plotNum(triggerRaw['level']);
      if (level != null) {
        final idx = plotNum(triggerRaw['series']);
        final pos = plotNum(triggerRaw['position']);
        trigger = TrendTrigger(
          series: idx == null ? 0 : math.max(0, idx.round()),
          level: level,
          falling: triggerRaw['edge'] == 'falling',
          position: pos == null ? 0.1 : pos.clamp(0.0, 1.0).toDouble(),
        );
      }
    }

    final markers = <TrendMarker>[];
    for (final m in listOf(p['markers'], context) ?? const []) {
      if (m is! Map) continue;
      final t = plotTime(m['t']);
      if (t == null) continue;
      final label = m['label'];
      markers.add(TrendMarker(
        t: t,
        label: label == null ? null : '$label',
        color: parseColor(m['color'], context),
      ));
    }

    final capacity = numberOf(p['capacity'], context);
    final window = _positive(numberOf(p['window'], context)) ?? 600.0;
    final gapAfter =
        _positive(numberOf(p['gapAfter'], context)) ?? 5 * interval;
    final staleAfter = _positive(numberOf(p['staleAfter'], context));
    final persistence = numberOf(p['persistence'], context);
    final labelColor = parseColor(context.resolve(p['labelColor']), context);
    final gridColor = parseColor(context.resolve(p['gridColor']), context);
    final axisLabel =
        PlotTextSpec.fromRaw(context.resolve<Object?>(p['axisLabel']));
    final xAxis = PlotAxisSpec.fromMap(context.resolve<Object?>(p['xAxis']));

    final spec = TrendSpec(
      series: series,
      window: window,
      capacity: capacity == null
          ? 10000
          : capacity.round().clamp(1, _maxCapacity).toInt(),
      interval: interval,
      sweep: switch (readEnum(p['mode'], context)) {
        'sweep' => true,
        'roll' || _ => false,
      },
      yAxis: PlotAxisSpec.fromMap(context.resolve<Object?>(p['yAxis'])),
      yAxisRight:
          PlotAxisSpec.fromMap(context.resolve<Object?>(p['yAxisRight'])),
      xAxis: xAxis,
      timeFormat: switch (xAxis.timeFormat) {
        'clock' => 'clock',
        'elapsed' => 'elapsed',
        _ => 'relative',
      },
      padding: PlotPaddingSpec.parse(context.resolve<Object?>(p['padding'])) ??
          PlotPaddingSpec.autoAll,
      labelSize: axisLabel.size ?? 12,
      labelColor: parseColor(axisLabel.color, context) ??
          labelColor ??
          onSurfaceVariant,
      showGrid: boolOf(p['showGrid'], context) ?? true,
      gridColor: gridColor ?? outlineVariant.withValues(alpha: 0.6),
      width: _positive(dimensionOf(p['width'], context)),
      height: _positive(dimensionOf(p['height'], context)) ?? 200,
      references: ChartReferences.fromRaw(
        context.resolve<Object?>(p['referenceLines']),
        context.resolve<Object?>(p['referenceBands']),
        (raw) => parseColor(raw, context),
      ),
      markers: markers,
      gapAfter: gapAfter,
      staleAfter: staleAfter,
      reduction: switch (readEnum(p['reduction'], context)) {
        'lttb' => TrendReduction.lttb,
        'none' => TrendReduction.none,
        'minmax' || _ => TrendReduction.minmax,
      },
      legendPosition: legendPosition,
      legendValues: legendValues,
      cursor: switch (readEnum(p['cursor'], context)) {
        'dual' => TrendCursor.dual,
        'none' => TrendCursor.none,
        _ => TrendCursor.single,
      },
      zoom: boolOf(p['zoom'], context) ?? true,
      trigger: trigger,
      persistence:
          persistence == null ? 0 : persistence.round().clamp(0, 50).toInt(),
      paused: boolOf(p['paused'], context) ?? false,
      colors: PlotAlarmColors(
        neutral: onSurfaceVariant,
        warning: warning,
        error: error,
        normalBand: onSurfaceVariant.withValues(alpha: 0.10),
      ),
      primary: primary,
      onSurface: onSurface,
    );

    final onLimit = actionOf(p['onLimit'], context);
    final summaryTo = stringOf(p['summaryTo'], context);

    final view = TrendView(
      spec: spec,
      clock: clock,
      onLimit: onLimit == null
          ? null
          : (event) {
              final child =
                  context.createChildContext(variables: {'event': event});
              context.actionHandler.execute(onLimit, child);
            },
      writeSummary: summaryTo == null || summaryTo.isEmpty
          ? null
          : (summary) => context.setState(summaryTo, summary),
      liveLabel: context.word('trend.live'),
      staleLabel: context.word('gauge.stale'),
      words: context.word,
    );
    return applyCommonWrappers(view, p, context);
  }

  static double? _positive(double? v) => v != null && v > 0 ? v : null;
}

const _legendKeys = {'last', 'min', 'max', 'avg', 'rms', 'pp'};
const _maxCapacity = 1000000;

/// How a series denser than the plot is reduced (§10.2.6).
enum TrendReduction { minmax, lttb, none }

/// Cursor mode of a trend.
enum TrendCursor { single, dual, none }

/// One plotted quantity, resolved.
class TrendSeriesSpec {
  const TrendSeriesSpec({
    required this.label,
    required this.hasValue,
    required this.value,
    required this.time,
    required this.quality,
    required this.data,
    required this.measure,
    required this.right,
    required this.reference,
    required this.color,
    required this.strokeWidth,
    required this.curve,
    required this.points,
    required this.pointRadius,
  });

  final String label;
  final bool hasValue;
  final Object? value;
  final double? time;
  final SampleQuality quality;
  final List<dynamic>? data;
  final PlotMeasure measure;
  final bool right;
  final bool reference;
  final Color color;
  final double strokeWidth;
  final ChartCurve curve;
  final ChartPoints points;
  final double pointRadius;
}

/// Sweep trigger (§10.33 `trigger`).
class TrendTrigger {
  const TrendTrigger({
    required this.series,
    required this.level,
    required this.falling,
    required this.position,
  });

  final int series;
  final double level;
  final bool falling;
  final double position;
}

/// A vertical event line.
class TrendMarker {
  const TrendMarker({required this.t, this.label, this.color});

  final double t;
  final String? label;
  final Color? color;
}

/// Every property of a trend, resolved for one build.
class TrendSpec {
  const TrendSpec({
    required this.series,
    required this.window,
    required this.capacity,
    required this.interval,
    required this.sweep,
    required this.yAxis,
    required this.yAxisRight,
    required this.xAxis,
    required this.timeFormat,
    required this.padding,
    required this.labelSize,
    required this.labelColor,
    required this.showGrid,
    required this.gridColor,
    required this.width,
    required this.height,
    required this.references,
    required this.markers,
    required this.gapAfter,
    required this.staleAfter,
    required this.reduction,
    required this.legendPosition,
    required this.legendValues,
    required this.cursor,
    required this.zoom,
    required this.trigger,
    required this.persistence,
    required this.paused,
    required this.colors,
    required this.primary,
    required this.onSurface,
  });

  final List<TrendSeriesSpec> series;

  /// Seconds across the plot.
  final double window;
  final int capacity;

  /// Seconds between bare-number samples in `data`.
  final double interval;
  final bool sweep;
  final PlotAxisSpec yAxis;
  final PlotAxisSpec yAxisRight;
  final PlotAxisSpec xAxis;

  /// `relative`, `clock` or `elapsed`.
  final String timeFormat;
  final PlotPaddingSpec padding;
  final double labelSize;
  final Color labelColor;
  final bool showGrid;
  final Color gridColor;
  final double? width;
  final double height;
  final ChartReferences references;
  final List<TrendMarker> markers;

  /// Seconds.
  final double gapAfter;

  /// Seconds.
  final double? staleAfter;
  final TrendReduction reduction;
  final String legendPosition;
  final List<String> legendValues;
  final TrendCursor cursor;
  final bool zoom;
  final TrendTrigger? trigger;
  final int persistence;
  final bool paused;
  final PlotAlarmColors colors;
  final Color primary;
  final Color onSurface;

  double get windowMs => window * 1000;
}

/// Time-ordered ring buffer of one series' samples.
class TrendBuffer {
  TrendBuffer(int capacity)
      : _capacity = capacity,
        _t = Float64List(capacity),
        _v = Float64List(capacity),
        _q = Uint8List(capacity);

  int _capacity;
  Float64List _t;
  Float64List _v;
  Uint8List _q;
  int _start = 0;
  int _length = 0;

  int get length => _length;
  int get capacity => _capacity;

  int _slot(int i) => (_start + i) % _capacity;

  double t(int i) => _t[_slot(i)];
  double v(int i) => _v[_slot(i)];
  SampleQuality q(int i) => SampleQuality.values[_q[_slot(i)]];

  double? get newestTime => _length == 0 ? null : t(_length - 1);

  /// Appends [s]; the oldest sample is dropped when the buffer is full. A
  /// sample older than the newest is inserted in time order.
  void add(PlotSample s) {
    if (_length > 0 && s.t < t(_length - 1)) {
      final all = toList();
      final at = _upper(all, s.t);
      all.insert(at, s);
      replaceAll(all);
      return;
    }
    if (_length < _capacity) {
      _write(_slot(_length), s);
      _length++;
    } else {
      _write(_start, s);
      _start = (_start + 1) % _capacity;
    }
  }

  void _write(int slot, PlotSample s) {
    _t[slot] = s.t;
    _v[slot] = s.v;
    _q[slot] = s.q.index;
  }

  static int _upper(List<PlotSample> list, double time) {
    var lo = 0;
    var hi = list.length;
    while (lo < hi) {
      final m = (lo + hi) >> 1;
      if (list[m].t <= time) {
        lo = m + 1;
      } else {
        hi = m;
      }
    }
    return lo;
  }

  List<PlotSample> toList() =>
      [for (var i = 0; i < _length; i++) PlotSample(t(i), v(i), q(i))];

  /// Replaces the content with [sorted], keeping the newest that fit.
  void replaceAll(List<PlotSample> sorted) {
    final from = math.max(0, sorted.length - _capacity);
    _start = 0;
    _length = 0;
    for (var i = from; i < sorted.length; i++) {
      _write(_length, sorted[i]);
      _length++;
    }
  }

  void resize(int capacity) {
    if (capacity == _capacity) return;
    final all = toList();
    _capacity = capacity;
    _t = Float64List(capacity);
    _v = Float64List(capacity);
    _q = Uint8List(capacity);
    replaceAll(all);
  }

  /// First index whose time is at or after [time].
  int lowerBound(double time) {
    var lo = 0;
    var hi = _length;
    while (lo < hi) {
      final m = (lo + hi) >> 1;
      if (t(m) < time) {
        lo = m + 1;
      } else {
        hi = m;
      }
    }
    return lo;
  }

  /// First index whose time is after [time].
  int upperBound(double time) {
    var lo = 0;
    var hi = _length;
    while (lo < hi) {
      final m = (lo + hi) >> 1;
      if (t(m) <= time) {
        lo = m + 1;
      } else {
        hi = m;
      }
    }
    return lo;
  }

  /// Index of the sample nearest to [time], or -1 when empty.
  int nearest(double time) {
    if (_length == 0) return -1;
    final i = lowerBound(time);
    if (i <= 0) return 0;
    if (i >= _length) return _length - 1;
    return (time - t(i - 1)) <= (t(i) - time) ? i - 1 : i;
  }
}

class _SeriesState {
  _SeriesState(int capacity) : buffer = TrendBuffer(capacity);

  final TrendBuffer buffer;
  bool seenValue = false;
  double? lastValue;
  double? lastBoundTime;
  SampleQuality? lastQuality;
  List<dynamic>? lastData;
  AlarmTracker? tracker;
  double alarmTime = double.negativeInfinity;
}

/// Window statistics of one series for the legend, summary and semantics.
class _SeriesView {
  _SeriesView({
    required this.spec,
    required this.state,
    required this.stats,
    required this.lastIndex,
    required this.level,
    required this.stale,
    required this.format,
    required this.unit,
  });

  final TrendSeriesSpec spec;
  final _SeriesState state;
  final PlotStats? stats;
  final int lastIndex;
  final AlarmLevel level;
  final bool stale;
  final PlotNumberFormat format;
  final String? unit;
}

/// Where the painter put the plot area, for gestures.
class _PlotBox {
  Rect? plot;
}

/// The stateful trend: owns the per-series buffers, the view (zoom, pan,
/// sweep, pause), the cursors and the alarm trackers.
class TrendView extends StatefulWidget {
  const TrendView({
    super.key,
    required this.spec,
    required this.clock,
    this.onLimit,
    this.writeSummary,
    this.liveLabel = '',
    this.staleLabel = '',
    this.words,
  });

  /// The mark on a series whose reading is stale, as the host's words part
  /// gives it for `gauge.stale` (spec 12 §12.11); empty where it gives none,
  /// and the series is then dimmed without a mark.
  final String staleLabel;

  /// Answers the words of the plot summary by key (spec 12 §12.11); null
  /// where the host gives none.
  final String Function(String key)? words;

  /// The words on the return-to-live control, as the host's words part gives
  /// them for `trend.live` (spec 12 §12.11); empty where it gives none.
  final String liveLabel;

  final TrendSpec spec;
  final DateTime Function() clock;
  final void Function(Map<String, Object?> event)? onLimit;
  final void Function(Map<String, Object?> summary)? writeSummary;

  @override
  State<TrendView> createState() => TrendViewState();
}

class TrendViewState extends State<TrendView> {
  final List<_SeriesState> _series = [];
  final _PlotBox _box = _PlotBox();

  double? _viewEnd;
  double? _viewSpan;
  double? _frozenEnd;
  double? _frozenNow;
  double? _origin;

  double? _sweepStart;
  final List<double> _prevSweeps = [];

  List<double> _cursors = [];

  Timer? _ticker;
  Duration? _tickerPeriod;

  final List<Map<String, Object?>> _pendingEvents = [];
  bool _eventsScheduled = false;

  Timer? _summaryCooldown;
  Map<String, Object?>? _pendingSummary;
  String? _pendingSummaryJson;
  String? _lastSummaryJson;
  bool _summaryScheduled = false;

  // Gesture start state.
  double _gStartSpan = 0;
  double _gFocalTime = 0;

  TrendSpec get spec => widget.spec;

  /// The per-series sample buffers, in series order.
  @visibleForTesting
  List<TrendBuffer> get buffers => [for (final s in _series) s.buffer];

  /// Start time (epoch ms) of the current sweep in `sweep` mode.
  @visibleForTesting
  double? get sweepStart => _sweepStart;

  double _now() => widget.clock().millisecondsSinceEpoch.toDouble();

  @override
  void initState() {
    super.initState();
    _sync(null);
    _restartTicker();
  }

  @override
  void didUpdateWidget(covariant TrendView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync(oldWidget.spec);
    _restartTicker();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _summaryCooldown?.cancel();
    super.dispose();
  }

  // ---------------------------------------------------------------------
  // Collecting samples

  void _sync(TrendSpec? old) {
    final now = _now();
    while (_series.length < spec.series.length) {
      _series.add(_SeriesState(spec.capacity));
    }
    if (_series.length > spec.series.length) {
      _series.removeRange(spec.series.length, _series.length);
    }
    for (var i = 0; i < spec.series.length; i++) {
      final s = spec.series[i];
      final st = _series[i];
      st.buffer.resize(spec.capacity);

      var seeded = false;
      final data = s.data;
      if (data != null &&
          !const DeepCollectionEquality().equals(data, st.lastData)) {
        _applyData(st.buffer, data, now);
        st.lastData = data;
        seeded = true;
      }

      if (s.hasValue) {
        final reading = _valueSample(s, now);
        if (reading != null) {
          final sample = reading.sample;
          // A change of value, bound time or quality is a new sample; an
          // unchanged reading is held (drawn flat to the present).
          final same = st.seenValue &&
              _sameNumber(sample.v, st.lastValue) &&
              reading.boundTime == st.lastBoundTime &&
              sample.q == st.lastQuality;
          if (!same) {
            st.buffer.add(sample);
            st.seenValue = true;
            st.lastValue = sample.v;
            st.lastBoundTime = reading.boundTime;
            st.lastQuality = sample.q;
          }
        }
      }

      if (_origin == null && st.buffer.length > 0) {
        _origin = st.buffer.t(0);
      } else if (st.buffer.length > 0 && st.buffer.t(0) < _origin!) {
        _origin = st.buffer.t(0);
      }

      _trackAlarm(i, s, st, collapse: seeded);
    }

    if (spec.paused) {
      if (_frozenEnd == null) {
        _frozenNow = now;
        _frozenEnd = _liveEnd(now, ignorePause: true);
      }
    } else {
      _frozenEnd = null;
      _frozenNow = null;
    }

    if (old != null && old.sweep != spec.sweep) {
      _sweepStart = null;
      _prevSweeps.clear();
      _viewEnd = null;
      _viewSpan = null;
    }
    if (old != null && old.cursor != spec.cursor) {
      _cursors = [];
    }
  }

  static bool _sameNumber(double a, double? b) {
    if (b == null) return false;
    if (a.isNaN && b.isNaN) return true;
    return a == b;
  }

  /// The current reading as a sample, with the time the document bound
  /// (null when the time is the moment of receipt).
  ({PlotSample sample, double? boundTime})? _valueSample(
      TrendSeriesSpec s, double now) {
    final raw = s.value;
    double? v;
    var q = s.quality;
    var t = s.time;
    if (raw is num) {
      v = raw.toDouble();
    } else if (raw is String) {
      v = double.tryParse(raw.trim());
    } else if (raw is Map) {
      final parsed = plotParseSample(raw);
      if (parsed == null) return null;
      v = parsed.v;
      if (raw.containsKey('q')) q = parsed.q;
      t = parsed.t ?? t;
    }
    if (v == null) return null;
    return (sample: PlotSample(t ?? now, v, q), boundTime: t);
  }

  /// Seeds or replaces the samples [raw] covers. Bare numbers are spaced
  /// `interval` apart and end at the newest timed sample of the data, or at
  /// [now] when the data carries no times.
  void _applyData(TrendBuffer buffer, List<dynamic> raw, double now) {
    final parsed = [
      for (final r in raw) plotParseSample(r),
    ].whereType<({double? t, double v, SampleQuality q})>().toList();
    if (parsed.isEmpty) return;
    double? newestTimed;
    var bare = 0;
    for (final s in parsed) {
      final t = s.t;
      if (t == null) {
        bare++;
      } else if (newestTimed == null || t > newestTimed) {
        newestTimed = t;
      }
    }
    final end = newestTimed ?? now;
    final step = spec.interval * 1000;
    var b = 0;
    final samples = <PlotSample>[];
    for (final s in parsed) {
      final t = s.t ?? end - (bare - 1 - b++) * step;
      samples.add(PlotSample(t, s.v, s.q));
    }
    samples.sort((a, c) => a.t.compareTo(c.t));
    final from = samples.first.t;
    final to = samples.last.t;
    final kept = buffer.toList();
    final merged = <PlotSample>[
      for (final s in kept)
        if (s.t < from) s,
      ...samples,
      for (final s in kept)
        if (s.t > to) s,
    ];
    buffer.replaceAll(merged);
  }

  /// Feeds the alarm tracker every sample newer than the last one fed. With
  /// [collapse] (history arrived through `data`) the history is fed without
  /// an event per past crossing: one event at most, for the level the newest
  /// sample leaves the series at.
  void _trackAlarm(int index, TrendSeriesSpec s, _SeriesState st,
      {bool collapse = false}) {
    final limits = s.measure.limits;
    if (s.reference || limits.isEmpty) {
      st.tracker = null;
      return;
    }
    final tracker = st.tracker ??= AlarmTracker(limits);
    tracker.limits = limits;
    tracker.deadband = s.measure.deadband;
    final b = st.buffer;
    if (b.length == 0) return;
    final before = tracker.level;
    double? lastValue;
    var i = b.upperBound(st.alarmTime);
    for (; i < b.length; i++) {
      final v = b.v(i);
      st.alarmTime = b.t(i);
      if (b.q(i) == SampleQuality.bad || !v.isFinite) continue;
      final previous = tracker.level;
      final level = tracker.update(v);
      lastValue = v;
      if (!collapse && level != previous) {
        _pendingEvents.add({
          'series': index,
          'level': level.name,
          'previous': previous.name,
          'value': v,
        });
      }
    }
    if (collapse && lastValue != null && tracker.level != before) {
      _pendingEvents.add({
        'series': index,
        'level': tracker.level.name,
        'previous': before.name,
        'value': lastValue,
      });
    }
    if (_pendingEvents.isNotEmpty) _scheduleEvents();
  }

  void _scheduleEvents() {
    if (_eventsScheduled) return;
    _eventsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _eventsScheduled = false;
      final events = List.of(_pendingEvents);
      _pendingEvents.clear();
      if (!mounted) return;
      final fire = widget.onLimit;
      if (fire == null) return;
      for (final e in events) {
        fire(e);
      }
    });
  }

  // ---------------------------------------------------------------------
  // Time and view

  void _restartTicker() {
    Duration? period;
    if (!spec.paused) {
      final ms = spec.windowMs / 600;
      period = Duration(
          milliseconds:
              (spec.sweep ? ms.clamp(33, 1000) : ms.clamp(100, 1000)).round());
    }
    if (spec.staleAfter != null) {
      const stale = Duration(seconds: 1);
      period = period == null || period > stale ? stale : period;
    }
    if (period == _tickerPeriod && (_ticker != null || period == null)) return;
    _ticker?.cancel();
    _ticker = null;
    _tickerPeriod = period;
    if (period != null) {
      _ticker = Timer.periodic(period, (_) {
        if (mounted) setState(() {});
      });
    }
  }

  /// The newest time a live view ends at: now, or a newer sample time.
  double _liveEnd(double now, {bool ignorePause = false}) {
    if (!ignorePause && spec.paused && _frozenEnd != null) return _frozenEnd!;
    var end = now;
    for (final st in _series) {
      final n = st.buffer.newestTime;
      if (n != null && n > end) end = n;
    }
    return end;
  }

  double _drawNow(double now) =>
      spec.paused && _frozenNow != null ? _frozenNow! : now;

  ({double start, double end}) _rollView(double now) {
    final span = _viewSpan ?? spec.windowMs;
    final end = _viewEnd ?? _liveEnd(now);
    return (start: end - span, end: end);
  }

  double? _firstSampleTime() {
    double? first;
    for (final st in _series) {
      if (st.buffer.length == 0) continue;
      final t = st.buffer.t(0);
      if (first == null || t < first) first = t;
    }
    return first;
  }

  /// The first crossing of the trigger level with time in [from]..[to].
  double? _findCrossing(double from, double to) {
    final trig = spec.trigger;
    if (trig == null || trig.series >= _series.length) return null;
    final b = _series[trig.series].buffer;
    if (b.length < 2) return null;
    var i = math.max(1, b.lowerBound(from));
    for (; i < b.length; i++) {
      final tb = b.t(i);
      if (tb > to) break;
      final va = b.v(i - 1);
      final vb = b.v(i);
      if (b.q(i - 1) == SampleQuality.bad || b.q(i) == SampleQuality.bad) {
        continue;
      }
      if (!va.isFinite || !vb.isFinite) continue;
      final crosses = trig.falling
          ? va > trig.level && vb <= trig.level
          : va < trig.level && vb >= trig.level;
      if (!crosses) continue;
      final ta = b.t(i - 1);
      final tc = vb == va ? tb : ta + (trig.level - va) / (vb - va) * (tb - ta);
      if (tc >= from && tc <= to) return tc;
    }
    return null;
  }

  void _advanceSweep(double now) {
    if (!spec.sweep || spec.paused) return;
    final w = spec.windowMs;
    final trig = spec.trigger;
    if (_sweepStart == null) {
      final first = _firstSampleTime();
      if (trig != null && first != null) {
        final tc = _findCrossing(first, now);
        if (tc != null) _sweepStart = tc - trig.position * w;
      }
      _sweepStart ??= first ?? now;
    }
    var guard = 0;
    while (now >= _sweepStart! + w && guard++ < 1000) {
      final end = _sweepStart! + w;
      if (trig != null) {
        final tc = _findCrossing(end + trig.position * w, now);
        if (tc != null) {
          _pushSweep(_sweepStart!);
          _sweepStart = tc - trig.position * w;
          continue;
        }
        // Waiting for a crossing: the completed sweep stays on screen for
        // up to one more window, then the sweep runs free.
        if (now < end + w) break;
      }
      _pushSweep(_sweepStart!);
      final k = ((now - end) / w).floor();
      _sweepStart = end + k * w;
    }
  }

  void _pushSweep(double start) {
    if (spec.persistence <= 0) {
      _prevSweeps.clear();
      return;
    }
    _prevSweeps.add(start);
    while (_prevSweeps.length > spec.persistence) {
      _prevSweeps.removeAt(0);
    }
  }

  /// Visible time range: the roll view, or the current sweep so far.
  ({double start, double end}) _visible(double now) {
    if (spec.sweep) {
      final s = _sweepStart ?? now;
      return (start: s, end: math.min(_drawNow(now), s + spec.windowMs));
    }
    return _rollView(now);
  }

  // ---------------------------------------------------------------------
  // Gestures

  double _timeAtX(double x, Rect plot, double now) {
    final f = ((x - plot.left) / plot.width).clamp(0.0, 1.0);
    if (spec.sweep) {
      return (_sweepStart ?? now) + f * spec.windowMs;
    }
    final v = _rollView(now);
    return v.start + f * (v.end - v.start);
  }

  double _xAtTime(double t, Rect plot, double now) {
    if (spec.sweep) {
      final s = _sweepStart ?? now;
      return plot.left + (t - s) / spec.windowMs * plot.width;
    }
    final v = _rollView(now);
    return plot.left + (t - v.start) / (v.end - v.start) * plot.width;
  }

  void _onTapUp(TapUpDetails d) {
    final plot = _box.plot;
    if (plot == null || spec.cursor == TrendCursor.none) return;
    if (!plot.inflate(4).contains(d.localPosition)) return;
    final now = _now();
    final x = d.localPosition.dx;
    setState(() {
      for (var i = 0; i < _cursors.length; i++) {
        if ((_xAtTime(_cursors[i], plot, now) - x).abs() < 12) {
          _cursors = [..._cursors]..removeAt(i);
          return;
        }
      }
      final t = _timeAtX(x, plot, now);
      if (spec.cursor == TrendCursor.single || _cursors.isEmpty) {
        _cursors = [t];
      } else if (_cursors.length == 1) {
        _cursors = [_cursors.first, t];
      } else {
        final da = (_xAtTime(_cursors[0], plot, now) - x).abs();
        final db = (_xAtTime(_cursors[1], plot, now) - x).abs();
        _cursors = da <= db ? [t, _cursors[1]] : [_cursors[0], t];
      }
    });
  }

  void _onDoubleTap() {
    setState(() {
      _viewEnd = null;
      _viewSpan = null;
    });
  }

  void _onScaleStart(ScaleStartDetails d) {
    final plot = _box.plot;
    if (plot == null) return;
    final now = _now();
    final v = _rollView(now);
    _gStartSpan = v.end - v.start;
    _gFocalTime = _timeAtX(d.localFocalPoint.dx, plot, now);
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    final plot = _box.plot;
    if (plot == null || _gStartSpan <= 0) return;
    final now = _now();
    final live = _liveEnd(now);
    final oldest = _firstSampleTime() ?? live - spec.windowMs;
    final maxSpan = math.max(spec.windowMs, live - oldest);
    final minSpan = math.max(10.0, spec.windowMs / 1000);
    final scale = d.horizontalScale > 0 ? d.horizontalScale : 1.0;
    final span = (_gStartSpan / scale).clamp(minSpan, maxSpan).toDouble();
    final f = ((d.localFocalPoint.dx - plot.left) / plot.width).clamp(0.0, 1.0);
    final end = _gFocalTime + (1 - f) * span;
    setState(() {
      _viewSpan = (span - spec.windowMs).abs() < 1e-6 ? null : span;
      _viewEnd = end >= live ? null : end;
    });
  }

  void _goLive() {
    setState(() => _viewEnd = null);
  }

  // ---------------------------------------------------------------------
  // Build

  PlotAxisSpec _axisOf(bool right) {
    final base = right ? spec.yAxisRight : spec.yAxis;
    PlotMeasure? m;
    for (final s in spec.series) {
      if (s.right != right || s.reference) continue;
      if (s.measure != PlotMeasure.none) {
        m = s.measure;
        break;
      }
    }
    if (m == null) return base;
    return base.withDefaults(
        min: m.min, max: m.max, unit: m.unit, decimals: m.decimals);
  }

  List<_SeriesView> _views(double now, ({double start, double end}) range,
      PlotAxisSpec left, PlotAxisSpec right) {
    final out = <_SeriesView>[];
    for (var i = 0; i < spec.series.length; i++) {
      final s = spec.series[i];
      final st = _series[i];
      final b = st.buffer;
      var i0 = b.lowerBound(range.start);
      final i1 = b.upperBound(range.end) - 1;
      // A held reading set before the window is still the reading inside it.
      if (s.hasValue && i1 >= 0 && i1 == i0 - 1 && i1 == b.length - 1) {
        i0 = i1;
      }
      PlotStats? stats;
      if (!s.reference && i1 >= i0) {
        stats = PlotStats.of(_goodValues(b, i0, i1));
      }
      final newest = b.newestTime;
      final staleAfter = spec.staleAfter;
      final stale = staleAfter != null &&
          newest != null &&
          now - newest > staleAfter * 1000;
      final axis = s.right ? right : left;
      out.add(_SeriesView(
        spec: s,
        state: st,
        stats: stats,
        lastIndex: i1 >= i0 ? i1 : -1,
        level: st.tracker?.level ?? AlarmLevel.normal,
        stale: stale,
        format: axis.format.withDecimals(s.measure.decimals),
        unit: s.measure.unit ?? axis.unit,
      ));
    }
    return out;
  }

  static Iterable<double> _goodValues(TrendBuffer b, int i0, int i1) sync* {
    for (var i = i0; i <= i1; i++) {
      if (b.q(i) == SampleQuality.bad) continue;
      final v = b.v(i);
      if (v.isFinite) yield v;
    }
  }

  void _scheduleSummary(Map<String, Object?> summary) {
    if (widget.writeSummary == null) return;
    final json = jsonEncode(summary);
    if (json == _lastSummaryJson) {
      _pendingSummary = null;
      _pendingSummaryJson = null;
      return;
    }
    _pendingSummary = summary;
    _pendingSummaryJson = json;
    if (_summaryCooldown != null || _summaryScheduled) return;
    _summaryScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _summaryScheduled = false;
      _flushSummary();
    });
  }

  void _flushSummary() {
    if (!mounted) return;
    final summary = _pendingSummary;
    final json = _pendingSummaryJson;
    final write = widget.writeSummary;
    if (summary == null || write == null) return;
    _pendingSummary = null;
    _pendingSummaryJson = null;
    _lastSummaryJson = json;
    write(summary);
    // At most one write per second; a change in between is written when
    // the second is over.
    _summaryCooldown = Timer(const Duration(seconds: 1), () {
      _summaryCooldown = null;
      if (_pendingSummary != null) _flushSummary();
    });
  }

  @override
  Widget build(BuildContext context) {
    final now = _now();
    _advanceSweep(now);
    final range = _visible(now);
    final left = _axisOf(false);
    final right = _axisOf(true);
    final views = _views(now, range, left, right);

    final entries = [
      for (final v in views)
        if (!v.spec.reference)
          plotSummaryEntry(
            label: v.spec.label,
            stats: v.stats,
            unit: v.unit,
            level: v.level,
            stale: v.stale,
          ),
    ];
    _scheduleSummary({'series': entries});
    final semantics = plotSemanticsText(
        null,
        entries,
        left.format.withDecimals(_firstDecimals()),
        widget.words ?? (_) => '');

    final scaler =
        MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    final labelStyle = TextStyle(
      fontSize: spec.labelSize,
      color: spec.labelColor,
    );

    final painter = _TrendPainter(
      spec: spec,
      views: views,
      left: left,
      right: right,
      now: _drawNow(now),
      range: range,
      liveRef: spec.sweep ? range.start : _liveEnd(now),
      origin: _origin,
      sweepStart: spec.sweep ? (_sweepStart ?? now) : null,
      prevSweeps: List.of(_prevSweeps),
      cursors: List.of(_cursors),
      fontSize: scaler.scale(spec.labelSize),
      box: _box,
      staleLabel: widget.staleLabel,
    );

    Widget plot = CustomPaint(
      painter: painter,
      size: Size.infinite,
    );
    final interactive = spec.cursor != TrendCursor.none || spec.zoom;
    if (interactive) {
      final zoom = spec.zoom && !spec.sweep;
      plot = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: spec.cursor == TrendCursor.none ? null : _onTapUp,
        onDoubleTap: zoom ? _onDoubleTap : null,
        onScaleStart: zoom ? _onScaleStart : null,
        onScaleUpdate: zoom ? _onScaleUpdate : null,
        child: plot,
      );
    }

    final overlay = <Widget>[];
    final box = _box.plot;
    if (_cursors.isNotEmpty && box != null) {
      overlay.add(Positioned(
        left: box.left + 6,
        top: box.top + 4,
        child: IgnorePointer(
          child: _readout(views, now, labelStyle),
        ),
      ));
    }
    if (!spec.sweep && _viewEnd != null) {
      overlay.add(Positioned(
        right: 4,
        top: (box?.top ?? 0) + 4,
        child: Semantics(
          button: true,
          label: widget.liveLabel.isEmpty ? null : widget.liveLabel,
          child: GestureDetector(
            onTap: _goLive,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: spec.primary,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                widget.liveLabel,
                style: TextStyle(
                  fontSize: spec.labelSize,
                  color: const Color(0xFFFFFFFF),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ));
    }

    final legend =
        spec.legendPosition == 'none' ? null : _legend(views, labelStyle);

    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (legend != null && spec.legendPosition == 'top') legend,
        Expanded(
          child: ClipRect(
            child: Stack(
              children: [
                Positioned.fill(child: plot),
                ...overlay,
              ],
            ),
          ),
        ),
        if (legend != null && spec.legendPosition == 'bottom') legend,
      ],
    );

    return Semantics(
      container: true,
      label: semantics,
      child: LayoutBuilder(builder: (context, constraints) {
        final width = spec.width ??
            (constraints.hasBoundedWidth ? constraints.maxWidth : 300.0);
        return SizedBox(width: width, height: spec.height, child: column);
      }),
    );
  }

  int? _firstDecimals() {
    for (final s in spec.series) {
      if (!s.reference && s.measure.decimals != null) return s.measure.decimals;
    }
    return null;
  }

  String _valueText(_SeriesView v, int index) {
    final b = v.state.buffer;
    if (index < 0 || index >= b.length) return '—';
    final q = b.q(index);
    final value = b.v(index);
    if (q == SampleQuality.bad || !value.isFinite) return '—';
    final unit = v.unit == null ? '' : ' ${v.unit}';
    final mark = q == SampleQuality.uncertain ? '?' : '';
    return '${v.format.readout(value)}$mark$unit';
  }

  Widget? _legend(List<_SeriesView> views, TextStyle style) {
    if (views.isEmpty) return null;
    final items = <Widget>[];
    for (final v in views) {
      final parts = <String>[if (v.spec.label.isNotEmpty) v.spec.label];
      if (!v.spec.reference) {
        for (final key in spec.legendValues) {
          if (key == 'last') {
            parts.add(_valueText(v, v.lastIndex));
          } else {
            final stats = v.stats;
            final unit = v.unit == null ? '' : ' ${v.unit}';
            parts.add(stats == null
                ? '$key —'
                : '$key ${v.format.readout(stats.value(key))}$unit');
          }
        }
        if (v.stale && widget.staleLabel.isNotEmpty) {
          parts.add(widget.staleLabel);
        }
      }
      final valueColor =
          v.level == AlarmLevel.normal ? style.color : spec.colors.of(v.level);
      items.add(Opacity(
        opacity: v.stale ? 0.5 : 1,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 12,
              height: 3,
              color: v.spec.reference
                  ? v.spec.color.withValues(alpha: 0.5)
                  : v.spec.color,
            ),
            const SizedBox(width: 4),
            Text(
              parts.join(' · '),
              style: style.copyWith(color: valueColor),
            ),
          ],
        ),
      ));
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Wrap(spacing: 12, runSpacing: 2, children: items),
    );
  }

  Widget _readout(List<_SeriesView> views, double now, TextStyle style) {
    final lines = <String>[];
    if (_cursors.length == 1) {
      final t = _cursors.first;
      lines.add(_timeText(t, now));
      for (final v in views) {
        final i = v.state.buffer.nearest(t);
        lines.add('${v.spec.label} ${_valueText(v, i)}'.trimLeft());
      }
    } else {
      final a = _cursors[0];
      final b = _cursors[1];
      lines.add('Δt ${_durationText(b - a)}');
      for (final v in views) {
        final buf = v.state.buffer;
        final ia = buf.nearest(a);
        final ib = buf.nearest(b);
        String dv = '—';
        if (ia >= 0 &&
            ib >= 0 &&
            buf.q(ia) != SampleQuality.bad &&
            buf.q(ib) != SampleQuality.bad &&
            buf.v(ia).isFinite &&
            buf.v(ib).isFinite) {
          final unit = v.unit == null ? '' : ' ${v.unit}';
          dv = '${v.format.readout(buf.v(ib) - buf.v(ia))}$unit';
        }
        lines.add('${v.spec.label} Δv $dv'.trimLeft());
      }
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: spec.onSurface.withValues(alpha: 0.82),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        lines.join('\n'),
        style: style.copyWith(color: const Color(0xFFFFFFFF)),
      ),
    );
  }

  String _timeText(double t, double now) {
    switch (spec.timeFormat) {
      case 'clock':
        return _clockLabel(t, 1000, seconds: true);
      case 'elapsed':
        return _elapsedLabel(t - (_origin ?? t), 1000);
      default:
        if (spec.sweep) return _durationText(t - (_sweepStart ?? now));
        return _relativeLabel(t - _liveEnd(now));
    }
  }
}

// ---------------------------------------------------------------------------
// Time labels

String _n(double v) => PlotNumberFormat.plain.readout(v);

/// `-5 min`, `-30 s`, `0`.
String _relativeLabel(double ms) {
  if (ms.abs() < 0.5) return '0';
  final sign = ms < 0 ? '-' : '';
  return '$sign${_durationText(ms.abs())}';
}

String _durationText(double ms) {
  final a = ms.abs();
  final sign = ms < 0 ? '-' : '';
  if (a < 0.5) return '0 s';
  if (a < 60000) return '$sign${_n(a / 1000)} s';
  if (a < 3600000) return '$sign${_n(a / 60000)} min';
  if (a < 86400000) return '$sign${_n(a / 3600000)} h';
  return '$sign${_n(a / 86400000)} d';
}

String _two(int v) => v.toString().padLeft(2, '0');

String _clockLabel(double t, double step, {bool seconds = false}) {
  final d = DateTime.fromMillisecondsSinceEpoch(t.round());
  final base = '${_two(d.hour)}:${_two(d.minute)}';
  if (step < 1000) {
    return '$base:${_two(d.second)}.${(d.millisecond ~/ 100)}';
  }
  if (seconds || step < 60000) return '$base:${_two(d.second)}';
  return base;
}

String _elapsedLabel(double ms, double step) {
  if (step < 1000) return '${_n(ms / 1000)} s';
  final total = (ms / 1000).round();
  final sign = total < 0 ? '-' : '';
  final a = total.abs();
  final h = a ~/ 3600;
  final m = (a % 3600) ~/ 60;
  final s = a % 60;
  if (h > 0) return '$sign$h:${_two(m)}:${_two(s)}';
  return '$sign$m:${_two(s)}';
}

const _timeSteps = <double>[
  10, 20, 50, 100, 200, 500, //
  1000, 2000, 5000, 10000, 15000, 30000, //
  60000, 120000, 300000, 600000, 900000, 1800000, //
  3600000, 7200000, 10800000, 21600000, 43200000, 86400000,
];

/// A time step for [spanMs] across [widthPx]: `xAxis.step` (seconds), about
/// `xAxis.ticks` intervals, or the smallest step leaving 40 px between ticks.
double _timeStep(PlotAxisSpec axis, double spanMs, double widthPx) {
  final fixed = axis.step;
  if (fixed != null) return fixed * 1000;
  final n = axis.ticks;
  final wanted = n != null ? spanMs / n : spanMs * 40 / math.max(1.0, widthPx);
  for (final s in _timeSteps) {
    if (s >= wanted) return s;
  }
  return _timeSteps.last * math.max(1, (wanted / _timeSteps.last).ceil());
}

// ---------------------------------------------------------------------------
// Painting

class _Run {
  const _Run(this.buffer, this.i0, this.i1, this.origin, this.span, this.alpha,
      {this.current = true});

  final TrendBuffer buffer;
  final int i0;
  final int i1;
  final double origin;
  final double span;
  final double alpha;
  final bool current;
}

class _TrendPainter extends CustomPainter {
  _TrendPainter({
    required this.spec,
    required this.views,
    required this.left,
    required this.right,
    required this.now,
    required this.range,
    required this.liveRef,
    required this.origin,
    required this.sweepStart,
    required this.prevSweeps,
    required this.cursors,
    required this.fontSize,
    required this.box,
    required this.staleLabel,
  });

  /// The mark painted beside a stale reading; empty paints none.
  final String staleLabel;

  final TrendSpec spec;
  final List<_SeriesView> views;
  final PlotAxisSpec left;
  final PlotAxisSpec right;
  final double now;
  final ({double start, double end}) range;
  final double liveRef;
  final double? origin;
  final double? sweepStart;
  final List<double> prevSweeps;
  final List<double> cursors;
  final double fontSize;
  final _PlotBox box;

  /// The runs of [b] to draw: the roll view, or the current sweep and the
  /// earlier ones kept by `persistence`.
  /// The time a held reading is drawn to: the present, or the end of the
  /// current sweep.
  double get _holdTime {
    final s = sweepStart;
    return s == null ? now : math.min(now, s + spec.windowMs);
  }

  List<_Run> _runs(TrendBuffer b, {bool held = false}) {
    if (b.length == 0) return const [];
    final w = spec.windowMs;
    final s = sweepStart;
    if (s == null) {
      final span = range.end - range.start;
      final i0 = math.max(0, b.lowerBound(range.start) - 1);
      final i1 = math.min(b.length - 1, b.upperBound(range.end));
      if (i1 < i0) return const [];
      return [_Run(b, i0, i1, range.start, span, 1)];
    }
    final out = <_Run>[];
    for (var k = 0; k < prevSweeps.length; k++) {
      final ps = prevSweeps[k];
      final i0 = b.lowerBound(ps);
      final i1 = b.upperBound(ps + w) - 1;
      if (i1 < i0) continue;
      final alpha = 0.12 + 0.3 * (k + 1) / (prevSweeps.length + 1);
      out.add(_Run(b, i0, i1, ps, w, alpha, current: false));
    }
    // A held reading set before this sweep continues into it.
    final first = b.lowerBound(s);
    final i0 = held ? math.max(0, first - 1) : first;
    final i1 = b.upperBound(math.min(now, s + w)) - 1;
    if (i1 >= i0) out.add(_Run(b, i0, i1, s, w, 1));
    return out;
  }

  ({double lo, double hi})? _dataRange(bool rightAxis, bool log) {
    var lo = double.infinity;
    var hi = double.negativeInfinity;
    for (final v in views) {
      if (v.spec.right != rightAxis) continue;
      for (final r in _runs(v.state.buffer, held: v.spec.hasValue)) {
        final b = r.buffer;
        for (var i = r.i0; i <= r.i1; i++) {
          if (b.q(i) == SampleQuality.bad) continue;
          final x = b.v(i);
          if (!x.isFinite || (log && x <= 0)) continue;
          if (x < lo) lo = x;
          if (x > hi) hi = x;
        }
      }
    }
    if (lo > hi) return null;
    return (lo: lo, hi: hi);
  }

  ({double lo, double hi}) _resolve(PlotAxisSpec axis, bool rightAxis) {
    final data = _dataRange(rightAxis, axis.isLog);
    if (data != null) return axis.resolve(data.lo, data.hi);
    final lo = axis.min ?? (axis.isLog ? 1.0 : 0.0);
    final hi = axis.max ?? (axis.isLog ? 10.0 : 1.0);
    return axis.resolve(lo, hi > lo ? hi : lo + 1);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final style = PlotLabelStyle(color: spec.labelColor, fontSize: fontSize);
    final labelH = style.measure('0').height;

    final usesRight = views.any((v) => v.spec.right);
    final usesLeft = views.any((v) => !v.spec.right) ||
        !usesRight ||
        !spec.references.isEmpty;
    final leftRange = _resolve(left, false);
    final rightRange = usesRight ? _resolve(right, true) : leftRange;

    var edge = 2.0;
    for (final v in views) {
      edge = math.max(edge, v.spec.strokeWidth / 2 + 1);
      if (v.spec.points != ChartPoints.none) {
        edge = math.max(edge, v.spec.pointRadius + 1);
      }
    }
    final yLabelsLeft = usesLeft && left.labels != PlotLabelMode.none;
    final yLabelsRight = usesRight && right.labels != PlotLabelMode.none;
    final xLabels = spec.xAxis.labels != PlotLabelMode.none;

    // Vertical insets first: they decide the plot height and so the ticks.
    final neededTop =
        (yLabelsLeft || yLabelsRight) ? math.max(edge, labelH / 2 + 1) : edge;
    final neededBottom = xLabels ? labelH + 5 : edge;
    var insets = plotClampInsets(
        spec.padding.resolve(
            EdgeInsets.fromLTRB(edge, neededTop, edge, neededBottom),
            EdgeInsets.fromLTRB(edge, neededTop, edge, neededBottom)),
        size);
    var plotH = math.max(1.0, size.height - insets.top - insets.bottom);

    ({List<double> values, double? step}) ticksOf(
            PlotAxisSpec a, ({double lo, double hi}) r) =>
        a.tickValues(r.lo, r.hi, legacyEqual: false, lengthPx: plotH);

    double widest(PlotAxisSpec a, ({double lo, double hi}) r) {
      final t = ticksOf(a, r);
      var w = 0.0;
      for (final v in t.values) {
        w = math.max(w, style.measure(a.tickLabel(v, t.step)).width);
      }
      return w;
    }

    final needLeft = yLabelsLeft ? widest(left, leftRange) + 6 : edge;
    final needRight = yLabelsRight ? widest(right, rightRange) + 6 : edge;
    final needed =
        EdgeInsets.fromLTRB(needLeft, neededTop, needRight, neededBottom);
    insets = plotClampInsets(spec.padding.resolve(needed, needed), size);
    plotH = math.max(1.0, size.height - insets.top - insets.bottom);
    final plot = Rect.fromLTRB(
        insets.left,
        insets.top,
        math.max(insets.left + 1, size.width - insets.right),
        insets.top + plotH);
    box.plot = plot;

    final leftScale =
        ChartScale(plot, leftRange.lo, leftRange.hi, log: left.isLog);
    final rightScale =
        ChartScale(plot, rightRange.lo, rightRange.hi, log: right.isLog);
    final leftTicks = ticksOf(left, leftRange);
    final rightTicks = ticksOf(right, rightRange);

    // Time axis.
    final span = sweepStart != null ? spec.windowMs : range.end - range.start;
    final viewStart = sweepStart ?? range.start;
    final viewEnd = viewStart + span;
    double xOfTime(double t) => plot.left + (t - viewStart) / span * plot.width;
    final step = _timeStep(spec.xAxis, span, plot.width);
    final xTicks = <double>[];
    final xTexts = <String>[];
    _timeTicks(viewStart, viewEnd, step, xTicks, xTexts);

    if (spec.showGrid) {
      final gridTicks = usesLeft ? leftTicks.values : rightTicks.values;
      final gridScale = usesLeft ? leftScale : rightScale;
      plotPaintGrid(canvas, plot, [for (final t in gridTicks) gridScale.y(t)],
          [for (final t in xTicks) xOfTime(t)], spec.gridColor);
    }

    // References: the document's on the left axis, plus each series'
    // measure limits and normal band on its own axis.
    var leftRefs = spec.references;
    var rightRefs = ChartReferences.none;
    for (final v in views) {
      if (v.spec.reference) continue;
      if (v.spec.right) {
        rightRefs =
            plotMeasureReferences(v.spec.measure, spec.colors, rightRefs);
      } else {
        leftRefs = plotMeasureReferences(v.spec.measure, spec.colors, leftRefs);
      }
    }
    chartPaintBands(
        canvas, leftScale, leftRefs, spec.colors.neutral, spec.labelColor);
    if (usesRight) {
      chartPaintBands(
          canvas, rightScale, rightRefs, spec.colors.neutral, spec.labelColor);
    }

    final labelStyle =
        PlotLabelStyle(color: spec.labelColor, fontSize: fontSize);
    for (final m in spec.markers) {
      if (m.t < viewStart || m.t > viewEnd) continue;
      plotPaintVerticalLine(canvas, plot, xOfTime(m.t),
          m.color ?? spec.colors.neutral, m.label, labelStyle);
    }

    final clipMarks = <({double x, bool top})>[];
    canvas.save();
    canvas.clipRect(plot);
    // Reference traces first, so the measured series sit on top.
    final order = [
      ...views.where((v) => v.spec.reference),
      ...views.where((v) => !v.spec.reference),
    ];
    for (final v in order) {
      final scale = v.spec.right ? rightScale : leftScale;
      for (final run in _runs(v.state.buffer, held: v.spec.hasValue)) {
        _paintRun(canvas, plot, scale, v, run, clipMarks);
      }
    }
    canvas.restore();

    chartPaintLines(
        canvas, leftScale, leftRefs, spec.colors.neutral, spec.labelColor);
    if (usesRight) {
      chartPaintLines(
          canvas, rightScale, rightRefs, spec.colors.neutral, spec.labelColor);
    }
    plotPaintClipMarks(canvas, plot, clipMarks, spec.colors.neutral);

    // Last-point markers and stale marks, outside the clip so a marker on
    // the plot edge is whole.
    for (final v in views) {
      _paintLast(
          canvas, plot, v.spec.right ? rightScale : leftScale, v, labelStyle);
    }

    if (yLabelsLeft) {
      final w = widest(left, leftRange);
      if (insets.left >= w + 2) {
        plotPaintYLabels(canvas, plot, leftTicks.values, leftScale.y,
            (t) => left.tickLabel(t, leftTicks.step), style);
      }
    }
    if (yLabelsRight) {
      final w = widest(right, rightRange);
      if (insets.right >= w + 2) {
        plotPaintYLabels(canvas, plot, rightTicks.values, rightScale.y,
            (t) => right.tickLabel(t, rightTicks.step), style,
            right: true);
      }
    }
    if (xLabels && insets.bottom >= labelH + 3) {
      plotPaintXLabels(canvas, plot, size, [for (final t in xTicks) xOfTime(t)],
          xTexts, style, spec.xAxis.labels, spec.xAxis.labelEvery);
    }

    // Cursors.
    final cursorPaint = Paint()
      ..color = spec.primary
      ..strokeWidth = 1.2;
    for (var i = 0; i < cursors.length; i++) {
      final x = xOfTime(cursors[i]);
      if (x < plot.left - 0.5 || x > plot.right + 0.5) continue;
      canvas.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), cursorPaint);
      if (cursors.length == 2) {
        final p = style.layout(i == 0 ? 'A' : 'B',
            color: spec.primary, weight: FontWeight.w700);
        p.paint(canvas, Offset(x + 3, plot.bottom - p.height - 1));
      }
    }
  }

  void _timeTicks(double start, double end, double step, List<double> ticks,
      List<String> texts) {
    if (step <= 0 || end <= start) return;
    final sweep = sweepStart != null;
    final fmt = spec.timeFormat;
    if (fmt == 'clock') {
      final offset = DateTime.fromMillisecondsSinceEpoch(start.round())
          .timeZoneOffset
          .inMilliseconds
          .toDouble();
      var t = ((start + offset) / step).ceil() * step - offset;
      for (var n = 0; t <= end + 1e-6 && n < 500; n++, t += step) {
        ticks.add(t);
        texts.add(_clockLabel(t, step));
      }
      return;
    }
    if (fmt == 'elapsed' && !sweep) {
      final o = origin ?? start;
      var t = o + ((start - o) / step).ceil() * step;
      for (var n = 0; t <= end + 1e-6 && n < 500; n++, t += step) {
        ticks.add(t);
        texts.add(_elapsedLabel(t - o, step));
      }
      return;
    }
    if (sweep) {
      for (var k = 0; start + k * step <= end + 1e-6 && k < 500; k++) {
        ticks.add(start + k * step);
        texts.add(fmt == 'elapsed'
            ? _elapsedLabel(k * step, step)
            : (k == 0 ? '0' : _durationText(k * step)));
      }
      return;
    }
    // Relative: anchored to the live end, so the labels stay in place while
    // the data rolls under them.
    final ref = liveRef;
    final kFirst = ((ref - end) / step - 1e-9).ceil();
    final kLast = ((ref - start) / step + 1e-9).floor();
    for (var k = kLast; k >= kFirst && kLast - k < 500; k--) {
      final t = ref - k * step;
      ticks.add(t);
      texts.add(_relativeLabel(t - ref));
    }
  }

  void _paintRun(Canvas canvas, Rect plot, ChartScale scale, _SeriesView v,
      _Run run, List<({double x, bool top})> clipMarks) {
    final b = run.buffer;
    final s = v.spec;
    double xOf(int i) =>
        plot.left + (b.t(i) - run.origin) / run.span * plot.width;
    final log = scale.log;
    final gapMs = spec.gapAfter * 1000;

    var alpha = run.alpha;
    if (s.reference) alpha *= 0.5;
    if (v.stale) alpha *= 0.4;
    final base = s.color.withValues(alpha: s.color.a * alpha);

    // Continuous pieces: broken at bad samples, unplottable values and gaps.
    final pieces = <(int, int)>[];
    int? a;
    for (var i = run.i0; i <= run.i1; i++) {
      final val = b.v(i);
      final drawable =
          b.q(i) != SampleQuality.bad && val.isFinite && !(log && val <= 0);
      if (!drawable) {
        if (a != null) pieces.add((a, i - 1));
        a = null;
        continue;
      }
      if (a != null && b.t(i) - b.t(i - 1) > gapMs) {
        pieces.add((a, i - 1));
        a = i;
        continue;
      }
      a ??= i;
    }
    if (a != null) pieces.add((a, run.i1));

    final paths = <Path>[];
    final dotPaint = Paint()..style = PaintingStyle.fill;
    final dots = <Offset>[];
    var lastClipX = double.negativeInfinity;
    for (final (pa, pb) in pieces) {
      final n = pb - pa + 1;
      final columns = (xOf(pb) - xOf(pa)).abs().ceil() + 1;
      List<int> idx;
      if (n > columns && spec.reduction != TrendReduction.none) {
        final rel = spec.reduction == TrendReduction.lttb
            ? plotReduceLttb(
                n, (k) => xOf(pa + k), (k) => b.v(pa + k), math.max(3, columns))
            : plotReduceMinMax(n, (k) => xOf(pa + k), (k) => b.v(pa + k));
        idx = [for (final k in rel) pa + k];
      } else {
        idx = [for (var i = pa; i <= pb; i++) i];
      }
      final pts = [for (final i in idx) Offset(xOf(i), scale.y(b.v(i)))];
      // A reading that has not changed is held: flat from the newest stored
      // sample to the present. A held stretch is never a gap.
      final hold = s.hasValue &&
          run.current &&
          pb == b.length - 1 &&
          _holdTime > b.t(pb);
      if (hold) {
        idx = [...idx, pb];
        pts.add(Offset(
            plot.left + (_holdTime - run.origin) / run.span * plot.width,
            pts.last.dy));
      }

      if (run.current) {
        for (var k = 0; k < idx.length; k++) {
          final val = b.v(idx[k]);
          final above = val > scale.hi;
          final below = val < scale.lo;
          if (!above && !below) continue;
          final x = pts[k].dx;
          if (x < plot.left || x > plot.right) continue;
          if ((x - lastClipX).abs() < 8) continue;
          lastClipX = x;
          clipMarks.add((x: x, top: above));
        }
      }

      if (pts.length == 1) {
        dots.add(pts.first);
        continue;
      }
      // Sub-runs of solid and dashed (uncertain) segments.
      var cur = <Offset>[pts.first];
      bool? dashed;
      for (var k = 1; k < pts.length; k++) {
        final d = b.q(idx[k - 1]) == SampleQuality.uncertain ||
            b.q(idx[k]) == SampleQuality.uncertain;
        dashed ??= d;
        if (d != dashed) {
          paths.add(_pathOf(cur, s.curve, dashed));
          cur = [pts[k - 1]];
          dashed = d;
        }
        cur.add(pts[k]);
      }
      paths.add(_pathOf(cur, s.curve, dashed ?? false));

      if (s.points == ChartPoints.all && s.pointRadius > 0) {
        for (var k = 0; k < pts.length - (hold ? 1 : 0); k++) {
          final uncertain = b.q(idx[k]) == SampleQuality.uncertain;
          canvas.drawCircle(
              pts[k],
              s.pointRadius,
              Paint()
                ..color = base
                ..style = uncertain ? PaintingStyle.stroke : PaintingStyle.fill
                ..strokeWidth = 1.2);
        }
      }
    }

    void stroke(Color color) {
      final paint = Paint()
        ..color = color
        ..strokeWidth = s.strokeWidth
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      for (final path in paths) {
        canvas.drawPath(path, paint);
      }
      dotPaint.color = color;
      for (final d in dots) {
        canvas.drawCircle(d, math.max(1.5, s.strokeWidth), dotPaint);
      }
    }

    stroke(base);

    // Beyond a limit the trace takes the alarm colour (§10.2.4).
    final limits = s.measure.limits;
    if (!s.reference && !limits.isEmpty && !scale.log) {
      void beyond(double? limit, bool high, Color color) {
        if (limit == null) return;
        final y = scale.y(limit);
        if (!y.isFinite) return;
        final region = high
            ? Rect.fromLTRB(plot.left, plot.top - 50, plot.right, y)
            : Rect.fromLTRB(plot.left, y, plot.right, plot.bottom + 50);
        if (region.height <= 0) return;
        canvas.save();
        canvas.clipRect(region);
        stroke(color.withValues(alpha: color.a * alpha));
        canvas.restore();
      }

      beyond(limits.high, true, spec.colors.warning);
      beyond(limits.low, false, spec.colors.warning);
      beyond(limits.highHigh, true, spec.colors.error);
      beyond(limits.lowLow, false, spec.colors.error);
    }
  }

  Path _pathOf(List<Offset> pts, ChartCurve curve, bool dashed) {
    final path = chartLinePath(pts, curve);
    return dashed ? _dash(path) : path;
  }

  static Path _dash(Path src, {double on = 5, double off = 4}) {
    final out = Path();
    for (final m in src.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        out.addPath(m.extractPath(d, math.min(d + on, m.length)), Offset.zero);
        d += on + off;
      }
    }
    return out;
  }

  void _paintLast(Canvas canvas, Rect plot, ChartScale scale, _SeriesView v,
      PlotLabelStyle style) {
    final b = v.state.buffer;
    final i = v.lastIndex;
    if (i < 0 || i >= b.length) return;
    final val = b.v(i);
    if (b.q(i) == SampleQuality.bad || !val.isFinite) return;
    final origin = sweepStart ?? range.start;
    final span = sweepStart != null ? spec.windowMs : range.end - range.start;
    // The newest reading of a held series sits at the present.
    final t = v.spec.hasValue && i == b.length - 1
        ? math.max(_holdTime, b.t(i))
        : b.t(i);
    final x = plot.left + (t - origin) / span * plot.width;
    final y = scale.y(val);
    if (!y.isFinite || x < plot.left - 0.5 || x > plot.right + 0.5) return;
    final yc = y.clamp(plot.top, plot.bottom).toDouble();
    final s = v.spec;
    var alpha = s.reference ? 0.5 : 1.0;
    if (v.stale) alpha *= 0.4;
    if (s.points == ChartPoints.last && s.pointRadius > 0) {
      final color =
          v.level == AlarmLevel.normal ? s.color : spec.colors.of(v.level);
      final uncertain = b.q(i) == SampleQuality.uncertain;
      canvas.drawCircle(
          Offset(x, yc),
          s.pointRadius,
          Paint()
            ..color = color.withValues(alpha: color.a * alpha)
            ..style = uncertain ? PaintingStyle.stroke : PaintingStyle.fill
            ..strokeWidth = 1.5);
    }
    if (v.stale && staleLabel.isNotEmpty) {
      final p = style.layout(staleLabel, color: spec.labelColor);
      var lx = x + 5;
      if (lx + p.width > plot.right) lx = x - 5 - p.width;
      var ly = yc - p.height - 2;
      if (ly < plot.top) ly = yc + 2;
      p.paint(canvas, Offset(lx, ly));
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
