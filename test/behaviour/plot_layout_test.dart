// Plot layout, axes and numbers (spec §10.2.2) for `chart` and `graph`:
// padding, frame, small plots, fill width, label thinning, quality breaks,
// line width and the assistive summary.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/plot/plot_axis.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/plot/plot_paint.dart';

import 'painted_probe.dart';
import '../support/host_parts/built_in_host_parts.dart';

const _red = Color(0xFFFF0000);

bool _isRed(Color c) =>
    c.a > 0.5 && c.r * 255 > 200 && c.g * 255 < 80 && c.b * 255 < 80;

int _redCount(Painted p) {
  var n = 0;
  for (var y = 0; y < p.height; y++) {
    for (var x = 0; x < p.width; x++) {
      if (_isRed(p.at(x, y))) n++;
    }
  }
  return n;
}

int? _redMinX(Painted p) {
  for (var x = 0; x < p.width; x++) {
    for (var y = 0; y < p.height; y++) {
      if (_isRed(p.at(x, y))) return x;
    }
  }
  return null;
}

int _redInColumn(Painted p, int x) {
  var n = 0;
  for (var y = 0; y < p.height; y++) {
    if (_isRed(p.at(x, y))) n++;
  }
  return n;
}

void main() {
  final live = <MCPUIRuntime>[];
  tearDown(() {
    for (final r in live) {
      r.destroy();
    }
    live.clear();
  });
  var seq = 0;

  Future<Painted> render(WidgetTester tester, Map<String, dynamic> content,
      {double boxWidth = 400, bool words = false}) async {
    final key = ValueKey('plot-layout-${seq++}');
    final runtime = MCPUIRuntime();
    live.add(runtime);
    if (words) runtime.engine.capabilities = BuiltInHostParts.all();
    await runtime.initialize({'type': 'page', 'content': content});
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: boxWidth,
            child: isolated(runtime.buildUI(), key: key),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 2));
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
        'points': 'none',
        'data': [1, 3, 2, 5, 4, 6, 5],
        ...extra,
      };

  Map<String, dynamic> chart(Map<String, dynamic> options,
          {Map<String, dynamic> extra = const {}}) =>
      {
        'type': 'chart',
        'chartType': 'line',
        'height': 240,
        'primaryColor': '#FF0000',
        'data': [
          for (var i = 0; i < 7; i++) {'label': 'L$i', 'value': (i % 3) + 1},
        ],
        'options': {
          'animation': {'duration': 0},
          'points': 'none',
          'legend': {'position': 'none'},
          ...options,
        },
        ...extra,
      };

  group('graph', () {
    testWidgets('a small graph still draws its data', (tester) async {
      final p = await render(tester, graph({'height': 36}));
      expect(_redCount(p), greaterThan(20),
          reason: 'fixed 40 px padding left a negative plot at height 36');
    });

    testWidgets('width "fill" takes the parent width', (tester) async {
      final p = await render(tester, graph({'width': 'fill'}), boxWidth: 520);
      expect(p.width, 520);
    });

    testWidgets('padding 0 without labels puts the line at the edge',
        (tester) async {
      final legacy = await render(tester, graph({'showLabels': false}));
      final tight =
          await render(tester, graph({'showLabels': false, 'padding': 0}));
      expect(_redMinX(tight)!, lessThan(4));
      expect(_redMinX(legacy)!, greaterThan(15));
    });

    testWidgets('a bad sample breaks the line', (tester) async {
      final p = await render(
          tester,
          graph({
            'showLabels': false,
            'showGrid': false,
            'padding': 0,
            'data': [
              1,
              2,
              {'v': null, 'q': 'bad'},
              2,
              1,
            ],
          }));
      expect(_redInColumn(p, p.width ~/ 2), 0);
      expect(_redInColumn(p, p.width ~/ 8), greaterThan(0));
    });

    testWidgets('the summary reaches assistive technology', (tester) async {
      final handle = tester.ensureSemantics();
      await render(
          tester,
          graph({
            'yAxis': {'unit': 'ppm'}
          }),
          words: true);
      expect(find.bySemanticsLabel(RegExp(r'Graph: 5 ppm, min 1, max 6, (steady|rising|falling)')),
          findsOneWidget);
      handle.dispose();
    });

    testWidgets('with no words part the summary carries no invented name',
        (tester) async {
      final handle = tester.ensureSemantics();
      await render(
          tester,
          graph({
            'yAxis': {'unit': 'ppm'}
          }));
      expect(find.bySemanticsLabel(RegExp(r'^5 ppm, 1, 6$')), findsOneWidget,
          reason: 'with no words the numbers are read alone');
      expect(find.bySemanticsLabel(RegExp('Graph')), findsNothing);
      handle.dispose();
    });
  });

  group('chart', () {
    testWidgets('frame false drops the panel border and background',
        (tester) async {
      final framed = await render(tester, chart({}));
      final bare = await render(tester, chart({'frame': false}));
      // The framed chart paints a panel; the bare one leaves the area to
      // whatever is behind it, so far fewer pixels differ from the page.
      expect(framed.nonBackground(), greaterThan(bare.nonBackground() * 2));
    });

    testWidgets('padding gives the plot back to the data', (tester) async {
      final legacy = await render(tester, chart({}));
      final tight = await render(tester,
          chart({'padding': 0, 'frame': false}, extra: {'showLabels': false}));
      expect(_redMinX(tight)!, lessThan(_redMinX(legacy)! - 30));
    });

    testWidgets('strokeWidth thickens the line', (tester) async {
      final thin = await render(tester, chart({}));
      final thick = await render(tester, chart({'strokeWidth': 6}));
      expect(_redCount(thick), greaterThan(_redCount(thin) * 2));
    });

    testWidgets('an unnamed series is read by the host word, or by nothing',
        (tester) async {
      final handle = tester.ensureSemantics();
      await render(tester, chart({}));
      expect(find.bySemanticsLabel(RegExp('Series')), findsNothing);
      await render(tester, chart({}), words: true);
      expect(find.bySemanticsLabel(RegExp('Series: ')), findsOneWidget);
      handle.dispose();
    });
  });

  group('labels', () {
    test('auto leaves out labels that would overlap', () {
      final centres = [for (var i = 0; i < 120; i++) i * 2.5];
      final widths = List<double>.filled(120, 30);
      final kept = plotVisibleLabels(centres, widths, PlotLabelMode.auto, null);
      expect(kept.first, 0);
      expect(kept.length, lessThanOrEqualTo(300 ~/ 34 + 1));
      for (var i = 1; i < kept.length; i++) {
        expect(
            centres[kept[i]] - centres[kept[i - 1]], greaterThanOrEqualTo(34));
      }
    });

    test('all, none and labelEvery', () {
      final c = [for (var i = 0; i < 10; i++) i * 1.0];
      final w = List<double>.filled(10, 30);
      expect(plotVisibleLabels(c, w, PlotLabelMode.all, null).length, 10);
      expect(plotVisibleLabels(c, w, PlotLabelMode.none, null), isEmpty);
      expect(plotVisibleLabels(c, w, PlotLabelMode.all, 3), [0, 3, 6, 9]);
    });

    test('padding never takes more than half of a side', () {
      final e = plotClampInsets(
          const EdgeInsets.fromLTRB(40, 40, 40, 40), const Size(300, 36));
      expect(e.top + e.bottom, closeTo(18, 1e-9));
      expect(e.left + e.right, 80);
    });
  });

  test('the red reference colour used here is red', () {
    expect(_isRed(_red), isTrue);
    expect(RendererBinding.instance, isNotNull);
  });
}
