import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/code_folding.dart';
import 'package:flutter_test/flutter_test.dart';

/// The regions of a `codeEditor` (10 §10.14).
void main() {
  const code = '{\n  "a": {\n    "b": 1\n  },\n  "c": 2\n}\n';

  group('regions', () {
    CodeFolding of(String text) => CodeFolding(tabSize: 2)..update(text);

    test('are the deeper lines after one', () {
      expect(of(code).regions, {0: 4, 1: 2});
      expect(of('def f():\n\treturn 1\n\nx = 1').regions, {0: 1});
      expect(of('a\n  b\n\n  c\n\n').regions, {0: 3});
      expect(of('a').regions, isEmpty);
      expect(of('').regions, isEmpty);
    });

    test('hide their lines, one within another once', () {
      final folding = of(code)..foldAll();
      expect(folding.hidden, [
        TextRange(start: 2, end: code.indexOf('}\n', 30)),
      ]);
    });

    test('stay folded where the text changes elsewhere', () {
      final folding = of(code)..toggle(1);
      folding.update('// x\n$code');
      expect(folding.isFolded(2), isTrue);
      folding.update('// x\n${code.replaceAll('    "b": 1\n', '')}');
      expect(folding.hidden, isEmpty);
    });
  });

  late MCPUIRuntime runtime;

  Future<void> show(WidgetTester tester, Map<String, dynamic> editor,
      {String version = '1.5', double width = 600}) async {
    runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize({
      'type': 'page',
      'version': version,
      'state': {
        'initial': {'code': code}
      },
      'content': {
        'type': 'codeEditor',
        'language': 'json',
        'code': '{{code}}',
        'width': width,
        'onChange': {
          'type': 'state',
          'action': 'set',
          'binding': 'code',
          'value': '{{event.value}}',
        },
        ...editor,
      },
    });
    await tester.pumpWidget(MaterialApp(
        home: Align(alignment: Alignment.topLeft, child: runtime.buildUI())));
    await tester.pumpAndSettle();
  }

  double fieldHeight(WidgetTester tester) =>
      tester.getSize(find.byType(EditableText)).height;

  testWidgets('a region folds and opens; the text is whole', (tester) async {
    await show(tester, {});
    final open = fieldHeight(tester);
    expect(find.byIcon(Icons.expand_more), findsNWidgets(2));
    final last = tester.getTopLeft(find.text('6')).dy;
    await tester.tap(find.byIcon(Icons.expand_more).last);
    await tester.pumpAndSettle();
    // Line 3 is away; the lines after it have moved up by one.
    expect(find.text('3'), findsNothing);
    expect(open - fieldHeight(tester), closeTo(21, .5));
    expect(last - tester.getTopLeft(find.text('6')).dy, closeTo(21, .5));
    expect(tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        code);
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    expect(fieldHeight(tester), open);
  });

  testWidgets('`expandAll: false` closes all on load', (tester) async {
    await show(tester, {'expandAll': false});
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    expect(find.text('5'), findsNothing);
    expect(find.text('6'), findsOneWidget);
  });

  testWidgets('the caret opens what it enters, and typing keeps the rest',
      (tester) async {
    await show(tester, {'expandAll': false});
    final controller =
        tester.widget<EditableText>(find.byType(EditableText)).controller;
    await tester.showKeyboard(find.byType(EditableText));
    controller.selection =
        TextSelection.collapsed(offset: code.indexOf('"c"'));
    await tester.pumpAndSettle();
    expect(find.text('5'), findsOneWidget);
    // The region within is still folded.
    expect(find.text('3'), findsNothing);
    tester.testTextInput.updateEditingValue(TextEditingValue(
      text: code.replaceFirst('"c"', '"cc"'),
      selection: TextSelection.collapsed(offset: code.indexOf('"c"') + 3),
    ));
    await tester.pumpAndSettle();
    expect(runtime.stateManager.get<Object?>('code'), contains('"cc": 2'));
    expect(runtime.stateManager.get<Object?>('code'), contains('"b": 1'));
    expect(find.text('3'), findsNothing);
  });

  testWidgets('a document of 1.4 shows every line', (tester) async {
    await show(tester, {'expandAll': false}, version: '1.4');
    expect(find.byIcon(Icons.chevron_right), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsNothing);
    expect(find.text('5'), findsOneWidget);
  });

  testWidgets('a number stands by its line where a line above it wraps',
      (tester) async {
    await show(tester, {
      'code': '${'word ' * 10}\nend',
      'width': 300.0,
    });
    final rows = fieldHeight(tester) / 21;
    expect(rows, greaterThan(3));
    expect(
        tester.getTopLeft(find.text('2')).dy -
            tester.getTopLeft(find.text('1')).dy,
        closeTo((rows - 1) * 21, 1));
  });
}
