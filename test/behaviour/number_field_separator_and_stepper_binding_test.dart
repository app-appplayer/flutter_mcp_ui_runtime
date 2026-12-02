// Two defects found while drawing the widget reference on a player:
//
// - `numberField.thousandSeparator` is `string | boolean` (§2.6.12). The
//   factory read it as a string, so `true` became the separator "true" and
//   1250.5 showed as `1true250.50`.
// - `numberStepper` wrote its `binding` but never read it (§2.6.0), so a
//   stepper bound to `seats = 2` showed 0 — below its own `min` of 1.
// - `listItem` fell back to the raw expression when a binding resolved to
//   null, so a row without `email` showed `{{item.email}}` (§3.3: "").

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';

void main() {
  final live = <MCPUIRuntime>[];
  tearDown(() {
    for (final r in live) {
      r.destroy();
    }
    live.clear();
  });

  Future<MCPUIRuntime> pump(WidgetTester tester, Map<String, dynamic> content,
      {Map<String, dynamic>? state}) async {
    final runtime = MCPUIRuntime();
    live.add(runtime);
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
    return runtime;
  }

  String fieldText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField).first).controller!.text;

  group('numberField thousandSeparator (string | boolean)', () {
    Map<String, dynamic> field(Object? separator) => {
          'type': 'numberField',
          'value': 1250.5,
          'decimalPlaces': 2,
          'prefix': r'$',
          if (separator != null) 'thousandSeparator': separator,
        };

    testWidgets('true groups with a comma', (tester) async {
      await pump(tester, field(true));
      expect(fieldText(tester), '1,250.50');
    });

    testWidgets('false leaves the digits ungrouped', (tester) async {
      await pump(tester, field(false));
      expect(fieldText(tester), '1250.50');
    });

    testWidgets('a string is the separator', (tester) async {
      await pump(tester, field(' '));
      expect(fieldText(tester), '1 250.50');
    });

    testWidgets('absent leaves the digits ungrouped', (tester) async {
      await pump(tester, field(null));
      expect(fieldText(tester), '1250.50');
    });
  });

  group('numberStepper reads its binding', () {
    testWidgets('shows the bound value and steps from it', (tester) async {
      final runtime = await pump(
        tester,
        {
          'type': 'linear',
          'direction': 'vertical',
          'children': [
            {'type': 'numberStepper', 'binding': 'seats', 'min': 1},
            {'type': 'text', 'text': 'seats = {{seats}}'},
          ],
        },
        state: {'seats': 2},
      );
      expect(find.text('2'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.add));
      await tester.pump();
      expect(find.text('3'), findsOneWidget);
      expect(find.text('seats = 3'), findsOneWidget);
      expect(runtime.stateManager.get<num>('seats'), 3);
    });

    testWidgets('starts at min when the path is empty', (tester) async {
      await pump(tester, {'type': 'numberStepper', 'binding': 'seats', 'min': 1});
      expect(find.text('1'), findsOneWidget);
    });
  });

  group('listItem shows an unresolved binding as empty (§3.3)', () {
    testWidgets('a missing item field is blank, not the expression',
        (tester) async {
      await pump(
        tester,
        {
          'type': 'list',
          'items': '{{users}}',
          'itemTemplate': {
            'type': 'listItem',
            'title': '{{item.name}}',
            'subtitle': '{{item.email}}',
          },
        },
        state: {
          'users': [
            {'name': 'kim'},
          ],
        },
      );
      expect(find.text('kim'), findsOneWidget);
      expect(find.textContaining('{{'), findsNothing);
    });
  });
}
