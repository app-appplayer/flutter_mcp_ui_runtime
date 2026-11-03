// Option and item labels written as `{{binding}}` or `i18n:` strings are
// resolved before they are drawn, for every widget that lists choices.
// segmentedControl, checkboxGroup, radioGroup and popupMenuButton read their
// list verbatim and put the raw expression on screen; the other choice
// widgets resolve the whole list first. This sweep pins both groups.

import 'package:flutter/gestures.dart';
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
        'l': {'one': 'Eins', 'two': 'Zwei', 'three': 'Drei'},
        'sel': 'a',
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
      home: Scaffold(body: Center(child: context.buildWidget(def))),
    ));
    await tester.pump();
  }

  List<Map<String, dynamic>> options() => [
        {'value': 'a', 'label': '{{l.one}}'},
        {'value': 'b', 'label': '{{l.two}}'},
        {'value': 'c', 'label': '{{l.three}}'},
      ];

  void expectResolved() {
    expect(find.text('Eins'), findsWidgets);
    expect(find.text('Zwei'), findsWidgets);
    expect(find.text('Drei'), findsWidgets);
    expect(find.textContaining('{{'), findsNothing);
  }

  for (final variant in ['segmented', 'tabs', 'buttons']) {
    testWidgets('segmentedControl ($variant) option labels are resolved',
        (tester) async {
      await draw(tester, {
        'type': 'segmentedControl',
        'binding': 'sel',
        'variant': variant,
        'options': options(),
      });
      expectResolved();
    });
  }

  testWidgets('checkboxGroup option labels are resolved', (tester) async {
    await draw(tester, {
      'type': 'checkboxGroup',
      'binding': 'picked',
      'options': options(),
    });
    expectResolved();
  });

  testWidgets('radioGroup option labels are resolved', (tester) async {
    await draw(tester, {
      'type': 'radioGroup',
      'binding': 'sel',
      'options': options(),
    });
    expectResolved();
  });

  testWidgets('select selected label is resolved', (tester) async {
    await draw(tester, {
      'type': 'select',
      'binding': 'sel',
      'options': options(),
    });
    expect(find.text('Eins'), findsWidgets);
    expect(find.textContaining('{{'), findsNothing);
  });

  testWidgets('breadcrumb labels are resolved', (tester) async {
    await draw(tester, {
      'type': 'breadcrumb',
      'items': [
        {'label': '{{l.one}}', 'route': '/a'},
        {'label': '{{l.two}}'},
      ],
    });
    expect(find.text('Eins'), findsOneWidget);
    expect(find.text('Zwei'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);
  });

  testWidgets('menu labels, including children, are resolved', (tester) async {
    await draw(tester, {
      'type': 'menu',
      'openKeys': 'open',
      'items': [
        {'key': 'a', 'label': '{{l.one}}'},
        {
          'key': 'g',
          'label': '{{l.two}}',
          'children': [
            {'key': 'c', 'label': '{{l.three}}'},
          ],
        },
      ],
    });
    expect(find.text('Eins'), findsOneWidget);
    expect(find.text('Zwei'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);
  });

  testWidgets('popupMenuButton item labels are resolved once opened',
      (tester) async {
    await draw(tester, {
      'type': 'popupMenuButton',
      'items': [
        {'value': 'a', 'label': '{{l.one}}'},
        {'value': 'b', 'text': '{{l.two}}'},
      ],
      'children': [
        {'type': 'text', 'content': 'open'},
      ],
    });
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Eins'), findsOneWidget);
    expect(find.text('Zwei'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);
  });

  testWidgets('contextMenu item labels are resolved once opened',
      (tester) async {
    await draw(tester, {
      'type': 'contextMenu',
      'items': [
        {'key': 'a', 'label': '{{l.one}}'},
        {'key': 'b', 'label': '{{l.two}}'},
      ],
      'child': {'type': 'text', 'content': 'target'},
    });
    await tester.tap(find.text('target'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Eins'), findsOneWidget);
    expect(find.text('Zwei'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);
  });

  testWidgets('combobox suggestion labels are resolved', (tester) async {
    await draw(tester, {
      'type': 'combobox',
      'binding': 'q',
      'minChars': 0,
      'options': options(),
    });
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(find.textContaining('{{'), findsNothing);
  });

  testWidgets('multiSelect option labels are resolved', (tester) async {
    await draw(tester, {
      'type': 'multiSelect',
      'binding': 'many',
      'options': options(),
    });
    await tester.tap(find.byType(InkWell).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('{{'), findsNothing);
  });
}
