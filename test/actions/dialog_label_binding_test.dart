// Button labels of a `dialog` action are a value position like `title` and
// `content`: a binding in them is resolved before the button is drawn. They
// were put on the button as written, so a localised app saw the raw
// `{{i18n.common.cancel}}`.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/services/dialog_service.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ActionHandler actionHandler;
  late StateManager stateManager;
  late BindingEngine bindingEngine;
  late RenderContext context;

  setUp(() {
    actionHandler = ActionHandler();
    stateManager = StateManager()
      ..initialize(<String, dynamic>{
        'labels': {'cancel': 'Abbrechen', 'ok': 'Weiter', 'red': 'Rot'},
      });
    bindingEngine = BindingEngine();
    final widgetRegistry = WidgetRegistry();
    DefaultWidgets.registerAll(widgetRegistry);
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: widgetRegistry,
        bindingEngine: bindingEngine,
        actionHandler: actionHandler,
        stateManager: stateManager,
      ),
      stateManager: stateManager,
      bindingEngine: bindingEngine,
      actionHandler: actionHandler,
      themeManager: ThemeManager.instance..reset(),
    );
  });

  tearDown(() {
    bindingEngine.dispose();
    stateManager.dispose();
  });

  Future<void> mountApp(WidgetTester tester) => tester.pumpWidget(MaterialApp(
        navigatorKey: DialogService.navigatorKey,
        home: const Scaffold(body: Text('page')),
      ));

  testWidgets('alert action labels are resolved', (tester) async {
    await mountApp(tester);
    final pending = actionHandler.execute({
      'type': 'dialog',
      'dialog': {
        'type': 'alert',
        'title': 'Confirm',
        'content': 'Sure?',
        'actions': [
          {'label': '{{labels.cancel}}', 'action': 'close'},
          {'label': '{{labels.ok}}', 'action': 'close', 'primary': true},
        ],
      },
    }, context);
    await tester.pumpAndSettle();

    expect(find.text('Abbrechen'), findsOneWidget);
    expect(find.text('Weiter'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);

    await tester.tap(find.text('Weiter'));
    await tester.pumpAndSettle();
    await pending;
  });

  testWidgets('simple dialog option labels are resolved', (tester) async {
    await mountApp(tester);
    final pending = actionHandler.execute({
      'type': 'dialog',
      'dialog': {
        'type': 'simple',
        'title': 'Pick',
        'options': [
          {'label': '{{labels.red}}', 'value': 'r'},
        ],
      },
    }, context);
    await tester.pumpAndSettle();

    expect(find.text('Rot'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);

    await tester.tap(find.text('Rot'));
    await tester.pumpAndSettle();
    await pending;
  });

  testWidgets('a plain label is unchanged', (tester) async {
    await mountApp(tester);
    final pending = actionHandler.execute({
      'type': 'dialog',
      'dialog': {
        'type': 'alert',
        'content': 'x',
        'actions': [
          {'label': 'OK', 'action': 'close'},
        ],
      },
    }, context);
    await tester.pumpAndSettle();
    expect(find.text('OK'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await pending;
  });
}
