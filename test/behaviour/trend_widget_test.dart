// The `trend` widget (spec §10.33): the buffer it keeps, the alarms and
// summary it reports, and what reaches the screen.
//
// The factory is registered locally on each runtime, with a clock the test
// controls, so time-dependent rules (staleness, sweeps, the rolling view)
// are exact.

// The host app shell (MaterialApp, Scaffold) comes from material; newer SDKs
// flag the import, which the package keeps for its lower SDK floor.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/trend_factory.dart';

import 'painted_probe.dart';
import '../support/host_parts/built_in_host_parts.dart';

const _red = Color(0xFFFF0000);
const _blue = Color(0xFF0000FF);

bool _near(Color c, Color target, int tolerance) =>
    c.a >= 0.5 &&
    ((c.r - target.r) * 255).abs() <= tolerance &&
    ((c.g - target.g) * 255).abs() <= tolerance &&
    ((c.b - target.b) * 255).abs() <= tolerance;

/// Columns holding at least one pixel of [colour] (rows [top]..[bottom]).
List<bool> _columns(Painted p, Color colour,
    {int tolerance = 60, int top = 0, int? bottom}) {
  final out = List<bool>.filled(p.width, false);
  final end = bottom ?? p.height;
  for (var x = 0; x < p.width; x++) {
    for (var y = top; y < end; y++) {
      if (_near(p.at(x, y), colour, tolerance)) {
        out[x] = true;
        break;
      }
    }
  }
  return out;
}

/// The widest run of empty columns between the first and last filled one.
int _widestInteriorGap(List<bool> cols) {
  final first = cols.indexOf(true);
  final last = cols.lastIndexOf(true);
  if (first < 0) return 0;
  var widest = 0;
  var run = 0;
  for (var x = first; x <= last; x++) {
    if (cols[x]) {
      run = 0;
    } else {
      run++;
      if (run > widest) widest = run;
    }
  }
  return widest;
}

