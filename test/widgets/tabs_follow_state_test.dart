import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// `tabBar` and `tabBarView` bound to one index (02 §2.8.3, §2.8.4).
void main() {
  testWidgets('a tab opens its page, and both follow the state',
      (tester) async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'state': {
        'initial': {'tab': 1}
      },
      'content': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {
            'type': 'tabBar',
            'selectedIndex': '{{tab}}',
            'tabs': [
              {'label': 'One'},
              {'label': 'Two'},
              {'label': 'Three'},
            ],
            'onChange': {
              'type': 'state',
              'action': 'set',
              'binding': 'tab',
              'value': '{{event.index}}',
            },
          },
          {
            'type': 'box',
            'height': 200,
            'child': {
              'type': 'tabBarView',
              'selectedIndex': '{{tab}}',
              'children': [
                for (final name in ['first', 'second', 'third'])
                  {'type': 'text', 'text': name},
              ],
            },
          },
        ],
      },
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);

    await tester.tap(find.text('Three'));
    await tester.pumpAndSettle();
    expect(find.text('third'), findsOneWidget);

    runtime.stateManager.set('tab', 0);
    await tester.pumpAndSettle();
    expect(find.text('first'), findsOneWidget);
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
  });
}
