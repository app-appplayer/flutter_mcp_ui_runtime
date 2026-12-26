import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// A page's state is found before a theme token of the same name (03 §3.4).
void main() {
  testWidgets('state named like a theme token', (tester) async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'state': {
        'initial': {'mode': 'edit'}
      },
      'content': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {'type': 'text', 'text': '{{mode}}'},
          {'type': 'text', 'text': 'in {{mode}} mode'},
          {'type': 'text', 'text': 'theme {{theme.mode}}'},
        ],
      },
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    expect(find.text('edit'), findsOneWidget);
    expect(find.text('in edit mode'), findsOneWidget);
    expect(find.text('theme system'), findsOneWidget);
  });
}
