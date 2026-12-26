// An `Alignment` slot follows the text direction for its `Start` / `End`
// names and stays put for `Left` / `Right` names and `{x, y}` pairs, in
// every widget that has one.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/widget_factory.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late StateManager stateManager;
  late RenderContext context;

  setUp(() {
    stateManager = StateManager()..initialize(<String, dynamic>{'where': 'bottomEnd'});
    final registry = WidgetRegistry();
    DefaultWidgets.registerAll(registry);
    final bindingEngine = BindingEngine();
    final actionHandler = ActionHandler();
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: registry,
        bindingEngine: bindingEngine,
        actionHandler: actionHandler,
        stateManager: stateManager,
      ),
      stateManager: stateManager,
      bindingEngine: bindingEngine,
      actionHandler: actionHandler,
      themeManager: ThemeManager.instance,
    );
  });

  Future<void> pump(WidgetTester tester, Map<String, dynamic> definition,
      {TextDirection direction = TextDirection.rtl}) async {
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: direction,
        child: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: context.renderer.renderWidget(definition, context),
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  Map<String, dynamic> mark() => {'type': 'box', 'width': 20, 'height': 20, 'color': '#FF0000', 'key': 'mark'};

  group('readAlignment', () {
    test('Start and End names follow the text direction', () {
      expect(readAlignment('topStart', context), AlignmentDirectional.topStart);
      expect(readAlignment('centerEnd', context), AlignmentDirectional.centerEnd);
      expect(readAlignment('bottomEnd', context)!.resolve(TextDirection.rtl), Alignment.bottomLeft);
      expect(readAlignment('bottomEnd', context)!.resolve(TextDirection.ltr), Alignment.bottomRight);
    });

    test('Left and Right names and a pair are visual', () {
      expect(readAlignment('topLeft', context), Alignment.topLeft);
      expect(readAlignment('centerRight', context), Alignment.centerRight);
      expect(readAlignment({'x': -0.5, 'y': 1}, context), const Alignment(-0.5, 1));
    });

    test('a binding is read, and an unknown value is nothing', () {
      expect(readAlignment('{{where}}', context), AlignmentDirectional.bottomEnd);
      expect(readAlignment('sideways', context), isNull);
      expect(readAlignment(null, context), isNull);
      expect(readAlignment({'x': 1}, context), isNull);
    });
  });

  group('in a right-to-left layout', () {
    testWidgets('align puts topStart on the right and topLeft on the left', (tester) async {
      await pump(tester, {'type': 'align', 'alignment': 'topStart', 'child': mark()});
      final start = tester.widget<Align>(find.byType(Align).first);
      expect(start.alignment.resolve(TextDirection.rtl), Alignment.topRight);

      await pump(tester, {'type': 'align', 'alignment': 'topLeft', 'child': mark()});
      final left = tester.widget<Align>(find.byType(Align).first);
      expect(left.alignment.resolve(TextDirection.rtl), Alignment.topLeft);
    });

    testWidgets('box, fittedBox and stack agree on what topEnd is', (tester) async {
      for (final type in ['box', 'fittedBox', 'stack']) {
        await pump(tester, {
          'type': type,
          'alignment': 'topEnd',
          'width': 200,
          'height': 200,
          if (type == 'stack') 'children': [mark()] else 'child': mark(),
        });
        final geometry = switch (type) {
          'box' => tester.widget<Container>(find.byType(Container).first).alignment,
          'fittedBox' => tester.widget<FittedBox>(find.byType(FittedBox).first).alignment,
          _ => tester
              .widgetList<Stack>(find.byType(Stack))
              .firstWhere((stack) => stack.alignment is AlignmentDirectional)
              .alignment,
        };
        expect(geometry!.resolve(TextDirection.rtl), Alignment.topLeft, reason: type);
      }
    });

    testWidgets('image reads the Start and End names', (tester) async {
      await pump(tester, {
        'type': 'image',
        'src': 'assets/none.png',
        'alignment': 'bottomStart',
        'width': 50,
        'height': 50,
      });
      final image = tester.widget<Image>(find.byType(Image).first);
      expect(image.alignment, AlignmentDirectional.bottomStart);
      tester.takeException();
    });

    testWidgets('a pair is taken as written', (tester) async {
      await pump(tester, {
        'type': 'align',
        'alignment': {'x': -1, 'y': 0},
        'child': mark(),
      });
      expect(tester.widget<Align>(find.byType(Align).first).alignment, const Alignment(-1, 0));
    });

    testWidgets('a gradient that runs from start to end fills text and a box', (tester) async {
      final gradient = {
        'type': 'linear',
        'colors': ['#FF0000', '#0000FF'],
        'begin': 'centerStart',
        'end': 'centerEnd',
      };
      await pump(tester, {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {'type': 'text', 'content': 'filled', 'shader': gradient},
          {
            'type': 'box',
            'width': 100,
            'height': 40,
            'decoration': {'gradient': gradient},
          },
        ],
      });
      expect(tester.takeException(), isNull);
      expect(find.text('filled'), findsOneWidget);
      final box = tester.widgetList<Container>(find.byType(Container)).firstWhere((c) => c.decoration is BoxDecoration && (c.decoration as BoxDecoration).gradient != null);
      final drawn = (box.decoration as BoxDecoration).gradient as LinearGradient;
      expect(drawn.begin.resolve(TextDirection.rtl), Alignment.centerRight);
    });
  });

  testWidgets('left to right, the Start names are the left as before', (tester) async {
    await pump(tester, {'type': 'align', 'alignment': 'bottomStart', 'child': mark()}, direction: TextDirection.ltr);
    final align = tester.widget<Align>(find.byType(Align).first);
    expect(align.alignment.resolve(TextDirection.ltr), Alignment.bottomLeft);
  });
}
