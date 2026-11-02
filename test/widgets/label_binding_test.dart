// Text-valued properties are value positions: a `{{binding}}` in them is
// resolved before the widget is drawn. Navigation labels, the dropdown
// placeholder and tab labels were put on screen as written, so a localised app
// saw the raw `{{…}}`. `iconButton` also kept a private icon-name table, which
// drew the error icon for names the `icon` widget knows.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late StateManager state;
  late BindingEngine engine;
  late RenderContext context;

  setUp(() {
    state = StateManager()
      ..initialize(<String, dynamic>{
        'l': {'home': 'Startseite', 'chat': 'Gespräch', 'pick': 'Wähle'},
      });
    engine = BindingEngine();
    final registry = WidgetRegistry();
    DefaultWidgets.registerAll(registry);
    final handler = ActionHandler();
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: registry,
        bindingEngine: engine,
        actionHandler: handler,
        stateManager: state,
      ),
      stateManager: state,
      bindingEngine: engine,
      actionHandler: handler,
      themeManager: ThemeManager.instance..reset(),
    );
  });

  tearDown(() {
    engine.dispose();
    state.dispose();
  });

  Future<void> draw(WidgetTester tester, Map<String, dynamic> def) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: context.buildWidget(def)),
    ));
    await tester.pump();
  }

  testWidgets('navigationRail destination labels are resolved', (tester) async {
    await draw(tester, {
      'type': 'navigationRail',
      'selectedIndex': 0,
      'destinations': [
        {'icon': 'home', 'label': '{{l.home}}'},
        {'icon': 'chat', 'label': '{{l.chat}}'},
      ],
    });
    expect(find.text('Startseite'), findsOneWidget);
    expect(find.text('Gespräch'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);
  });

  testWidgets('bottomNavigation item labels are resolved', (tester) async {
    await draw(tester, {
      'type': 'bottomNavigation',
      'items': [
        {'icon': 'home', 'label': '{{l.home}}'},
        {'icon': 'chat', 'label': '{{l.chat}}'},
      ],
    });
    expect(find.text('Startseite'), findsOneWidget);
    expect(find.text('Gespräch'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);
  });

  testWidgets('select placeholder is resolved', (tester) async {
    await draw(tester, {
      'type': 'select',
      'placeholder': '{{l.pick}}',
      'options': [
        {'label': 'A', 'value': 'a'},
      ],
    });
    expect(find.text('Wähle'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);
  });

  testWidgets('iconButton draws the same icons as the icon widget',
      (tester) async {
    await draw(tester, {
      'type': 'linear',
      'direction': 'horizontal',
      'children': [
        {'type': 'iconButton', 'icon': 'chat'},
        {'type': 'iconButton', 'icon': 'restart_alt'},
      ],
    });
    final icons = tester.widgetList<Icon>(find.byType(Icon)).toList();
    expect(icons.map((i) => i.icon), [Icons.chat, Icons.restart_alt]);
  });

  testWidgets('iconButton icon may be a binding', (tester) async {
    state.set('which', 'chat');
    await draw(tester, {'type': 'iconButton', 'icon': '{{which}}'});
    expect(tester.widget<Icon>(find.byType(Icon)).icon, Icons.chat);
  });
}
