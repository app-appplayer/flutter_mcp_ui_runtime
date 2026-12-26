import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// `excludeFromSemantics: false` in a part that is hidden (13 §13.8).
void main() {
  late MCPUIRuntime runtime;

  Map<String, dynamic> text(String text, [bool? hidden]) => {
        'type': 'text',
        'content': text,
        if (hidden != null)
          'accessibility': {'excludeFromSemantics': hidden},
      };

  Map<String, dynamic> column(List<Object?> children, [bool? hidden]) => {
        'type': 'linear',
        'direction': 'vertical',
        'children': children,
        if (hidden != null)
          'accessibility': {'excludeFromSemantics': hidden},
      };

  Future<void> show(WidgetTester tester, Map<String, dynamic> content) async {
    runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize({'type': 'page', 'content': content});
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
  }

  testWidgets('the rest is hidden and it is read', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(
        tester,
        column([
          text('before'),
          column([
            text('hidden'),
            column([text('shown', false), text('beside')]),
          ], true),
        ]));
    expect(find.bySemanticsLabel('before'), findsOneWidget);
    expect(find.bySemanticsLabel('shown'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('hidden|beside')), findsNothing);
    semantics.dispose();
  });

  testWidgets('hidden again within what is shown', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(
        tester,
        column([
          column([text('a'), column([text('b'), text('c', false)], true)],
              false),
        ], true));
    expect(find.bySemanticsLabel(RegExp('a')), findsOneWidget);
    expect(find.bySemanticsLabel('c'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('b')), findsNothing);
    semantics.dispose();
  });

  testWidgets('it can be tapped, and follows a scroll', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, {
      'type': 'singleChildScrollView',
      'accessibility': {'excludeFromSemantics': true},
      'child': column([
        {'type': 'sizedBox', 'height': 300},
        {
          'type': 'button',
          'label': 'go',
          'accessibility': {'excludeFromSemantics': false},
          'onTap': {
            'type': 'state',
            'action': 'set',
            'binding': 'done',
            'value': true,
          },
        },
        {'type': 'sizedBox', 'height': 900},
      ]),
    });
    Rect rect() {
      final node = tester.getSemantics(find.text('go'));
      var transform = Matrix4.identity();
      for (var at = node; at.parent != null; at = at.parent!) {
        if (at.transform != null) {
          transform = at.transform!.multiplied(transform);
        }
      }
      return MatrixUtils.transformRect(transform, node.rect);
    }

    final before = rect();
    await tester.drag(find.byType(Scrollable), const Offset(0, -100));
    await tester.pumpAndSettle();
    final ratio = tester.view.devicePixelRatio;
    expect((before.top - rect().top) / ratio, closeTo(100, 21));
    expect(rect().center.dy / ratio,
        closeTo(tester.getCenter(find.text('go')).dy, 1));
    tester.semantics.tap(find.semantics.byLabel('go'));
    await tester.pumpAndSettle();
    expect(runtime.stateManager.get<Object?>('done'), true);
    semantics.dispose();
  });

  testWidgets('with nothing hidden around it, it changes nothing',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, column([text('a', false)]));
    expect(find.bySemanticsLabel('a'), findsOneWidget);
    semantics.dispose();
  });
}
