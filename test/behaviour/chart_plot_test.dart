// Value axis, joins, markers and references (spec §10.2.1) for `chart` and
// `graph`.
//
// The rule helpers are checked directly; the widgets are rendered and their
// pixels read, because a setting that parses and changes nothing on screen is
// the failure this feature exists to remove (a sensor's ±7 ppm noise drawn at
// full height, a 120-point trend drawn as 120 dots, a threshold that cannot be
// shown).

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/chart_plot.dart';

import 'painted_probe.dart';

const _red = Color(0xFFFF0000);
const _green = Color(0xFF00C000);
const _blue = Color(0xFF0000FF);

/// Rows that hold at least one pixel of [colour].
({int top, int bottom})? _rows(Painted p, Color colour, {int tolerance = 40}) {
  int? top;
  int? bottom;
  for (var y = 0; y < p.height; y++) {
    for (var x = 0; x < p.width; x++) {
      final c = p.at(x, y);
      if (c.a < 0.5) continue;
      if (((c.r - colour.r) * 255).abs() <= tolerance &&
          ((c.g - colour.g) * 255).abs() <= tolerance &&
          ((c.b - colour.b) * 255).abs() <= tolerance) {
        top ??= y;
        bottom = y;
        break;
      }
    }
  }
  if (top == null) return null;
  return (top: top, bottom: bottom!);
}

