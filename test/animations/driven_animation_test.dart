import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// An `animation` a gesture (16 §16.7) or a scroll (16 §16.8) drives.
void main() {
  late MCPUIRuntime runtime;

  Future<void> show(WidgetTester tester, Map<String, dynamic> content) async {
    runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize({
      'type': 'page',
      'version': '1.5',
      'state': {
        'initial': {'count': 0, 'end': -200}
      },
      'content': content,
    });
    await tester.pumpWidget(MaterialApp(
        home: Align(alignment: Alignment.topLeft, child: runtime.buildUI())));
    await tester.pumpAndSettle();
  }

  Object? count() => runtime.stateManager.get<Object?>('count');

  Map<String, dynamic> box(Map<String, dynamic> animation, [Object? child]) => {
        'type': 'center',
        'child': {
          'type': 'box',
          'width': 300,
          'height': 200,
          'color': '#FF0000',
          'child': child ?? {'type': 'text', 'content': 'x'},
          'animation': {
            'driver': 'gesture',
            ...animation,
            'onComplete': {
              'type': 'state',
              'action': 'increment',
              'binding': 'count',
            },
          },
        },
      };

  final swipe = {
    'gesture': 'horizontalDrag',
    'range': {'min': '{{end}}', 'max': 0},
    'properties': {
      'translateX': {'from': 0, 'to': -200},
      'opacity': {'from': 1, 'to': 0},
    },
  };

  double opacity(WidgetTester tester) => tester
      .widget<Opacity>(
          find.ancestor(of: find.text('x'), matching: find.byType(Opacity)).first)
      .opacity;

  Future<TestGesture> hold(WidgetTester tester, Offset slop) async {
    final finger = await tester.startGesture(tester.getCenter(find.text('x')));
    await finger.moveBy(slop);
    return finger;
  }

  testWidgets('it follows the finger, and goes on to its end', (tester) async {
    await show(tester, box(swipe));
    final rest = tester.getCenter(find.text('x')).dx;
    expect(opacity(tester), 1);
    final finger = await hold(tester, const Offset(-20, 0));
    await finger.moveBy(const Offset(-120, 0));
    await tester.pump();
    final moved = rest - tester.getCenter(find.text('x')).dx;
    expect(moved, inInclusiveRange(119, 141));
    expect(opacity(tester), closeTo(1 - moved / 200, .001));
    expect(count(), 0);
    await finger.up();
    await tester.pumpAndSettle();
    expect(opacity(tester), 0);
    expect(count(), 1);
  });

  testWidgets('let go before half of the way, it goes back', (tester) async {
    await show(tester, box(swipe));
    final rest = tester.getCenter(find.text('x'));
    final finger = await hold(tester, const Offset(-20, 0));
    await finger.moveBy(const Offset(-50, 0));
    await finger.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getCenter(find.text('x')).dx, lessThan(rest.dx));
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text('x')), rest);
    expect(count(), 0);
    // The other way there is nowhere to go.
    await tester.drag(find.text('x'), const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text('x')), rest);
  });

  group('from its end, another gesture takes it back', () {
    final tail = {'type': 'sizedBox', 'height': 300, 'width': 400};
    Map<String, dynamic> column(List<Object?> children) =>
        {'type': 'linear', 'direction': 'vertical', 'children': children};
    for (final (place, around) in <(String, Map<String, dynamic> Function(Object))>[
      ('with room around it', (it) => column([it, tail])),
      ('outside a parent of its size', (it) => column([tail, it])),
      ('scaled', (it) => column([it, tail])),
    ]) {
      for (final kind in ['horizontalDrag', 'verticalDrag']) {
        testWidgets('$place: $kind', (tester) async {
          final along =
              kind == 'horizontalDrag' ? const Offset(1, 0) : const Offset(0, 1);
          await show(
              tester,
              around({
                'type': 'box',
                'width': 90,
                'height': 60,
                'color': '#FF0000',
                'child': {'type': 'text', 'content': 'x'},
                'onTap': {
                  'type': 'state',
                  'action': 'increment',
                  'binding': 'count',
                },
                'animation': {
                  'driver': 'gesture',
                  'gesture': kind,
                  'range': {'min': 0, 'max': 100},
                  'duration': 200,
                  'properties': {
                    kind == 'horizontalDrag' ? 'translateX' : 'translateY': {
                      'from': 0,
                      'to': 100,
                    },
                    'opacity': {'from': 1, 'to': .5},
                    if (place == 'scaled') 'scale': {'from': 1, 'to': .5},
                  },
                },
              }));
          final rest = tester.getCenter(find.text('x'));
          Future<void> drag(double by) async {
            final finger =
                await tester.startGesture(tester.getCenter(find.text('x')));
            for (var i = 0; i < 10; i++) {
              await finger.moveBy(along * by / 10);
              await tester.pump();
            }
            await finger.up();
            await tester.pumpAndSettle();
          }

          await drag(90);
          expect(opacity(tester), .5);
          // Where it is seen it takes a tap, and where it was it takes none.
          await tester.tap(find.text('x'));
          await tester.pumpAndSettle();
          expect(count(), 1);
          await tester.tapAt(rest - along * 28);
          await tester.pumpAndSettle();
          expect(count(), 1);
          await drag(-130);
          expect(tester.getCenter(find.text('x')), rest);
          expect(opacity(tester), 1);
        });
      }
    }

    testWidgets('not where a scroll view cuts it off', (tester) async {
      await show(
          tester,
          column([
            {
              'type': 'sizedBox',
              'height': 100,
              'width': 400,
              'child': {
                'type': 'singleChildScrollView',
                'child': column([
                  {
                  'type': 'box',
                  'id': 'cut',
                  'width': 90,
                  'height': 60,
                  'color': '#FF0000',
                  'child': {'type': 'text', 'content': 'x'},
                  'onTap': {
                    'type': 'state',
                    'action': 'increment',
                    'binding': 'count',
                  },
                  'animation': {
                    'property': 'translateY',
                    'from': 0,
                    'to': 150,
                    'duration': 10,
                  },
                },
                  tail,
                ]),
              },
            },
            tail,
          ]));
      await tester.tapAt(tester.getCenter(find.text('x')));
      await tester.pumpAndSettle();
      expect(count(), 0);
    });
  });

  testWidgets('what is in it still takes its taps', (tester) async {
    await show(
        tester,
        box(swipe, {
          'type': 'button',
          'label': 'x',
          'onTap': {
            'type': 'state',
            'action': 'set',
            'binding': 'count',
            'value': 9,
          },
        }));
    await tester.tap(find.text('x'));
    await tester.pumpAndSettle();
    expect(count(), 9);
  });

  for (final (kind, range, second) in [
    ('pinch', {'min': 1, 'max': 2}, const Offset(100, 0)),
    ('rotate', {'min': 0, 'max': 1.5}, const Offset(-40, 80)),
  ]) {
    testWidgets('two fingers: $kind', (tester) async {
      await show(
          tester,
          box({
            'gesture': kind,
            'range': range,
            'properties': {
              'opacity': {'from': 1, 'to': 0.5},
            },
          }));
      final at = tester.getCenter(find.text('x'));
      final a = await tester.startGesture(at - const Offset(50, 0));
      final b = await tester.startGesture(at + const Offset(50, 0), pointer: 9);
      await b.moveBy(second / 2);
      await b.moveBy(second / 2);
      await tester.pump();
      expect(opacity(tester), lessThan(.95));
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      expect(opacity(tester), anyOf(1.0, .5));
      expect(count(), opacity(tester) == .5 ? 1 : 0);
    });
  }

  for (final scrolls in [false, true]) {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('pull${scrolls ? ' on what scrolls' : ''}', (tester) async {
        await show(
            tester,
            box({
              'gesture': 'pull',
              'range': {'min': 0, 'max': 100},
              'properties': {
                'opacity': {'from': 1, 'to': 0.5},
              },
            }, scrolls
                ? {
                    'type': 'singleChildScrollView',
                    'child': {
                      'type': 'sizedBox',
                      'height': 900,
                      'child': {'type': 'text', 'content': 'x'},
                    },
                  }
                : null));
        final at = tester.getCenter(find.byWidgetPredicate(
            (widget) => widget is GestureDetector).first);
        final finger = await tester.startGesture(at);
        await finger.moveBy(const Offset(0, 30));
        for (var i = 0; i < 20; i++) {
          await finger.moveBy(const Offset(0, 10));
          await tester.pump();
        }
        expect(opacity(tester), lessThan(.8));
        expect(count(), 0);
        await tester.pump(const Duration(seconds: 1));
        await finger.up();
        await tester.pumpAndSettle();
        expect(count(), 1);
        expect(opacity(tester), .5);
      }, variant: TargetPlatformVariant.only(platform));
    }
  }

  testWidgets('scrollAnimated takes a tap where it is drawn', (tester) async {
    await show(tester, {
      'type': 'singleChildScrollView',
      'child': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {
            'type': 'scrollAnimated',
            'bindings': [
              {
                'property': 'translateY',
                'fromOffset': 0,
                'toOffset': 100,
                'fromValue': 0,
                'toValue': 200,
              },
              {
                'property': 'opacity',
                'fromOffset': 0,
                'toOffset': 100,
                'fromValue': 1,
                'toValue': .5,
              },
            ],
            'child': {
              'type': 'button',
              'label': 'x',
              'onTap': {
                'type': 'state',
                'action': 'increment',
                'binding': 'count',
              },
            },
          },
          {'type': 'sizedBox', 'height': 2000},
        ],
      },
    });
    tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(100);
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.text('x')));
    await tester.pumpAndSettle();
    expect(count(), 1);
  });

  group('a scroll', () {
    Map<String, dynamic> page(Map<String, dynamic> animation,
            {bool inside = false}) {
      final head = {
        'type': 'box',
        'height': 200,
        'color': '#FF0000',
        'child': {'type': 'text', 'content': 'x'},
        'animation': {
          'driver': 'scroll',
          ...animation,
          'scrollRange': {'min': 0, 'max': 200},
          'properties': {
            'height': {'from': 200, 'to': 100},
            'opacity': {'from': 1, 'to': 0.5},
          },
        },
      };
      return {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          if (!inside) head,
          {
            'type': 'expanded',
            'child': {
              'type': 'singleChildScrollView',
              'id': 'main',
              'child': {
                'type': 'linear',
                'direction': 'vertical',
                'children': [
                  if (inside) head,
                  {'type': 'text', 'content': 'body'},
                  {'type': 'sizedBox', 'height': 3000},
                ],
              },
            },
          },
        ],
      };
    }

    for (final inside in [false, true]) {
      testWidgets(inside ? 'it is in' : 'named by its id', (tester) async {
        await show(tester,
            page({if (!inside) 'scrollTarget': 'main'}, inside: inside));
        expect(opacity(tester), 1);
        final position =
            tester.state<ScrollableState>(find.byType(Scrollable)).position;
        position.jumpTo(100);
        await tester.pump();
        await tester.pump();
        expect(opacity(tester), closeTo(.75, .001));
        position.jumpTo(1000);
        await tester.pumpAndSettle();
        expect(opacity(tester), .5);
        position.jumpTo(0);
        await tester.pumpAndSettle();
        expect(opacity(tester), 1);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('changes the height of what is above it', (tester) async {
      await show(tester, page({'scrollTarget': 'main'}));
      final top = tester.getTopLeft(find.byType(Scrollable)).dy;
      tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(200);
      await tester.pumpAndSettle();
      expect(top - tester.getTopLeft(find.byType(Scrollable)).dy, 100);
    });
  });
}
