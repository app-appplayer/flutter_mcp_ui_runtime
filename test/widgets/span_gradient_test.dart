import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// A `shader` of one run of a `richText` (02 §2.5.2), on the pixels.
void main() {
  Map<String, dynamic> fill(String from, String to) => {
        'type': 'linear',
        'colors': [from, to],
        'begin': 'centerLeft',
        'end': 'centerRight',
      };

  Future<Color Function(double, double)> draw(
      WidgetTester tester, Map<String, dynamic> text) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize({
      'type': 'page',
      'content': {'type': 'richText', ...text},
    });
    const key = Key('shot');
    await tester.pumpWidget(MaterialApp(
        home: RepaintBoundary(key: key, child: runtime.buildUI())));
    await tester.pumpAndSettle();
    final boundary =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
    late ui.Image image;
    late List<int> bytes;
    await tester.runAsync(() async {
      image = await boundary.toImage();
      bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
          .buffer
          .asUint8List();
    });
    final corner = tester.getTopLeft(find.byType(RichText).first);
    return (x, y) {
      final at = ((corner.dy + y).round() * image.width +
              (corner.dx + x).round()) *
          4;
      return Color.fromARGB(255, bytes[at], bytes[at + 1], bytes[at + 2]);
    };
  }

  // The test font draws every letter as a full square of the font size.
  testWidgets('one run is filled, the others keep their colour',
      (tester) async {
    final at = await draw(tester, {
      'style': {'fontSize': 20, 'color': '#00FF00', 'lineHeight': 1},
      'spans': [
        {'text': 'aa'},
        {
          'text': 'bbbb',
          'style': {'shader': fill('#FF0000', '#0000FF')},
        },
        {'text': 'cc'},
      ],
    });
    expect(at(10, 10), const Color(0xFF00FF00));
    expect(at(150, 10), const Color(0xFF00FF00));
    final left = at(43, 10), right = at(117, 10);
    expect(left.r, greaterThan(.9));
    expect(left.b, lessThan(.1));
    expect(right.b, greaterThan(.9));
    expect(right.r, lessThan(.1));
    expect(at(80, 10).r, closeTo(.5, .05));
  });

  testWidgets('a fill in a filled paragraph is its own', (tester) async {
    final at = await draw(tester, {
      'style': {
        'fontSize': 20,
        'lineHeight': 1,
        'shader': fill('#00FF00', '#00FF00'),
      },
      'spans': [
        {'text': 'aa'},
        {
          'text': 'bb',
          'style': {'shader': fill('#FF0000', '#FF0000')},
        },
      ],
    });
    expect(at(10, 10), const Color(0xFF00FF00));
    expect(at(50, 10), const Color(0xFFFF0000));
  });

  testWidgets('beside a drop cap, the cap with its run', (tester) async {
    final at = await draw(tester, {
      'style': {'fontSize': 20, 'color': '#00FF00', 'lineHeight': 1},
      'dropCap': {'lines': 2},
      'spans': [
        {
          'text': 'abb',
          'style': {'shader': fill('#FF0000', '#FF0000')},
        },
        {'text': 'cc'},
      ],
    });
    expect(at(20, 20), const Color(0xFFFF0000));
    expect(at(58, 10), const Color(0xFFFF0000));
    expect(at(108, 10), const Color(0xFF00FF00));
  });
}
