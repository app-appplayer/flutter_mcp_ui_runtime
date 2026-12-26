// Two defects found while drawing the widget reference on a player:
//
// - `slider` · `datePicker` · `timePicker` take `label` as the field label
//   ("shown beside or above the control", spec §2.6). The slider passed it to
//   the drag-only value indicator and the pickers dropped it once a value was
//   set, so the field had no name on screen.
// - A responsive value carrying only `default` (`columns: {default: 3}`) is
//   resolved by §14.2.1 step 3; the picker returned nothing for a map with no
//   form-factor key, and the widget fell back to its own default.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import '../support/host_parts/built_in_host_parts.dart';

void main() {
  final live = <MCPUIRuntime>[];
  tearDown(() {
    for (final r in live) {
      r.destroy();
    }
    live.clear();
  });

  Future<void> pump(WidgetTester tester, Map<String, dynamic> content,
      {Map<String, dynamic>? state, bool words = false}) async {
    final runtime = MCPUIRuntime();
    live.add(runtime);
    if (words) runtime.engine.capabilities = BuiltInHostParts.all();
    final definition = <String, dynamic>{'type': 'page', 'content': content};
    if (state != null) {
      definition['runtime'] = {
        'services': {
          'state': {'initialState': state},
        },
      };
    }
    await runtime.initialize(definition);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SizedBox(width: 600, child: runtime.buildUI())),
    ));
    await tester.pump();
  }

  group('field label is on screen', () {
    testWidgets('slider', (tester) async {
      await pump(tester, {
        'type': 'slider',
        'binding': 'volume',
        'min': 0,
        'max': 100,
        'divisions': 10,
        'label': 'Volume',
      }, state: {'volume': 40});
      expect(find.text('Volume'), findsOneWidget);
    });

    testWidgets('datePicker with a value', (tester) async {
      await pump(tester, {
        'type': 'datePicker',
        'binding': 'day',
        'label': 'Day',
      }, state: {'day': '2026-12-01'});
      expect(find.text('Day'), findsOneWidget);
      expect(find.text('2026-12-01'), findsOneWidget);
    });

    testWidgets('timePicker with a value', (tester) async {
      await pump(tester, {
        'type': 'timePicker',
        'binding': 'at',
        'label': 'Time',
      }, state: {'at': '14:00'});
      expect(find.text('Time'), findsOneWidget);
      expect(find.text('14:00'), findsOneWidget);
    });

    testWidgets('a picker without a value shows its placeholder under the label',
        (tester) async {
      await pump(tester,
          {'type': 'datePicker', 'label': 'Day', 'placeholder': 'Pick one'});
      expect(find.text('Day'), findsOneWidget);
      expect(find.text('Pick one'), findsOneWidget);
    });

    testWidgets('a labelled picker without a value names itself once',
        (tester) async {
      // 12 §12.11 — the host's prompt is for a picker with no value and no
      // `label`; the label above the button already names this one.
      await pump(tester, {'type': 'datePicker', 'label': 'Day'}, words: true);
      expect(find.text('Day'), findsOneWidget);
      expect(find.text('Select date'), findsNothing);
    });

    testWidgets('an unlabelled picker without a value prompts in the host\'s '
        'word', (tester) async {
      await pump(tester, {'type': 'datePicker'}, words: true);
      expect(find.text('Select date'), findsOneWidget);
    });
  });

  testWidgets('a responsive value with only default is resolved',
      (tester) async {
    await pump(tester, {
      'type': 'staggeredGrid',
      'columns': {'default': 3},
      'children': [
        for (var i = 0; i < 6; i++) {'type': 'text', 'text': 'cell $i'},
      ],
    });
    final xs = <double>{
      for (var i = 0; i < 6; i++)
        tester.getTopLeft(find.text('cell $i')).dx.roundToDouble(),
    };
    expect(xs.length, 3, reason: '{default: 3} is three columns');
  });
}
