// Spec 05 §5.2: `theme.mode` may be bound to application state; a change
// recomputes the theme and re-renders. A bundle that lets its user pick the
// scheme in its own settings writes that choice to state.
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a bound mode validates, applies and follows state',
      (tester) async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'application',
      'title': 'bound',
      'version': '1.4',
      'initialRoute': '/',
      'routes': {'/': 'ui://pages/home'},
      'theme': {'mode': '{{app.themeMode}}'},
      'state': {
        'initial': {'themeMode': 'dark'}
      },
    },
        pageLoader: (uri) async => {
              'type': 'page',
              'content': {'type': 'text', 'content': 'home'},
            });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(runtime.buildUI());
    await tester.pumpAndSettle();

    ThemeMode mode() => tester
        .widgetList<MaterialApp>(find.byType(MaterialApp))
        .last
        .themeMode!;
    expect(mode(), ThemeMode.dark);

    runtime.stateManager.set('themeMode', 'light');
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.light);
  });
}
