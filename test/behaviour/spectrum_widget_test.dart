// `spectrum` (spec §10.36): the peak of a sine lands in the expected bin,
// precomputed bins, averaging, the waterfall history and the summary.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/spectrum_factory.dart';

import 'painted_probe.dart';
import '../support/host_parts/built_in_host_parts.dart';

List<double> _sine(double f, double fs, int n, {double amplitude = 1}) => [
      for (var i = 0; i < n; i++)
        amplitude * math.sin(2 * math.pi * f * i / fs),
    ];

void main() {
  final live = <MCPUIRuntime>[];
  tearDown(() {
    for (final r in live) {
      r.destroy();
    }
    live.clear();
  });

  final key = UniqueKey();

  Future<MCPUIRuntime> render(WidgetTester tester, Map<String, dynamic> spec,
      {Map<String, dynamic>? state, bool words = false}) async {
    final runtime = MCPUIRuntime();
    live.add(runtime);
    // The peak word of the summary is the host's (spec 12 §12.11).
    if (words) runtime.engine.capabilities = BuiltInHostParts.all();
    runtime.registerWidget('spectrum', SpectrumWidgetFactory());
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
          {'type': 'spectrum', 'width': 400, ...spec},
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

  SpectrumViewState stateOf(WidgetTester tester) =>
      tester.state<SpectrumViewState>(find.byType(SpectrumView));

  int argmax(List<double> v) {
    var best = 0;
    for (var i = 1; i < v.length; i++) {
      if (v[i] > v[best]) best = i;
    }
    return best;
  }

  testWidgets('a 50 Hz sine at 1000 samples/s peaks in bin 51', (tester) async {
    final r = await render(tester, {
      'samples': '{{block}}',
      'sampleRate': 1000,
      'peaks': 1,
      'summaryTo': 'spec',
    }, state: {
      'block': _sine(50, 1000, 1000)
    });
    final s = stateOf(tester);
    expect(s.averaged!.length, 513, reason: '1000 samples pad to 1024');
    expect(s.binWidth, closeTo(1000 / 1024, 1e-12));
    expect(argmax(s.averaged!), 51);
    await tester.pump();
    final peaks = (r.stateManager.get<Map>('spec')!['peaks'] as List);
    expect(peaks.length, 1);
    expect(peaks.single['frequency'], closeTo(51 * 1000 / 1024, 1e-9));
    expect(peaks.single['magnitude'], lessThan(0.5),
        reason: 'dB of a unit sine is near 0 dB, never above');
    expect(peaks.single['magnitude'], greaterThan(-6));
    expect(find.bySemanticsLabel(RegExp(r'^49\.8 Hz')), findsOneWidget,
        reason: 'with no words part the peak is read as its number and unit');
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the peak is introduced by the host\'s word', (tester) async {
    await render(tester, {
      'samples': '{{block}}',
      'sampleRate': 1000,
      'peaks': 1,
    }, state: {
      'block': _sine(50, 1000, 1000)
    }, words: true);
    expect(find.bySemanticsLabel(RegExp(r'peak 49\.8 Hz')), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a 128 Hz sine at 1024 samples/s peaks in bin 128',
      (tester) async {
    await render(tester, {
      'samples': _sine(128, 1024, 1024),
      'sampleRate': 1024,
      'window': 'rectangular',
      'magnitude': 'linear',
    });
    final avg = stateOf(tester).averaged!;
    expect(argmax(avg), 128);
    expect(avg[128], closeTo(1, 1e-6),
        reason: 'an exact-bin sine of amplitude 1 reads 1');
  });

  testWidgets('bins computed elsewhere are drawn as given', (tester) async {
    final r = await render(tester, {
      'bins': const [0, 1, 5, 1, 0, 2, 0],
      'binWidth': 10,
      'magnitude': 'linear',
      'peaks': 2,
      'summaryTo': 'spec',
    });
    expect(stateOf(tester).averaged, [0, 1, 5, 1, 0, 2, 0]);
    expect(stateOf(tester).binWidth, 10);
    await tester.pump();
    final peaks = (r.stateManager.get<Map>('spec')!['peaks'] as List);
    expect([for (final p in peaks) p['frequency']], [20.0, 50.0]);
    expect([for (final p in peaks) p['magnitude']], [5.0, 2.0]);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('averaging is exponential over blocks; waterfall keeps rows',
      (tester) async {
    final r = await render(tester, {
      'bins': '{{b}}',
      'binWidth': 1,
      'magnitude': 'linear',
      'averaging': 4,
      'view': 'both',
      'waterfallRows': 3,
    }, state: {
      'b': [0, 4, 0]
    });
    final s = stateOf(tester);
    expect(s.averaged, [0, 4, 0]);
    expect(s.rowCount, 1);

    Future<void> push(List<num> b) async {
      r.stateManager.set('b', b);
      await tester.pump();
      await tester.pump();
    }

    await push([0, 8, 0]);
    expect(s.averaged![1], closeTo(5, 1e-12), reason: '4 + (8 - 4) / 4');
    expect(s.rowCount, 2);

    // The same block again is not a new block.
    await push([0, 8, 0]);
    expect(s.averaged![1], closeTo(5, 1e-12));
    expect(s.rowCount, 2);

    await push([0, 0, 8]);
    await push([8, 0, 0]);
    await push([0, 1, 0]);
    expect(s.rowCount, 3, reason: 'waterfallRows caps the history');
  });

  testWidgets('waterfall, spectrum and both draw differently', (tester) async {
    Future<Painted> draw(String view) async {
      await render(tester, {
        'samples': _sine(100, 1000, 256),
        'sampleRate': 1000,
        'view': view,
        'waterfallRows': 1,
        'colorRange': {'low': '#000000', 'high': '#FF0000'},
      });
      late Painted p;
      await tester.runAsync(() async {
        p = await paintedOf(tester, find.byKey(key));
      });
      return p;
    }

    final spectrum = await draw('spectrum');
    final waterfall = await draw('waterfall');
    final both = await draw('both');
    // One row fills the waterfall area: every pixel of it is a shade
    // between the low and high colours, the peak column the high one.
    expect(waterfall.nonBackground(), greaterThan(30000));
    expect(waterfall.count(const Color(0xFFFF0000), tolerance: 40),
        greaterThan(100),
        reason: 'the 100 Hz column takes the high colour');
    expect(spectrum.count(const Color(0xFFFF0000), tolerance: 40), 0,
        reason: 'the spectrum view draws no waterfall');
    expect(difference(both, spectrum), greaterThan(0.01));
  });

  testWidgets('a log frequency axis leaves out 0 Hz and still draws',
      (tester) async {
    await render(tester, {
      'samples': _sine(100, 1000, 512),
      'sampleRate': 1000,
      'xAxis': {'scale': 'log'},
      'peaks': 1,
    });
    late Painted p;
    await tester.runAsync(() async {
      p = await paintedOf(tester, find.byKey(key));
    });
    expect(p.nonBackground(), greaterThan(500));
    expect(tester.takeException(), isNull);
  });
}
