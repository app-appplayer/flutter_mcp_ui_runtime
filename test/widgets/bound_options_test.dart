import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// Entry lists taken from state, and under the older names of 17 §17.3.2.
void main() {
  Future<void> show(WidgetTester tester, Map<String, dynamic> content,
      Map<String, dynamic> state) async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'state': {'initial': state},
      'content': content,
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
  }

  const options = [
    {'value': 'a', 'label': 'Alpha'},
    {'value': 'b', 'label': 'Beta'},
  ];

  for (final (type, older) in [
    ('radioGroup', 'items'),
    ('checkboxGroup', 'items'),
    ('segmentedControl', 'segments'),
  ]) {
    testWidgets('$type takes bound options', (tester) async {
      await show(tester, {'type': type, 'binding': 'v', 'options': '{{list}}'},
          {'list': options});
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('Beta'), findsOneWidget);
    });

    testWidgets('$type takes them as $older', (tester) async {
      await show(tester, {'type': type, 'binding': 'v', older: options}, {});
      expect(find.text('Alpha'), findsOneWidget);
    });
  }

  testWidgets('stepper, popupMenuButton and table take bound lists',
      (tester) async {
    await show(tester, {
      'type': 'linear',
      'direction': 'vertical',
      'children': [
        {'type': 'stepper', 'steps': '{{steps}}'},
        {'type': 'popupMenuButton', 'icon': 'menu', 'items': '{{menu}}'},
        {'type': 'table', 'rows': '{{rows}}'},
      ],
    }, {
      'steps': [
        {
          'title': 'Address',
          'content': {'type': 'text', 'text': 'street'}
        }
      ],
      'menu': [
        {'label': 'Rename', 'value': 'r'}
      ],
      'rows': [
        {
          'cells': ['one cell']
        }
      ],
    });
    expect(find.text('Address'), findsOneWidget);
    expect(find.text('one cell'), findsOneWidget);
    await tester.tap(find.byWidgetPredicate((w) => w is PopupMenuButton));
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsOneWidget);
  });
}
