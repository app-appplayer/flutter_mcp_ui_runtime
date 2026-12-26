// `xyPlot` (spec §10.35): numeric axes (log allowed), both data shapes,
// cursor readout, zoom and the summary.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/xy_plot_factory.dart';

import 'painted_probe.dart';
import '../support/host_parts/built_in_host_parts.dart';

const _red = Color(0xFFFF0000);

void main() {
  final live = <MCPUIRuntime>[];
  tearDown(() {
    for (final r in live) {
      r.destroy();
    }
    live.clear();
  });

  final key = UniqueKey();

  Future<MCPUIRuntime> render(WidgetTester tester, Map<String, dynamic> plot,
      {Map<String, dynamic>? state, bool words = false}) async {
    final runtime = MCPUIRuntime();
    live.add(runtime);
    if (words) runtime.engine.capabilities = BuiltInHostParts.all();
    runtime.registerWidget('xyPlot', XyPlotWidgetFactory());
    await runtime.initialize({
      'type': 'page',
      if (state != null)
        'runtime': {
          'services': {
            'state': {'initialState': state},
          },
        },
      'content': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {'type': 'xyPlot', 'width': 400, ...plot},
        ],
      },
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
            alignment: Alignment.topLeft,
            child: isolated(runtime.buildUI(), key: key)),
      ),
    ));
    await tester.pump();
    await tester.pump();
    return runtime;
  }

  XyPlotViewState stateOf(WidgetTester tester) =>
      tester.state<XyPlotViewState>(find.byType(XyPlotView));

  const diode = [
    [0.1, 0.000001],
    [0.3, 0.00005],
    [0.5, 0.002],
    [0.6, 0.02],
    [0.7, 0.2],
  ];

  test('both data shapes read the same points, in the given order', () {
    final pairs = xyParsePoints([
      [3, 1],
      [1, 2],
    ]);
    final objects = xyParsePoints([
      {'x': 3, 'y': 1},
      {'x': 1, 'y': 2},
    ]);
    expect(pairs, const [Offset(3, 1), Offset(1, 2)]);
    expect(objects, pairs);
    expect(
        xyParsePoints([
          [1],
          {'x': 2},
        ]).every((o) => o.dx.isNaN || o.dy.isNaN),
        isTrue);
  });

  testWidgets('a log y axis has a tick at every power of ten', (tester) async {
    await render(tester, {
      'series': [
        {'label': 'Measured', 'data': '{{curve}}', 'points': 'all'},
      ],
      'xAxis': {'unit': 'V'},
      'yAxis': {
        'unit': 'A',
        'scale': 'log',
        'format': {'prefix': 'si'},
      },
    }, state: {
      'curve': diode
    });
    final l = stateOf(tester).layout!;
    expect(l.y.lo, closeTo(1e-6, 1e-12));
    expect(l.y.hi, closeTo(1, 1e-12));
    expect(l.yTicks.length, 7);
    for (var i = 0; i < 7; i++) {
      expect(
          l.yTicks[i],
          closeTo(1e-6 * [1, 10, 100, 1e3, 1e4, 1e5, 1e6][i],
              1e-6 * [1, 10, 100, 1e3, 1e4, 1e5, 1e6][i] * 1e-9));
    }
    expect(l.y.log, isTrue);
    expect(l.x.log, isFalse);
    expect(l.plot.left, greaterThan(20),
        reason: 'automatic padding leaves room for the value labels');
  });

  testWidgets('pairs and objects draw the same line', (tester) async {
    Map<String, dynamic> plot(Object data) => {
          'legend': {'position': 'none'},
          'cursor': 'none',
          'series': [
            {'data': data, 'color': '#FF0000', 'strokeWidth': 3},
          ],
        };
    await render(
        tester,
        plot(const [
          [0, 0],
          [5, 10],
          [10, 3],
        ]));
    late Painted a;
    await tester.runAsync(() async {
      a = await paintedOf(tester, find.byKey(key));
    });
    await render(
        tester,
        plot(const [
          {'x': 0, 'y': 0},
          {'x': 5, 'y': 10},
          {'x': 10, 'y': 3},
        ]));
    late Painted b;
    await tester.runAsync(() async {
      b = await paintedOf(tester, find.byKey(key));
    });
    expect(a.count(_red), greaterThan(200));
    expect(difference(a, b), 0);
  });

  testWidgets('a tap shows the nearest point; dual shows the difference',
      (tester) async {
    await render(tester, {
      'series': [
        {'label': 'Measured', 'data': diode, 'points': 'all'},
      ],
      'xAxis': {'unit': 'V'},
      'yAxis': {'unit': 'A', 'scale': 'log'},
    });
    final l = stateOf(tester).layout!;
    final origin = tester.getTopLeft(find.byType(CustomPaint).last);
    final at = Offset(l.x.map(0.5), l.y.map(0.002)) + const Offset(3, -2);
    await tester.tapAt(origin + at);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Measured  x 0.5 V  y 0 A'), findsOneWidget,
        reason: 'readouts write at most two digits after the point');
    expect(stateOf(tester).cursors.single, (series: 0, index: 2));

    await render(tester, {
      'cursor': 'dual',
      'series': [
        {
          'label': 'S',
          'data': const [
            [0, 0],
            [10, 100],
          ]
        },
      ],
    });
    final l2 = stateOf(tester).layout!;
    final o2 = tester.getTopLeft(find.byType(CustomPaint).last);
    await tester.tapAt(o2 + Offset(l2.x.map(0), l2.y.map(0)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tapAt(o2 + Offset(l2.x.map(10), l2.y.map(100)));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Δx 10  Δy 100'), findsOneWidget);
  });

  testWidgets('drag pans, pinch zooms, double tap returns', (tester) async {
    await render(tester, {
      'series': [
        {
          'data': [
            for (var i = 0; i <= 20; i++) [i, i * i],
          ]
        },
      ],
    });
    final s = stateOf(tester);
    final full = (s.layout!.x.lo, s.layout!.x.hi);
    expect(s.window, isNull);

    final plot = tester.getRect(find.byType(CustomPaint).last);
    final centre = plot.center;
    // Pinch: two fingers move apart horizontally.
    final a = await tester.startGesture(centre - const Offset(20, 0));
    final b =
        await tester.startGesture(centre + const Offset(20, 0), pointer: 7);
    await tester.pump();
    for (var i = 1; i <= 5; i++) {
      await a.moveTo(centre - Offset(20.0 + i * 12, 0));
      await b.moveTo(centre + Offset(20.0 + i * 12, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await tester.pump();
    expect(s.window, isNotNull);
    final zoomed = s.layout!.x.hi - s.layout!.x.lo;
    expect(zoomed, lessThan((full.$2 - full.$1) * 0.6),
        reason: 'spreading two fingers narrows the x range');

    // Drag: pan the zoomed view.
    final before = s.layout!.x.lo;
    await tester.dragFrom(centre, const Offset(60, 0));
    await tester.pump();
    expect(s.layout!.x.lo, lessThan(before),
        reason: 'dragging right shows smaller x');

    // Double tap returns to the full range.
    await tester.tapAt(centre);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(centre);
    await tester.pump(const Duration(milliseconds: 400));
    expect(s.window, isNull);
    expect((s.layout!.x.lo, s.layout!.x.hi), full);
  });

  testWidgets('summaryTo writes the visible series, not references',
      (tester) async {
    final r = await render(tester, {
      'summaryTo': 'plotSummary',
      'series': [
        {
          'label': 'Measured',
          'data': const [
            [0, 1],
            [1, 3],
            [2, 2],
          ]
        },
        {
          'label': 'Model',
          'role': 'reference',
          'data': const [
            [0, 0],
            [2, 4],
          ]
        },
      ],
      'yAxis': {'unit': 'A'},
    }, words: true);
    await tester.pump();
    final summary = r.stateManager.get<Map>('plotSummary');
    expect(summary, isNotNull);
    final series = summary!['series'] as List;
    expect(series.length, 1);
    expect(series.single['label'], 'Measured');
    expect(series.single['last'], 2.0);
    expect(series.single['min'], 1.0);
    expect(series.single['max'], 3.0);
    expect(series.single['unit'], 'A');
    expect(find.bySemanticsLabel(RegExp('Measured: 2 A, min 1, max 3')),
        findsOneWidget);
    expect(find.text('Measured'), findsOneWidget, reason: 'legend');
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('references and markers are drawn', (tester) async {
    Map<String, dynamic> plot({bool marker = true}) => {
          'legend': {'position': 'none'},
          'cursor': 'none',
          'series': [
            {
              'data': const [
                [0, 0],
                [10, 10],
              ],
              'color': '#00000000'
            },
          ],
          'referenceLines': [
            {'value': 5, 'color': '#0000FF', 'dashed': false},
          ],
          'markers': [
            if (marker) {'x': 5, 'color': '#FF0000', 'label': 'Trip'},
          ],
        };
    await render(tester, plot());
    late Painted p;
    await tester.runAsync(() async {
      p = await paintedOf(tester, find.byKey(key));
    });
    expect(p.count(const Color(0xFF0000FF), tolerance: 80), greaterThan(150));
    await render(tester, plot(marker: false));
    late Painted q;
    await tester.runAsync(() async {
      q = await paintedOf(tester, find.byKey(key));
    });
    expect(difference(p, q), greaterThan(0),
        reason: 'the marker line and its label are drawn');
  });
}
