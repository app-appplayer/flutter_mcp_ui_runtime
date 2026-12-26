import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// A control drawn as an icon takes its name from the host (12 §12.11).
class _Keys implements WordsPort {
  @override
  String? word(String key, Locale locale) => '<$key>';
}

void main() {
  final widgets = <(Map<String, dynamic>, List<String>)>[
    (
      {'type': 'textInput', 'obscureText': true, 'showToggle': true},
      ['textInput.show']
    ),
    (
      {'type': 'numberStepper', 'value': 1},
      ['number.decrease', 'number.increase']
    ),
    (
      {'type': 'numberField', 'value': 1, 'step': 1, 'showStepper': true},
      ['number.decrease', 'number.increase']
    ),
    (
      {'type': 'calendar', 'height': 400},
      ['calendar.previous', 'calendar.next']
    ),
    (
      {'type': 'mediaPlayer', 'source': 'https://example.com/a.mp3', 'mediaType': 'audio'},
      ['mediaPlayer.play', 'mediaPlayer.back', 'mediaPlayer.forward', 'mediaPlayer.volume']
    ),
    (
      {
        'type': 'popupMenuButton',
        'items': [
          {'value': 'a', 'label': 'a'}
        ]
      },
      ['a11y.menu']
    ),
  ];

  for (final (definition, keys) in widgets) {
    testWidgets('${definition['type']}', (tester) async {
      final semantics = tester.ensureSemantics();
      final runtime = MCPUIRuntime();
      addTearDown(runtime.destroy);
      runtime.engine.capabilities = RuntimeCapabilities(words: _Keys());
      await runtime.initialize({'type': 'page', 'content': definition});
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      await tester.pump(const Duration(milliseconds: 100));
      for (final key in keys) {
        expect(
            find.byWidgetPredicate((widget) =>
                widget is Tooltip && widget.message == '<$key>' ||
                widget is Icon && widget.semanticLabel == '<$key>'),
            findsOneWidget,
            reason: key);
      }
      semantics.dispose();
    });
  }
}
