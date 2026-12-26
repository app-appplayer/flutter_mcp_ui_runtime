// A page's content starts at the top on the side text starts from: the
// left where text runs left to right, the right where it runs right to
// left. Content that fills the page is not moved.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _page({Map<String, dynamic>? extra}) => {
      'type': 'page',
      ...?extra,
      'content': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {
            'type': 'box',
            'width': 120,
            'height': 40,
            'color': '#FF0000',
            'child': {'type': 'text', 'content': 'narrow'},
          },
        ],
      },
    };

Future<Widget> _shown(Map<String, dynamic> definition, TextDirection direction) async {
  final runtime = MCPUIRuntime();
  await runtime.initialize(definition);
  return MaterialApp(
    home: Directionality(textDirection: direction, child: runtime.buildUI()),
  );
}

void _screen(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<Rect> _narrowIn(WidgetTester tester, Map<String, dynamic> definition, TextDirection direction) async {
  _screen(tester);
  await tester.pumpWidget(await _shown(definition, direction));
  await tester.pump();
  expect(tester.takeException(), isNull);
  return tester.getRect(find.text('narrow'));
}

void main() {
  for (final shape in <String, Map<String, dynamic>?>{
    'a plain page': null,
    'a page with a drawer': {
      'drawer': {'type': 'drawer', 'items': <Object>[]}
    },
  }.entries) {
    testWidgets('${shape.key}: content narrower than the page starts on the text side', (tester) async {
      final ltr = await _narrowIn(tester, _page(extra: shape.value), TextDirection.ltr);
      expect(ltr.left, lessThan(120));

      final rtl = await _narrowIn(tester, _page(extra: shape.value), TextDirection.rtl);
      expect(rtl.right, greaterThan(800 - 120));
      expect(rtl.top, ltr.top);
    });
  }

  testWidgets('content that fills the page keeps its place and size', (tester) async {
    for (final direction in TextDirection.values) {
      _screen(tester);
      await tester.pumpWidget(await _shown({
        'type': 'page',
        'content': {
          'type': 'list',
          'items': [1, 2, 3],
          'itemTemplate': {'type': 'text', 'content': 'row'},
        },
      }, direction));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final list = tester.getRect(find.byType(Scrollable).first);
      expect(list.width, 800, reason: '$direction');
      expect(list.left, 0, reason: '$direction');
    }
  });
}
