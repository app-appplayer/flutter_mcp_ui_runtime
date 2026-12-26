import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// A size that appears or goes is taken at once; one that changes between
/// two numbers is animated (02 §2.12.1).
void main() {
  Future<MCPUIRuntime> show(WidgetTester tester, Map<String, dynamic> box,
      Map<String, dynamic> initial) async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'state': {'initial': initial},
      'content': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {
            'type': 'animatedContainer',
            'duration': 300,
            ...box,
            'child': {'type': 'textInput', 'label': 'in'},
          },
        ],
      },
    }, validateSchema: false);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: runtime.buildUI())));
    await tester.pump();
    return runtime;
  }

  Size box(WidgetTester tester) => tester.getSize(find.byType(AnimatedContainer));

  for (final unset in <Object?>[null, '', 'x']) {
    for (final side in ['height', 'width']) {
      testWidgets('$side from ${unset ?? 'nothing'} to a number and back',
          (tester) async {
        final runtime = await show(
            tester, {side: '{{bar}}'}, {if (unset != null) 'bar': unset});
        await tester.enterText(find.byType(TextField), 'kept');
        double of(Size size) => side == 'height' ? size.height : size.width;

        runtime.stateManager.set('bar', 145);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(of(box(tester)), 145);
        // The child was not built anew.
        expect(find.text('kept'), findsOneWidget);

        runtime.stateManager.set('bar', 245);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(of(box(tester)), inExclusiveRange(145, 245));
        await tester.pumpAndSettle();
        expect(of(box(tester)), 245);

        runtime.stateManager.set('bar', unset);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('kept'), findsOneWidget);
      });
    }
  }

  for (final type in ['animatedContainer', 'box']) {
    testWidgets('$type reads constraints that are bound', (tester) async {
      final runtime = MCPUIRuntime();
      await runtime.initialize({
        'type': 'page',
        'state': {
          'initial': {
            'c': {'minHeight': 60, 'maxHeight': 60},
            'w': 70,
          },
        },
        'content': {
          'type': 'linear',
          'direction': 'vertical',
          'children': [
            {
              'type': type,
              'key': 'whole',
              'constraints': '{{c}}',
              'child': {'type': 'text', 'content': 'a'},
            },
            {
              'type': type,
              'key': 'each',
              'constraints': {'minWidth': '{{w}}', 'maxWidth': '{{w}}'},
              'child': {'type': 'text', 'content': 'b'},
            },
          ],
        },
      }, validateSchema: false);
      await tester
          .pumpWidget(MaterialApp(home: Scaffold(body: runtime.buildUI())));
      await tester.pump();
      Size around(String text) => tester.getSize(find
          .ancestor(of: find.text(text), matching: find.byType(ConstrainedBox))
          .first);
      expect(around('a').height, 60);
      expect(around('b').width, 70);

      runtime.stateManager.set('c', {'minHeight': 90, 'maxHeight': 90});
      runtime.stateManager.set('w', 110);
      await tester.pumpAndSettle();
      expect(around('a').height, 90);
      expect(around('b').width, 110);

      runtime.stateManager.set('c', null);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('constraints that appear beside a size', (tester) async {
    final runtime = await show(tester, {'width': '{{w}}', 'height': '{{h}}'},
        {'w': 200});
    runtime.stateManager.set('h', 120);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(box(tester), const Size(200, 120));
    runtime.stateManager.set('w', null);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
