import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// `width` and `height` of `kenBurnsImage` are optional (02 §2.5.16): without
/// one the picture's own size stands, and what follows it is still drawn.
void main() {
  // 1 × 1 pixel.
  const picture =
      'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

  Future<Rect> next(WidgetTester tester, String direction, bool scrolls,
      Map<String, dynamic> size, String src) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    final line = {
      'type': 'linear',
      'direction': direction,
      'children': [
        {'type': 'kenBurnsImage', 'src': src, ...size},
        {'type': 'text', 'content': 'after'},
      ],
    };
    await runtime.initialize({
      'type': 'page',
      'content': scrolls
          ? {
              'type': 'singleChildScrollView',
              'scrollDirection': direction,
              'child': line
            }
          : line,
    });
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.runAsync(() => precacheImage(
        MemoryImage(UriData.parse(picture).contentAsBytes()),
        tester.element(find.byType(MaterialApp).first)));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    return tester.getRect(find.text('after'));
  }

  for (final direction in ['vertical', 'horizontal']) {
    for (final scrolls in [false, true]) {
      for (final src in [picture, '{{none}}']) {
        testWidgets(
            'no size: $direction, scrolls $scrolls, '
            '${src != picture ? 'no picture' : 'a picture'}', (tester) async {
          final after = await next(tester, direction, scrolls, {}, src);
          expect(after.isFinite, isTrue);
          expect(direction == 'vertical' ? after.top : after.left,
              lessThanOrEqualTo(2));
        });
      }
    }
  }

  testWidgets('a declared size stands', (tester) async {
    final after = await next(
        tester, 'vertical', false, {'width': 200, 'height': 120}, picture);
    expect(after.top, 120);
    expect(tester.getSize(find.byType(Image)), const Size(200, 120));
  });
}
