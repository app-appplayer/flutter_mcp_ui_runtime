import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_expression.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// Spec 03 §3.2.3: `?:` binds loosest, below `??`. The ternary split took the
/// first `?` of the expression, which for `(a ?? 0) > 0 ? x : y` was the `?`
/// of `??`, so the condition was cut short and the value came out null.
void main() {
  late BindingEngine engine;
  late StateManager state;
  late RenderContext context;

  setUp(() {
    engine = BindingEngine();
    state = StateManager();
    final actionHandler = ActionHandler();
    final themeManager = ThemeManager();
    state.initialize({
      'a': 4,
      'missing': null,
      'label': 'why?',
    });
    final renderer = Renderer(
      widgetRegistry: WidgetRegistry(),
      bindingEngine: engine,
      actionHandler: actionHandler,
      stateManager: state,
    );
    context = RenderContext(
      renderer: renderer,
      stateManager: state,
      actionHandler: actionHandler,
      themeManager: themeManager,
      bindingEngine: engine,
      buildContext: null,
    );
  });

  test('`??` in the condition is not the ternary `?`', () {
    expect(engine.resolve<dynamic>('{{(a ?? 0) > 0 ? a / 2 : 0}}', context), 2);
    expect(
        engine.resolve<dynamic>('{{(missing ?? 0) > 0 ? a / 2 : 0}}', context),
        0);
  });

  test('`??` in a branch is kept whole', () {
    expect(engine.resolve<dynamic>('{{a > 3 ? missing ?? 7 : 1}}', context), 7);
    expect(engine.resolve<dynamic>('{{a > 9 ? 1 : missing ?? 8}}', context), 8);
  });

  test('a `?` inside a string literal does not split the expression', () {
    expect(
        engine.resolve<dynamic>("{{a > 3 ? 'why?' : 'no'}}", context), 'why?');
    expect(engine.resolve<dynamic>("{{'is?' == label ? 1 : 2}}", context), 2);
  });

  test('a ternary inside parentheses is parsed where it stands', () {
    expect(engine.resolve<dynamic>('{{(a > 3 ? 10 : 20) + 1}}', context), 11);
  });

  test('a plain `??` expression still parses as null coalescing', () {
    final e = BindingExpression.parse('missing ?? 0');
    expect(e.type, isNot(ExpressionType.conditional));
    expect(engine.resolve<dynamic>('{{missing ?? 0}}', context), 0);
  });

  test('nested ternaries still match their own colon', () {
    expect(
        engine.resolve<dynamic>(
            '{{a > 5 ? 1 : (a ?? 0) > 3 ? 2 : 3}}', context),
        2);
  });
}
