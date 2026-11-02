import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_expression.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// Spec 03 §3.2.1: `Literal := String | Number | Boolean | Null | Array |
/// Object`. Array and object literals used to fall through to a path lookup, so
/// `x ?? []` failed with a path-syntax error as soon as `x` was null.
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
      'facts': null,
      'present': ['a', 'b'],
      'n': 3,
      'none': <dynamic>[],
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

  test('parses an empty array literal', () {
    final e = BindingExpression.parse('[]');
    expect(e.type, ExpressionType.arrayLiteral);
    expect(e.arguments, isEmpty);
  });

  test('`x ?? []` yields an empty list when x is null', () {
    expect(engine.resolve<dynamic>('{{facts ?? []}}', context), <dynamic>[]);
  });

  test('`x ?? []` keeps x when it has a value', () {
    expect(engine.resolve<dynamic>('{{present ?? []}}', context), ['a', 'b']);
  });

  test('array literal with mixed elements', () {
    expect(
      engine.resolve<dynamic>("{{[1, n, 'x, y', present]}}", context),
      [
        1,
        3,
        'x, y',
        ['a', 'b'],
      ],
    );
  });

  test('nested array literal', () {
    expect(
        engine.resolve<dynamic>('{{[[1, 2], []]}}', context), [
      [1, 2],
      <dynamic>[],
    ]);
  });

  test('an array literal as a function argument keeps its commas', () {
    final e = BindingExpression.parse('length([1, 2, 3])');
    expect(e.type, ExpressionType.functionCall);
    expect(e.arguments, hasLength(1));
    expect(e.arguments!.first.type, ExpressionType.arrayLiteral);
  });

  test('object literal', () {
    expect(
      engine.resolve<dynamic>("{{ {a: 1, 'b c': n} }}", context),
      {'a': 1, 'b c': 3},
    );
  });

  test('`x ?? {}` yields an empty map when x is null', () {
    expect(engine.resolve<dynamic>('{{facts ?? {}}}', context), isA<Map>());
  });

  test('index access and plain paths are unchanged', () {
    expect(engine.resolve<dynamic>('{{present[1]}}', context), 'b');
    expect(engine.resolve<dynamic>('{{present.length}}', context), 2);
    expect(engine.resolve<dynamic>('{{n > 2 ? 1 : 0}}', context), 1);
  });
}
