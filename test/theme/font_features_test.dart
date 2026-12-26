import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// `fontFeatureSettings` (05 §5.4.2) from the document to the glyphs.
void main() {
  testWidgets('of a theme role and of one text', (tester) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize(
      {
        'type': 'application',
        'title': 'a',
        'version': '1.5',
        'initialRoute': '/',
        'theme': {
          'typography': {
            'bodyLarge': {
              'fontSize': 16,
              'fontFeatureSettings': ['tnum', 'zero=1', 'not a tag'],
            },
          },
        },
        'routes': {'/': 'ui://home'},
      },
      pageLoader: (_) async => {
        'type': 'page',
        'content': {
          'type': 'linear',
          'direction': 'vertical',
          'children': [
            {'type': 'text', 'content': 'role', 'variant': 'bodyLarge'},
            {
              'type': 'text',
              'content': 'own',
              'style': {
                'fontFeatureSettings': ['smcp'],
              },
            },
          ],
        },
      },
    );
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    List<FontFeature>? of(String text) =>
        tester.widget<Text>(find.text(text)).style?.fontFeatures;
    expect(of('role'),
        const [FontFeature('tnum', 1), FontFeature('zero', 1)]);
    expect(of('own'), const [FontFeature('smcp', 1)]);
  });
}
