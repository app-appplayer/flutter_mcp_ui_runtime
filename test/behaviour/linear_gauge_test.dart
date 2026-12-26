// `linearGauge` (spec §10.34): readout, quality, staleness, orientation and
// alarm levels with deadband.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/linear_gauge_factory.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/plot/plot_measure.dart';

import 'painted_probe.dart';
import '../support/host_parts/built_in_host_parts.dart';

void main() {
  final live = <MCPUIRuntime>[];
  tearDown(() {
    for (final r in live) {
      r.destroy();
    }
    live.clear();
  });

  Future<MCPUIRuntime> render(WidgetTester tester, Map<String, dynamic> gauge,
      {Map<String, dynamic>? state, bool words = true}) async {
    final runtime = MCPUIRuntime();
    live.add(runtime);
    // The stale mark is the host's word (spec 12 §12.11).
    if (words) runtime.engine.capabilities = BuiltInHostParts.all();
    runtime.registerWidget('linearGauge', LinearGaugeWidgetFactory());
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
          {'type': 'linearGauge', ...gauge},
          {'type': 'text', 'text': 'lvl={{lvl}}'},
        ],
      },
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
            width: 400, child: isolated(runtime.buildUI(), key: UniqueKey())),
      ),
    ));
    await tester.pump();
    await tester.pump();
    return runtime;
  }

  LinearGaugePainter painter(WidgetTester tester) => tester
      .widget<CustomPaint>(find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is LinearGaugePainter))
      .painter! as LinearGaugePainter;

  const co2 = {
    'unit': 'ppm',
    'min': 0,
    'max': 2000,
    'normal': {'from': 400, 'to': 1000},
    'limits': {'high': 1000, 'highHigh': 1500},
  };

  testWidgets('the spec example shows its name and reading', (tester) async {
    await render(tester, {
      'value': '{{co2}}',
      'label': 'CO2',
      'measure': co2,
      'setpoint': 800,
    }, state: {
      'co2': 820
    });
    expect(find.text('CO2'), findsOneWidget);
    expect(find.text('820 ppm'), findsOneWidget);
    final p = painter(tester);
    expect(p.setpoint, 800);
    expect(p.normalFrom, 400);
    expect(p.level, AlarmLevel.normal);
    expect(p.vertical, isFalse);
    expect(tester.getSemantics(find.byType(LinearGaugeView)).label,
        contains('CO2: 820 ppm, setpoint 800'));
  });

  testWidgets('decimals and the property unit override the measure',
      (tester) async {
    await render(tester, {
      'value': 820.456,
      'measure': co2,
      'decimals': 1,
      'unit': 'ppmv',
    });
    expect(find.text('820.5 ppmv'), findsOneWidget);
  });

  testWidgets('quality marks: ? for uncertain, — for bad', (tester) async {
    await render(
        tester, {'value': 820, 'measure': co2, 'quality': 'uncertain'});
    expect(find.text('820 ppm ?'), findsOneWidget);
    await render(tester, {'value': 820, 'measure': co2, 'quality': 'bad'});
    expect(find.text('—'), findsOneWidget);
    expect(find.text('820 ppm'), findsNothing);
  });

  testWidgets('an old reading is drawn dimmed with a stale mark',
      (tester) async {
    await render(tester, {
      'value': 820,
      'measure': co2,
      'timestamp': '2000-01-01T00:00:00Z',
      'staleAfter': 30,
    });
    expect(find.text('stale'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(LinearGaugeView), matching: find.byType(Opacity)),
        findsOneWidget);
    expect(tester.getSemantics(find.byType(LinearGaugeView)).label,
        contains('stale'));

    await render(tester, {
      'value': 820,
      'measure': co2,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
      'staleAfter': 3600,
    });
    expect(find.text('stale'), findsNothing);
  });

  testWidgets('with no words part the stale mark has no word, and still dims',
      (tester) async {
    await render(tester, {
      'value': 820,
      'measure': co2,
      'timestamp': '2000-01-01T00:00:00Z',
      'staleAfter': 30,
    }, words: false);
    expect(find.text('stale'), findsNothing);
    expect(find.text('820 ppm'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(LinearGaugeView), matching: find.byType(Opacity)),
        findsOneWidget);
  });

  testWidgets('vertical: a tall scale of the given height', (tester) async {
    await render(tester, {
      'value': 50,
      'orientation': 'vertical',
      'height': 200,
      'label': 'Level',
    });
    expect(painter(tester).vertical, isTrue);
    expect(tester.getSize(find.byType(LinearGaugeView)).height, 200);
    final bar = tester.getSize(find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is LinearGaugePainter));
    expect(bar.height, greaterThan(bar.width),
        reason: 'a vertical scale runs up the widget');
  });

  testWidgets('horizontal fills the width without `width`', (tester) async {
    await render(tester, {'value': 50});
    expect(tester.getSize(find.byType(LinearGaugeView)).width, 400);
  });

  testWidgets('neutral normally; level colour and onLimit at a limit',
      (tester) async {
    final r = await render(
      tester,
      {
        'value': '{{v}}',
        'measure': {...co2, 'deadband': 50},
        'onLimit': {
          'type': 'state',
          'action': 'set',
          'binding': 'lvl',
          'value': '{{event.level}}<{{event.previous}}@{{event.value}}',
        },
      },
      state: {'v': 820, 'lvl': '-'},
    );
    Future<void> setV(num v) async {
      r.stateManager.set('v', v);
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    final state =
        tester.state<LinearGaugeViewState>(find.byType(LinearGaugeView));
    expect(state.level, AlarmLevel.normal);
    expect(find.text('lvl=-'), findsOneWidget);

    await setV(1100);
    expect(find.textContaining(RegExp(r'^lvl=high<normal@1100(\.0)?$')),
        findsOneWidget);
    expect(painter(tester).level, AlarmLevel.high);
    final readout = tester.widget<Text>(find.text('1100 ppm'));
    expect(readout.style?.color, isNotNull,
        reason: 'the readout takes the level colour');

    // Back below the limit but within the deadband: the level holds, and it
    // still holds after the page rebuilds.
    r.stateManager.set('lvl', 'quiet');
    await setV(980);
    expect(state.level, AlarmLevel.high);
    expect(find.text('lvl=quiet'), findsOneWidget);
    expect(
        identical(state,
            tester.state<LinearGaugeViewState>(find.byType(LinearGaugeView))),
        isTrue);

    await setV(940);
    expect(state.level, AlarmLevel.normal);
    expect(find.textContaining(RegExp(r'^lvl=normal<high@940(\.0)?$')),
        findsOneWidget);
    expect(tester.widget<Text>(find.text('940 ppm')).style?.color, isNull,
        reason: 'normal readings are neutral');
  });

  testWidgets('the pointer moves with the value', (tester) async {
    final key = UniqueKey();
    final runtime = MCPUIRuntime();
    live.add(runtime);
    runtime.registerWidget('linearGauge', LinearGaugeWidgetFactory());
    await runtime.initialize({
      'type': 'page',
      'runtime': {
        'services': {
          'state': {
            'initialState': {'v': 10},
          },
        },
      },
      'content': {'type': 'linearGauge', 'value': '{{v}}', 'width': 300},
    });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(child: isolated(runtime.buildUI(), key: key)))));
    await tester.pump();
    late Painted a;
    await tester.runAsync(() async {
      a = await paintedOf(tester, find.byKey(key));
    });
    runtime.stateManager.set('v', 90);
    await tester.pump();
    await tester.pump();
    late Painted b;
    await tester.runAsync(() async {
      b = await paintedOf(tester, find.byKey(key));
    });
    expect(difference(a, b), greaterThan(0),
        reason: 'the pointer is drawn where the value is');
  });
}
