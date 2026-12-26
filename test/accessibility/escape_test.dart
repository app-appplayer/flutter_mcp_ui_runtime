import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// Escape closes a drawer and a dialog (13 §13.4.3).
void main() {
  testWidgets('the drawer of an application', (tester) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize({
      'type': 'application',
      'title': 'app',
      'version': '1.5',
      'initialRoute': '/',
      'navigation': {
        'type': 'drawer',
        'items': [
          {'label': 'Home', 'route': '/', 'icon': 'home'},
          {'label': 'Other', 'route': '/other', 'icon': 'info'},
        ],
      },
      'routes': {'/': 'ui://home', '/other': 'ui://other'},
    }, pageLoader: (_) async => {
          'type': 'page',
          'content': {'type': 'text', 'content': 'page'},
        });
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    tester.firstState<ScaffoldState>(find.byWidgetPredicate(
        (widget) => widget is Scaffold && widget.drawer != null)).openDrawer();
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsNothing);
  });

  for (final type in ['alertDialog', 'simpleDialog', 'customDialog', 'bottomSheet']) {
    testWidgets(type, (tester) async {
      final runtime = MCPUIRuntime();
      addTearDown(runtime.destroy);
      await runtime.initialize({
        'type': 'page',
        'version': '1.5',
        'content': {
          'type': 'button',
          'label': 'open',
          'onTap': {
            'type': 'dialog',
            'dialog': {
              'type': type,
              'title': 'title',
              'content': {'type': 'text', 'content': 'inside'},
              'child': {'type': 'text', 'content': 'inside'},
              'children': [
                {'type': 'text', 'content': 'inside'}
              ],
            },
          },
        },
      });
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('inside'), findsWidgets);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('inside'), findsNothing);
    });
  }
}
