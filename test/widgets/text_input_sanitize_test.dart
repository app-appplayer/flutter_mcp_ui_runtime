import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<MCPUIRuntime> show(
      WidgetTester tester, Map<String, dynamic> field) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize({
      'type': 'page',
      'content': {'type': 'textInput', 'binding': 'v', ...field},
    });
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    return runtime;
  }

  for (final debounce in [null, 100]) {
    group('debounce $debounce', () {
      Future<void> type(WidgetTester tester, String text) async {
        await tester.enterText(find.byType(TextField), text);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
      }

      for (final (kind, typed, value) in [
        ('text', ' a b ', 'a b'),
        ('email', ' a@b.co ', 'a@b.co'),
        ('phone', '+82 10-1234', '+82101234'),
        ('number', '1,234 ', '1234'),
      ]) {
        testWidgets('$kind is handed over clean', (tester) async {
          final runtime = await show(tester, {
            if (debounce != null) 'debounce': debounce,
            'validation': {'kind': kind, 'sanitize': true},
          });
          await type(tester, typed);
          expect(runtime.stateManager.get<Object?>('v'), value);
          // What stands in the field is what was typed.
          expect(find.text(typed), findsOneWidget);
        });
      }

      testWidgets('without `sanitize` it is as typed', (tester) async {
        final runtime = await show(tester, {
          if (debounce != null) 'debounce': debounce,
          'validation': {'kind': 'text'},
        });
        await type(tester, ' a ');
        expect(runtime.stateManager.get<Object?>('v'), ' a ');
      });

      testWidgets('a rule that fails is said', (tester) async {
        await show(tester, {
          if (debounce != null) 'debounce': debounce,
          'validation': [
            {'rule': 'minLength', 'value': 3, 'message': 'Too short'}
          ],
        });
        await type(tester, 'ab');
        expect(find.text('Too short'), findsOneWidget);
        await type(tester, 'abc');
        expect(find.text('Too short'), findsNothing);
      });
    });
  }
}