void main() {
  final live = <MCPUIRuntime>[];
  var now = DateTime.utc(2026, 1, 1, 12);
  final recorded = <Map<String, dynamic>>[];

  setUp(() {
    now = DateTime.utc(2026, 1, 1, 12);
    recorded.clear();
  });

  tearDown(() {
    for (final r in live) {
      r.destroy();
    }
    live.clear();
  });

  double ms(DateTime d) => d.millisecondsSinceEpoch.toDouble();

  Future<MCPUIRuntime> render(
    WidgetTester tester,
    Map<String, dynamic> trend, {
    Map<String, dynamic>? state,
    bool words = true,
  }) async {
    final runtime = MCPUIRuntime();
    live.add(runtime);
    // The return-to-live control takes its words from the host (spec 12
    // §12.11).
    if (words) runtime.engine.capabilities = BuiltInHostParts.all();
    final definition = <String, dynamic>{'type': 'page', 'content': trend};
    if (state != null) {
      definition['runtime'] = {
        'services': {
          'state': {'initialState': state},
        },
      };
    }
    await runtime.initialize(definition);
    runtime.engine.widgetRegistry
        .register('trend', TrendWidgetFactory(clock: () => now));
    runtime.registerToolExecutor('rec', (params) async {
      recorded.add(Map<String, dynamic>.from(params as Map));
      return {'ok': true};
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: isolated(
            SizedBox(width: 400, height: 260, child: runtime.buildUI()),
            key: const ValueKey('trend-probe'),
          ),
        ),
      ),
    ));
    await tester.pump();
    return runtime;
  }

  Future<Painted> paint(WidgetTester tester) async {
    late Painted painted;
    await tester.runAsync(() async {
      painted =
          await paintedOf(tester, find.byKey(const ValueKey('trend-probe')));
    });
    return painted;
  }

  TrendViewState stateOf(WidgetTester tester) =>
      tester.state<TrendViewState>(find.byType(TrendView));

  Future<void> setValue(
      WidgetTester tester, MCPUIRuntime runtime, String path, Object v) async {
    runtime.stateManager.set(path, v);
    await tester.pump();
    await tester.pump();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
  }

  group('buffer', () {
    testWidgets(
        'a changed value appends; an unchanged one does not; '
        'capacity drops the oldest', (tester) async {
      final runtime = await render(tester, {
        'type': 'trend',
        'capacity': 3,
        'series': [
          {'label': 'A', 'value': '{{v}}'},
        ],
      }, state: {
        'v': 1
      });
      expect(stateOf(tester).buffers.single.length, 1);

      now = now.add(const Duration(seconds: 1));
      await setValue(tester, runtime, 'v', 2);
      expect(stateOf(tester).buffers.single.length, 2);

      now = now.add(const Duration(seconds: 1));
      await setValue(tester, runtime, 'v', 2);
      expect(stateOf(tester).buffers.single.length, 2,
          reason: 'a value that does not change appends nothing');

      for (final v in [3, 4]) {
        now = now.add(const Duration(seconds: 1));
        await setValue(tester, runtime, 'v', v);
      }
      final b = stateOf(tester).buffers.single;
      expect(b.length, 3);
      expect([for (var i = 0; i < b.length; i++) b.v(i)], [2.0, 3.0, 4.0]);
      expect(b.t(2), ms(now));
      await finish(tester);
    });

    testWidgets('a change of quality alone appends', (tester) async {
      final runtime = await render(tester, {
        'type': 'trend',
        'series': [
          {'label': 'A', 'value': '{{v}}', 'quality': '{{q}}'},
        ],
      }, state: {
        'v': 5,
        'q': 'good'
      });
      now = now.add(const Duration(seconds: 1));
      await setValue(tester, runtime, 'q', 'uncertain');
      final b = stateOf(tester).buffers.single;
      expect(b.length, 2);
      expect(b.v(1), 5.0);
      expect(b.q(1).name, 'uncertain');
      await finish(tester);
    });

    testWidgets('bare numbers in data are spaced interval apart and end now',
        (tester) async {
      await render(tester, {
        'type': 'trend',
        'interval': 2,
        'series': [
          {
            'label': 'A',
            'data': [1, 2, 3, 4],
          },
        ],
      });
      final b = stateOf(tester).buffers.single;
      expect(b.length, 4);
      final end = ms(now);
      expect([for (var i = 0; i < 4; i++) b.t(i)],
          [end - 6000, end - 4000, end - 2000, end]);
      expect([for (var i = 0; i < 4; i++) b.v(i)], [1.0, 2.0, 3.0, 4.0]);
      await finish(tester);
    });

    testWidgets('timed data replaces the samples it covers', (tester) async {
      final t0 = ms(now);
      final runtime = await render(tester, {
        'type': 'trend',
        'series': [
          {'label': 'A', 'data': '{{h}}'},
        ],
      }, state: {
        'h': [
          {'t': t0 - 3000, 'v': 1},
          {'t': t0 - 2000, 'v': 2},
        ],
      });
      await setValue(tester, runtime, 'h', [
        {'t': t0 - 2000, 'v': 20},
        {'t': t0 - 1000, 'v': 30, 'q': 'uncertain'},
      ]);
      final b = stateOf(tester).buffers.single;
      expect([for (var i = 0; i < b.length; i++) b.v(i)], [1.0, 20.0, 30.0]);
      expect(b.q(2).name, 'uncertain');
      await finish(tester);
    });
  });

  group('faithful drawing', () {
    Map<String, dynamic> flat(List<Object> data, {Object? gapAfter}) => {
          'type': 'trend',
          'window': 60,
          'legend': {'position': 'none'},
          'showGrid': false,
          if (gapAfter != null) 'gapAfter': gapAfter,
          'yAxis': {'min': 0, 'max': 10},
          'series': [
            {
              'label': 'A',
              'color': '#FF0000',
              'points': 'none',
              'strokeWidth': 3,
              'data': data,
            },
          ],
        };

    testWidgets('a gap longer than gapAfter breaks the line', (tester) async {
      final t0 = ms(now);
      final samples = [
        for (var s = 60; s >= 0; s--)
          if (s > 40 || s < 20) {'t': t0 - s * 1000, 'v': 5},
      ];
      await render(tester, flat(samples));
      final broken = _widestInteriorGap(_columns(await paint(tester), _red));
      await finish(tester);

      await render(tester, flat(samples, gapAfter: 30));
      final joined = _widestInteriorGap(_columns(await paint(tester), _red));
      await finish(tester);

      expect(broken, greaterThan(60),
          reason: 'twenty seconds of a sixty second window is missing');
      expect(joined, lessThan(3));
    });

    testWidgets('an unchanged reading is held unbroken up to now',
        (tester) async {
      await render(tester, {
        'type': 'trend',
        'window': 60,
        'interval': 1,
        'legend': {'position': 'none'},
        'showGrid': false,
        'yAxis': {'min': 0, 'max': 10},
        'series': [
          {
            'label': 'A',
            'color': '#FF0000',
            'points': 'none',
            'strokeWidth': 3,
            'value': '{{v}}',
          },
        ],
      }, state: {
        'v': 5
      });
      now = now.add(const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 1));
      expect(stateOf(tester).buffers.single.length, 1);
      final cols = _columns(await paint(tester), _red);
      expect(_widestInteriorGap(cols), lessThan(3),
          reason: 'a held stretch is never a gap');
      expect(cols.lastIndexOf(true), greaterThan(370),
          reason: 'the held reading reaches the present');
      expect(cols.indexOf(true), inInclusiveRange(150, 250),
          reason: 'it starts at the sample, thirty seconds ago');
      await finish(tester);
    });

    testWidgets('stored samples further apart than gapAfter still break',
        (tester) async {
      final t0 = ms(now);
      final runtime = await render(tester, {
        'type': 'trend',
        'window': 60,
        'gapAfter': 5,
        'legend': {'position': 'none'},
        'showGrid': false,
        'yAxis': {'min': 0, 'max': 10},
        'series': [
          {
            'label': 'A',
            'color': '#FF0000',
            'points': 'none',
            'strokeWidth': 3,
            'value': '{{v}}',
            'time': '{{t}}',
          },
        ],
      }, state: {
        'v': 5,
        't': t0 - 30000
      });
      await setValue(tester, runtime, 't', t0);
      expect(stateOf(tester).buffers.single.length, 2,
          reason: 'a new bound time is a new sample');
      final gap = _widestInteriorGap(_columns(await paint(tester), _red));
      expect(gap, greaterThan(100));
      await finish(tester);
    });

    testWidgets('a bad sample breaks the line around it', (tester) async {
      final t0 = ms(now);
      List<Object> data(bool bad) => [
            for (var s = 20; s >= 0; s--)
              if (bad && s == 10)
                {'t': t0 - s * 1000, 'v': 5, 'q': 'bad'}
              else
                {'t': t0 - s * 1000, 'v': 5},
          ];
      await render(tester, flat(data(true))..['window'] = 20);
      final broken = _widestInteriorGap(_columns(await paint(tester), _red));
      await finish(tester);
      await render(tester, flat(data(false))..['window'] = 20);
      final joined = _widestInteriorGap(_columns(await paint(tester), _red));
      await finish(tester);
      expect(broken, greaterThan(15));
      expect(joined, lessThan(3));
    });

    testWidgets('minmax keeps a one-sample spike in 10 000 samples, quickly',
        (tester) async {
      final data = [
        for (var i = 0; i < 10000; i++) i == 5000 ? 100 : 0,
      ];
      final sw = Stopwatch()..start();
      await render(tester, {
        'type': 'trend',
        'window': 10000,
        'legend': {'position': 'none'},
        'showGrid': false,
        'series': [
          {'label': 'A', 'color': '#FF0000', 'points': 'none', 'data': data},
        ],
      });
      final first = sw.elapsedMilliseconds;
      final p = await paint(tester);
      // The spike reaches the top of the plot: red in the upper fifth.
      final upper = _columns(p, _red, top: 0, bottom: p.height ~/ 5);
      expect(upper.where((c) => c).length, greaterThan(0),
          reason: 'the one-sample spike was reduced away');

      // A repaint (the rolling tick) stays cheap.
      sw.reset();
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      final repaint = sw.elapsedMilliseconds;
      expect(first, lessThan(3000));
      expect(repaint, lessThan(1000));
      await finish(tester);
    });

    testWidgets('a right axis is drawn only when a series uses it',
        (tester) async {
      Map<String, dynamic> doc(bool right) => {
            'type': 'trend',
            'labelColor': '#0000FF',
            'height': 260,
            'legend': {'position': 'none'},
            'showGrid': false,
            'series': [
              {
                'label': 'A',
                'color': '#FF0000',
                'data': [1, 2, 3],
              },
              if (right)
                {
                  'label': 'B',
                  'color': '#FF0000',
                  'axis': 'right',
                  'data': [100, 200, 300],
                },
            ],
          };
      int rightLabels(Painted p) =>
          _columns(p, _blue, tolerance: 90, top: 0, bottom: p.height - 24)
              .sublist(p.width - 30)
              .where((c) => c)
              .length;

      await render(tester, doc(false));
      final without = rightLabels(await paint(tester));
      await finish(tester);
      await render(tester, doc(true));
      final with_ = rightLabels(await paint(tester));
      await finish(tester);
      expect(without, 0);
      expect(with_, greaterThan(3));
    });
  });

  group('alarms and summary', () {
    testWidgets('onLimit fires on level changes, with deadband',
        (tester) async {
      final runtime = await render(tester, {
        'type': 'trend',
        'series': [
          {
            'label': 'CO2',
            'value': '{{co2}}',
            'measure': {
              'unit': 'ppm',
              'limits': {'high': 1000, 'highHigh': 2000},
              'deadband': 50,
            },
          },
        ],
        'onLimit': {
          'type': 'tool',
          'tool': 'rec',
          'params': {
            'series': '{{event.series}}',
            'level': '{{event.level}}',
            'previous': '{{event.previous}}',
            'value': '{{event.value}}',
          },
        },
      }, state: {
        'co2': 900
      });
      for (final v in [1100, 980, 940, 2100]) {
        now = now.add(const Duration(seconds: 1));
        await setValue(tester, runtime, 'co2', v);
      }
      await tester.pump();
      expect([for (final r in recorded) '${r['previous']}>${r['level']}'],
          ['normal>high', 'high>normal', 'normal>highHigh']);
      expect(recorded.first['series'], anyOf(0, '0'));
      expect(num.parse('${recorded.first['value']}'), 1100);
      await finish(tester);
    });

    testWidgets('seeded history fires one event for where it ends',
        (tester) async {
      await render(tester, {
        'type': 'trend',
        'series': [
          {
            'label': 'P',
            'data': [500, 1500, 500, 1500, 500, 1500],
            'measure': {
              'limits': {'high': 1000},
            },
          },
        ],
        'onLimit': {
          'type': 'tool',
          'tool': 'rec',
          'params': {
            'level': '{{event.level}}',
            'previous': '{{event.previous}}',
          },
        },
      });
      await tester.pump();
      expect([for (final r in recorded) '${r['previous']}>${r['level']}'],
          ['normal>high']);
      await finish(tester);
    });

    testWidgets('summaryTo is written, at most once a second', (tester) async {
      final runtime = await render(tester, {
        'type': 'trend',
        'summaryTo': 'sum',
        'series': [
          {
            'label': 'T',
            'value': '{{t}}',
            'measure': {'unit': 'C'},
          },
          {'label': 'Ref', 'role': 'reference', 'value': '{{t}}'},
        ],
      }, state: {
        't': 20
      });
      await tester.pump();
      var sum = runtime.stateManager.get('sum') as Map;
      final series = sum['series'] as List;
      expect(series, hasLength(1), reason: 'a reference trace is left out');
      expect(series.single['label'], 'T');
      expect(series.single['last'], 20.0);
      expect(series.single['unit'], 'C');
      expect(series.single['level'], 'normal');

      now = now.add(const Duration(milliseconds: 200));
      await setValue(tester, runtime, 't', 21);
      sum = runtime.stateManager.get('sum') as Map;
      expect((sum['series'] as List).single['last'], 20.0,
          reason: 'a second write within the second waits');
      await tester.pump(const Duration(seconds: 1));
      sum = runtime.stateManager.get('sum') as Map;
      expect((sum['series'] as List).single['last'], 21.0);
      await finish(tester);
    });

    testWidgets('a reading older than staleAfter is marked stale',
        (tester) async {
      await render(tester, {
        'type': 'trend',
        'staleAfter': 5,
        'series': [
          {'label': 'P', 'value': '{{p}}'},
        ],
      }, state: {
        'p': 3
      });
      expect(find.textContaining('stale'), findsNothing);
      now = now.add(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('stale'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('the plot exposes a semantics summary', (tester) async {
      final handle = tester.ensureSemantics();
      await render(tester, {
        'type': 'trend',
        'series': [
          {
            'label': 'CO2',
            'value': '{{co2}}',
            'measure': {'unit': 'ppm'},
          },
        ],
      }, state: {
        'co2': 820
      });
      expect(find.bySemanticsLabel(RegExp(r'CO2: 820 ppm.*steady')),
          findsOneWidget);
      handle.dispose();
      await finish(tester);
    });
  });

  group('sweep', () {
    testWidgets('sweep redraws from the left edge each window', (tester) async {
      Map<String, dynamic> doc(String mode) => {
            'type': 'trend',
            'mode': mode,
            'window': 10,
            'gapAfter': 100,
            'legend': {'position': 'none'},
            'showGrid': false,
            'yAxis': {'min': 0, 'max': 10},
            'series': [
              {
                'label': 'A',
                'color': '#FF0000',
                'points': 'none',
                'value': '{{v}}',
              },
            ],
          };
      final start = now;
      Future<int> run(String mode) async {
        now = start;
        final runtime = await render(tester, doc(mode), state: {'v': 0});
        for (var s = 1; s <= 13; s++) {
          now = start.add(Duration(seconds: s));
          await setValue(tester, runtime, 'v', s.isEven ? 4 : 6);
        }
        final p = await paint(tester);
        final last = _columns(p, _red).lastIndexOf(true);
        if (mode == 'sweep') {
          expect(stateOf(tester).sweepStart, ms(start) + 10000);
        }
        await finish(tester);
        return last;
      }

      final roll = await run('roll');
      final sweep = await run('sweep');
      expect(roll, greaterThan(300));
      expect(sweep, lessThan(200),
          reason: 'three seconds into the second sweep');
    });

    testWidgets('a trigger starts the sweep at the crossing', (tester) async {
      final t0 = ms(now);
      await render(tester, {
        'type': 'trend',
        'mode': 'sweep',
        'window': 10,
        'trigger': {'level': 5, 'position': 0.2},
        'series': [
          {
            'label': 'A',
            'data': [
              {'t': t0 - 8000, 'v': 0},
              {'t': t0 - 7000, 'v': 0},
              {'t': t0 - 6000, 'v': 10},
              {'t': t0 - 5000, 'v': 10},
            ],
          },
        ],
      });
      // Crossing of 5 halfway between -7 s and -6 s, 20% into the sweep.
      expect(stateOf(tester).sweepStart, t0 - 6500 - 2000);
      await finish(tester);
    });
  });

  group('reading', () {
    Map<String, dynamic> doc({String cursor = 'single'}) => {
          'type': 'trend',
          'window': 60,
          'cursor': cursor,
          'series': [
            {
              'label': 'CO2',
              'measure': {'unit': 'ppm'},
              'data': [for (var i = 0; i < 61; i++) 800 + i],
            },
          ],
        };

    testWidgets('a tap shows the time and the value there', (tester) async {
      await render(tester, doc());
      await tester.tapAt(tester.getCenter(find.byType(TrendView)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining(RegExp(r'CO2 8\d\d ppm')), findsOneWidget);
      expect(find.textContaining(RegExp(r'^-\d+(\.\d+)? s', multiLine: true)),
          findsOneWidget);
      await finish(tester);
    });

    testWidgets('dual cursors show the differences', (tester) async {
      await render(tester, doc(cursor: 'dual'));
      final c = tester.getCenter(find.byType(TrendView));
      await tester.tapAt(c - const Offset(100, 0));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tapAt(c + const Offset(100, 0));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('Δt'), findsOneWidget);
      expect(find.textContaining(RegExp(r'CO2 Δv \d+ ppm')), findsOneWidget);
      await finish(tester);
    });

    testWidgets('dragging leaves live; double tap returns', (tester) async {
      await render(tester, doc());
      expect(find.text('Live'), findsNothing);
      await tester.drag(find.byType(TrendView), const Offset(120, 0));
      await tester.pump();
      expect(find.text('Live'), findsOneWidget);

      final c = tester.getCenter(find.byType(TrendView));
      await tester.tapAt(c);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(c);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Live'), findsNothing);

      await tester.drag(find.byType(TrendView), const Offset(120, 0));
      await tester.pump();
      await tester.tap(find.text('Live'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Live'), findsNothing);
      await finish(tester);
    });

    testWidgets('with no words part the live control has no words and works',
        (tester) async {
      await render(tester, doc(), words: false);
      Finder control() => find.descendant(
          of: find.byType(TrendView),
          matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.button == true));
      expect(control(), findsNothing);
      await tester.drag(find.byType(TrendView), const Offset(120, 0));
      await tester.pump();
      expect(find.text('Live'), findsNothing);
      expect(control(), findsOneWidget);
      await tester.tap(control());
      await tester.pump(const Duration(milliseconds: 400));
      expect(control(), findsNothing);
      await finish(tester);
    });
  });
}