void main() {
  group('value axis', () {
    test('automatic ends come from the data', () {
      final r = ChartValueAxis.none.resolve(500, 510);
      expect(r.lo, 500);
      expect(r.hi, 510);
    });

    test('minSpan widens a narrow range around its centre', () {
      final r = const ChartValueAxis(minSpan: 200).resolve(500, 510);
      expect(r.lo, closeTo(405, 1e-9));
      expect(r.hi, closeTo(605, 1e-9));
    });

    test('minSpan leaves a range already wide enough alone', () {
      final r = const ChartValueAxis(minSpan: 200).resolve(400, 900);
      expect((r.lo, r.hi), (400.0, 900.0));
    });

    test('fixed ends win, and minSpan grows from a fixed end', () {
      expect(const ChartValueAxis(min: 400, max: 2000).resolve(500, 510),
          (lo: 400.0, hi: 2000.0));
      expect(const ChartValueAxis(min: 0, minSpan: 50).resolve(10, 12),
          (lo: 0.0, hi: 50.0));
    });

    test('max not greater than min is ignored', () {
      expect(const ChartValueAxis(min: 10, max: 10).resolve(1, 5),
          (lo: 1.0, hi: 5.0));
    });

    test('a flat series sits in the middle', () {
      expect(ChartValueAxis.none.resolve(7, 7), (lo: 6.0, hi: 8.0));
    });

    test('bars include zero', () {
      expect(ChartValueAxis.none.resolve(3, 9, includeZero: true),
          (lo: 0.0, hi: 9.0));
      expect(ChartValueAxis.none.resolve(-4, -1, includeZero: true),
          (lo: -4.0, hi: 0.0));
    });

    test('labels carry the unit', () {
      expect(const ChartValueAxis(unit: 'ppm').label(1000), '1000 ppm');
      expect(ChartValueAxis.none.label(1.5), '1.5');
    });

    test('reads the document shape and ignores junk', () {
      final a = ChartValueAxis.fromMap(
          {'min': 400, 'max': '2000', 'minSpan': -1, 'unit': ''});
      expect(a.min, 400);
      expect(a.max, 2000);
      expect(a.minSpan, isNull);
      expect(a.unit, isNull);
      expect(ChartValueAxis.fromMap('nope').min, isNull);
    });
  });

  group('joins', () {
    // A flat run followed by a jump: the case where an ordinary spline swings
    // past the data and draws a dip and a peak that never happened.
    const pts = [
      Offset(0, 100),
      Offset(10, 100),
      Offset(20, 100),
      Offset(30, 0),
      Offset(40, 0),
    ];

    test('monotone never leaves the range of the data', () {
      final b = chartLinePath(pts, ChartCurve.monotone).getBounds();
      expect(b.top, greaterThanOrEqualTo(-1e-6));
      expect(b.bottom, lessThanOrEqualTo(100 + 1e-6));
    });

    test('monotone is not the straight line', () {
      final straight = chartLinePath(pts, ChartCurve.linear);
      final smooth = chartLinePath(pts, ChartCurve.monotone);
      final a = straight.computeMetrics().fold<double>(0, (s, m) => s + m.length);
      final b = smooth.computeMetrics().fold<double>(0, (s, m) => s + m.length);
      expect((a - b).abs(), greaterThan(0.01));
    });

    test('step holds each value until the next point', () {
      final metrics = chartLinePath(
              const [Offset(0, 10), Offset(10, 20)], ChartCurve.step)
          .computeMetrics()
          .single;
      final mid = metrics.getTangentForOffset(5)!.position;
      expect(mid, const Offset(5, 10));
    });

    test('unknown names parse to null so the chart default applies', () {
      expect(ChartCurve.parse('spline'), isNull);
      expect(ChartPoints.parse('some'), isNull);
    });
  });

  group('references', () {
    test('entries without their numbers are skipped; bands are ordered', () {
      final refs = ChartReferences.fromRaw(
        [
          {'value': 1000, 'label': 'Ventilate'},
          {'label': 'no value'},
          {'value': '1500', 'dashed': false},
        ],
        [
          {'from': 2000, 'to': 1500},
          {'from': 1},
        ],
        (_) => null,
      );
      expect(refs.lines.map((l) => l.value), [1000, 1500]);
      expect(refs.lines.first.dashed, isTrue);
      expect(refs.lines.last.dashed, isFalse);
      expect(refs.bands.single.from, 1500);
      expect(refs.bands.single.to, 2000);
    });

    test('a label is painted for each line and band inside the range', () {
      final recorder = ui.PictureRecorder();
      final canvas = _CountingCanvas(Canvas(recorder));
      final scale = ChartScale(const Rect.fromLTWH(0, 0, 200, 100), 400, 2000);
      final refs = ChartReferences.fromRaw(
        [
          {'value': 1000, 'label': 'Ventilate'},
          {'value': 3000, 'label': 'off scale'},
        ],
        [
          {'from': 1500, 'to': 2500, 'label': 'Drowsy'},
        ],
        (_) => null,
      );
      chartPaintBands(canvas, scale, refs, _red, _red);
      chartPaintLines(canvas, scale, refs, _red, _red);
      expect(canvas.paragraphs, 2,
          reason: 'one label for the band and one for the line in range; the '
              'line at 3000 is outside 400..2000');
      recorder.endRecording();
    });
  });

  group('chart draws the settings', () {
    final live = <MCPUIRuntime>[];
    tearDown(() {
      for (final r in live) {
        r.destroy();
      }
      live.clear();
    });
    var seq = 0;

    Future<(Painted, MCPUIRuntime)> render(
      WidgetTester tester,
      Map<String, dynamic> widget, {
      Map<String, dynamic>? initialState,
    }) async {
      final key = ValueKey('chart-plot-${seq++}');
      final runtime = MCPUIRuntime();
      live.add(runtime);
      final definition = <String, dynamic>{'type': 'page', 'content': widget};
      if (initialState != null) {
        definition['runtime'] = {
          'services': {
            'state': {'initialState': initialState},
          },
        };
      }
      await runtime.initialize(definition);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: isolated(
              SizedBox(width: 400, height: 300, child: runtime.buildUI()),
              key: key,
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1200));
      late Painted painted;
      await tester.runAsync(() async {
        painted = await paintedOf(tester, find.byKey(key));
      });
      return (painted, runtime);
    }

    Map<String, dynamic> line(List<num> values, {Map<String, dynamic>? options}) =>
        {
          'type': 'chart',
          'chartType': 'line',
          'width': 380,
          'height': 280,
          'showLegend': false,
          'data': {
            'labels': [for (var i = 0; i < values.length; i++) '$i'],
            'datasets': [
              {
                'label': 's',
                'data': values,
                'borderColor': '#FF0000',
                'backgroundColor': '#FF0000',
              },
            ],
          },
          'options': {'animation': {'duration': 0}, ...?options},
        };

    // Sensor noise: 500 ± 5.
    const noise = [500, 505, 495, 503, 497, 505, 495];

    testWidgets('a fixed range keeps sensor noise small', (tester) async {
      final (auto, _) = await render(tester, line(noise));
      final (fixed, _) = await render(
          tester,
          line(noise, options: {
            'yAxis': {'min': 400, 'max': 2000},
          }));
      final a = _rows(auto, _red)!;
      final f = _rows(fixed, _red)!;
      expect(f.bottom - f.top, lessThan((a.bottom - a.top) / 4),
          reason: '±5 on a 400..2000 axis is a near-flat line; on the '
              'automatic axis it fills the height');
    });

    testWidgets('minSpan keeps noise small without fixing the ends',
        (tester) async {
      final (auto, _) = await render(tester, line(noise));
      final (spanned, _) = await render(
          tester, line(noise, options: {'yAxis': {'minSpan': 200}}));
      expect(_rows(spanned, _red)!.bottom - _rows(spanned, _red)!.top,
          lessThan((_rows(auto, _red)!.bottom - _rows(auto, _red)!.top) / 4));
    });

    testWidgets('points: none draws fewer marker pixels than all',
        (tester) async {
      final values = [for (var i = 0; i < 60; i++) 10 + (i % 7)];
      final (all, _) = await render(tester, line(values));
      final (none, _) =
          await render(tester, line(values, options: {'points': 'none'}));
      expect(none.count(_red), lessThan(all.count(_red)));
    });

    testWidgets('a reference line and band are drawn in their colours',
        (tester) async {
      final (p, _) = await render(
          tester,
          line(noise, options: {
            'yAxis': {'min': 400, 'max': 2000},
            'referenceLines': [
              {'value': 1000, 'color': '#0000FF', 'dashed': false},
            ],
            'referenceBands': [
              {'from': 1500, 'to': 2000, 'color': '#00C000'},
            ],
          }));
      expect(p.count(_blue, tolerance: 80), greaterThan(150),
          reason: 'the 1000 threshold line is missing');
      expect(p.count(_green), greaterThan(500),
          reason: 'the 1500..2000 band is missing');
    });

    testWidgets('a reference outside the range is not drawn', (tester) async {
      final (p, _) = await render(
          tester,
          line(noise, options: {
            'yAxis': {'min': 400, 'max': 900},
            'referenceLines': [
              {'value': 1000, 'color': '#0000FF', 'dashed': false},
            ],
          }));
      expect(p.count(_blue), 0);
    });

    testWidgets('a live series of the same length is redrawn', (tester) async {
      final widget = line(const [0])
        ..['data'] = {
          'labels': ['a', 'b', 'c', 'd'],
          'datasets': [
            {'label': 's', 'data': '{{v}}', 'borderColor': '#FF0000'},
          ],
        };
      final (before, runtime) = await render(tester, widget, initialState: {
        'v': [1, 1, 1, 10],
      });
      runtime.stateManager.set('v', [10, 1, 1, 1]);
      await tester.pump();
      await tester.pump();
      late Painted after;
      await tester.runAsync(() async {
        after = await paintedOf(
            tester, find.byKey(ValueKey('chart-plot-${seq - 1}')));
      });
      expect(difference(before, after), greaterThan(0.001),
          reason: 'four values in, four values out — the chart must still '
              'show the new ones');
    });
  });

  group('graph draws the settings', () {
    final live = <MCPUIRuntime>[];
    tearDown(() {
      for (final r in live) {
        r.destroy();
      }
      live.clear();
    });
    var seq = 0;

    Future<Painted> render(WidgetTester tester, Map<String, dynamic> g) async {
      final key = ValueKey('graph-plot-${seq++}');
      final runtime = MCPUIRuntime();
      live.add(runtime);
      await runtime.initialize({'type': 'page', 'content': g});
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(child: isolated(runtime.buildUI(), key: key)),
        ),
      ));
      await tester.pump();
      late Painted painted;
      await tester.runAsync(() async {
        painted = await paintedOf(tester, find.byKey(key));
      });
      return painted;
    }

    Map<String, dynamic> graph(Map<String, dynamic> extra) => {
          'type': 'graph',
          'width': 360,
          'height': 240,
          'lineColor': '#FF0000',
          'fillColor': '#00000000',
          'data': [500, 505, 495, 503, 497, 505, 495],
          ...extra,
        };

    testWidgets('yAxis keeps a rolling buffer flat when it is flat',
        (tester) async {
      final auto = await render(tester, graph({}));
      final fixed = await render(tester, graph({
        'yAxis': {'min': 400, 'max': 2000},
      }));
      expect(_rows(fixed, _red)!.bottom - _rows(fixed, _red)!.top,
          lessThan((_rows(auto, _red)!.bottom - _rows(auto, _red)!.top) / 4));
    });

    testWidgets('a reference line is drawn', (tester) async {
      final p = await render(tester, graph({
        'yAxis': {'min': 400, 'max': 2000},
        'referenceLines': [
          {'value': 1000, 'color': '#0000FF', 'dashed': false},
        ],
      }));
      expect(p.count(_blue, tolerance: 80), greaterThan(150));
    });

    testWidgets('area and scatter draw, and a single value does not break',
        (tester) async {
      expect((await render(tester, graph({'chartType': 'area'}))).count(_red),
          greaterThan(30));
      expect(
          (await render(tester, graph({'chartType': 'scatter'}))).count(_red),
          greaterThan(30));
      expect(
          (await render(tester, graph({'data': [5]}))).count(_red),
          greaterThan(10));
    });
  });
}

/// Counts the paragraphs painted through it.
class _CountingCanvas implements Canvas {
  _CountingCanvas(this._inner);

  final Canvas _inner;
  int paragraphs = 0;

  @override
  void drawParagraph(ui.Paragraph paragraph, Offset offset) {
    paragraphs++;
    _inner.drawParagraph(paragraph, offset);
  }

  @override
  void drawRect(Rect rect, Paint paint) => _inner.drawRect(rect, paint);

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) =>
      _inner.drawLine(p1, p2, paint);

  // The reference painters use only the three calls above.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
