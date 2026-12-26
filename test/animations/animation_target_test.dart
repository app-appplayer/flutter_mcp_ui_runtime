import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// MCP UI DSL 16 §16.2, §16.10 and 04 §4.10: the `animation` action moves the
/// widget it names.
void main() {
  Future<MCPUIRuntime> show(
    WidgetTester tester,
    Map<String, dynamic> target, {
    Map<String, dynamic>? action,
    MediaQueryData? media,
  }) async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'state': {
        'initial': {'done': 0, 'code': ''}
      },
      'content': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          target,
          if (action != null)
            {
              'type': 'button',
              'label': 'go',
              'onTap': {
                ...action,
                'onError': {
                  'type': 'state',
                  'action': 'set',
                  'binding': 'code',
                  'value': '{{event.code}}'
                }
              }
            },
        ],
      },
    });
    addTearDown(runtime.destroy);
    final ui = Builder(builder: (context) => runtime.buildUI(context: context));
    await tester.pumpWidget(MaterialApp(
        home: media == null ? ui : MediaQuery(data: media, child: ui)));
    await tester.pump();
    return runtime;
  }

  Map<String, dynamic> animate(Map<String, dynamic> fields) => {
        'type': 'animation',
        'target': 'hero',
        ...fields,
        'onComplete': {
          'type': 'state',
          'action': 'increment',
          'binding': 'done'
        },
      };

  const hero = {'type': 'text', 'text': 'hero', 'id': 'hero'};

  double opacity(WidgetTester tester) => tester
      .widget<Opacity>(find
          .ancestor(of: find.text('hero'), matching: find.byType(Opacity))
          .first)
      .opacity;

  testWidgets('drives a property from its value on screen and keeps the end',
      (tester) async {
    final runtime = await show(tester, hero,
        action: animate({
          'property': 'opacity',
          'to': 0.0,
          'duration': 400,
          'curve': 'linear'
        }));
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity(tester), closeTo(0.75, 0.01));
    expect(runtime.stateManager.get('done'), 0);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(opacity(tester), 0.0);
    expect(runtime.stateManager.get('done'), 1);
  });

  testWidgets('delay, repeat and reverse', (tester) async {
    final runtime = await show(tester, hero,
        action: animate({
          'property': 'opacity',
          'from': 0.0,
          'to': 1.0,
          'duration': 100,
          'delay': 100,
          'curve': 'linear',
          'repeat': 2,
          'reverse': true,
        }));
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity(tester), 0.0, reason: 'still waiting');
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity(tester), closeTo(0.5, 0.01));
    await tester.pump(const Duration(milliseconds: 75));
    expect(opacity(tester), closeTo(0.75, 0.01), reason: 'on the way back');
    expect(runtime.stateManager.get('done'), 0);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(opacity(tester), 0.0);
    expect(runtime.stateManager.get('done'), 1);
  });

  testWidgets('a property the widget declares is redrawn', (tester) async {
    await show(
      tester,
      {
        'type': 'box',
        'id': 'hero',
        'width': 100,
        'height': 40,
        'color': '#FF000000',
      },
      action: {
        'type': 'parallel',
        'actions': [
          animate({'property': 'width', 'to': 200, 'duration': 100}),
          animate({'property': 'color', 'to': '#FFFFFFFF', 'duration': 100}),
        ],
      },
    );
    final box = find.byWidgetPredicate((w) =>
        w is Container &&
        (w.color != null || (w.decoration as BoxDecoration?)?.color != null));
    expect(tester.getSize(box.first).width, 100);
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(tester.getSize(box.first).width, 200);
    final shown = tester.widget<Container>(box.first);
    expect(shown.color ?? (shown.decoration! as BoxDecoration).color,
        const Color(0xFFFFFFFF));
  });

  testWidgets('a ready-made animation by name', (tester) async {
    await show(tester, hero,
        action: animate({'animation': 'fadeOut', 'duration': 100}));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(opacity(tester), 0.0);
  });

  testWidgets('an id that is not on screen is a failure', (tester) async {
    final runtime = await show(tester, hero,
        action: {...animate({'property': 'opacity', 'to': 0}), 'target': 'no'});
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(runtime.stateManager.get('code'), 'ANIMATION_TARGET_NOT_FOUND');
    expect(runtime.stateManager.get('done'), 0);
  });

  testWidgets('reduced motion goes to the end at once', (tester) async {
    final runtime = await show(tester, hero,
        media: const MediaQueryData(disableAnimations: true),
        action:
            animate({'property': 'opacity', 'to': 0.0, 'duration': 9000}));
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump();
    expect(opacity(tester), 0.0);
    await tester.pumpAndSettle();
    expect(runtime.stateManager.get('done'), 1);
  });

  testWidgets('a widget plays the composition it declares', (tester) async {
    await show(tester, {
      'type': 'text',
      'text': 'hero',
      'animation': {
        'compose': 'sequence',
        'animations': [
          {
            'property': 'opacity',
            'from': 0,
            'to': 1,
            'duration': 100,
            'curve': 'linear'
          },
          {
            'property': 'translateX',
            'from': 0,
            'to': 50,
            'duration': 100,
            'curve': 'linear'
          },
        ],
      },
    });
    await tester.pump();
    final start = tester.getTopLeft(find.text('hero')).dx;
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity(tester), closeTo(0.5, 0.01));
    expect(tester.getTopLeft(find.text('hero')).dx, start);
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity(tester), 1.0);
    expect(tester.getTopLeft(find.text('hero')).dx, closeTo(start + 25, 0.5));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('hero')).dx, closeTo(start + 50, 0.5));
  });

  testWidgets('what the person typed survives an animation', (tester) async {
    await show(tester, {'type': 'textInput', 'id': 'hero', 'label': 'name'},
        action: animate({'property': 'opacity', 'to': 0.5, 'duration': 100})
          ..remove('onComplete'));
    await tester.enterText(find.byType(EditableText), 'typed');
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('typed'), findsOneWidget);
  });
}
