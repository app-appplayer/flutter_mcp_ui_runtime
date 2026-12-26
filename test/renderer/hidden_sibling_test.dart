import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a field keeps its text when its neighbours come and go',
      (tester) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    Map<String, dynamic> maybe(String text) =>
        {'type': 'text', 'text': text, 'visible': '{{on}}'};
    await runtime.initialize({
      'type': 'page',
      'state': {
        'initial': {'on': true}
      },
      'content': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          maybe('above'),
          {'type': 'textInput'},
          maybe('below'),
        ],
      },
    });
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'half');
    runtime.stateManager.set('on', false);
    await tester.pumpAndSettle();
    expect(find.text('above'), findsNothing);
    expect(find.text('half'), findsOneWidget);
    runtime.stateManager.set('on', true);
    await tester.pumpAndSettle();
    expect(find.text('below'), findsOneWidget);
    expect(find.text('half'), findsOneWidget);
  });
}
