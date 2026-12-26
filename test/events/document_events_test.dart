import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/platform/host_platform.dart';
import 'package:flutter_test/flutter_test.dart';

/// Events written in a document (14 §14.4 – §14.10), from the page to the
/// state they leave.
void main() {
  late MCPUIRuntime runtime;

  Map<String, dynamic> log(String text, [Map<String, dynamic>? more]) => {
        'type': 'state',
        'action': 'append',
        'binding': 'log',
        'value': text,
        ...?more,
      };

  Future<void> show(WidgetTester tester, Map<String, dynamic> content,
      {String version = '1.5',
      Map<String, dynamic> state = const {},
      Map<String, dynamic> page = const {},
      RuntimeCapabilities? capabilities}) async {
    runtime = MCPUIRuntime();
    if (capabilities != null) runtime.engine.capabilities = capabilities;
    await runtime.initialize({
      'type': 'page',
      'version': version,
      'state': {
        'initial': {'log': <dynamic>[], ...state}
      },
      'content': content,
      ...page,
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
  }

  List<Object?> logged() =>
      (runtime.stateManager.get<Object?>('log')! as List).cast<Object?>();

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text), warnIfMissed: false);
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> nested({Map<String, dynamic>? inner}) => {
        'type': 'box',
        'id': 'outer',
        'onTap': log('outer'),
        'child': {
          'type': 'box',
          'padding': 20,
          'child': {
            'type': 'button',
            'id': 'inner',
            'label': 'go',
            'onTap': inner ?? log('inner'),
          },
        },
      };

  group('a tap', () {
    testWidgets('runs the handlers around it from 1.5 on', (tester) async {
      await show(tester, nested());
      await tap(tester, 'go');
      expect(logged(), ['inner', 'outer']);
    });

    testWidgets('runs the innermost alone below 1.5', (tester) async {
      await show(tester, nested(), version: '1.4');
      await tap(tester, 'go');
      expect(logged(), ['inner']);
    });

    for (final value in ['stop', 'stopImmediate']) {
      testWidgets('$value ends it', (tester) async {
        await show(tester, nested(inner: log('inner', {'propagation': value})));
        await tap(tester, 'go');
        expect(logged(), ['inner']);
      });
    }

    testWidgets('a list of actions is one handler', (tester) async {
      await show(tester, {
        'type': 'box',
        'onTap': [log('a'), log('b')],
        'child': {
          'type': 'button',
          'label': 'go',
          'onTap': [log('c'), log('d')],
        },
      });
      await tap(tester, 'go');
      expect(logged().toSet(), {'a', 'b', 'c', 'd'});
      expect(logged().length, 4);
    });

    testWidgets('a disabled ancestor takes none', (tester) async {
      final content = nested();
      await show(tester, {
        'type': 'inkWell',
        'onLongPress': log('no'),
        'child': content,
      });
      await tap(tester, 'go');
      expect(logged(), ['inner', 'outer']);
    });

    testWidgets('capture comes first and can end it, in every version',
        (tester) async {
      await show(
          tester,
          {
            'type': 'box',
            'on': {
              'tap': {'phase': 'capture', 'action': log('capture')}
            },
            'child': nested(),
          },
          version: '1.4');
      await tap(tester, 'go');
      expect(logged(), ['capture', 'inner']);

      await show(tester, {
        'type': 'box',
        'on': {
          'tap': {
            'phase': 'capture',
            'propagation': 'stop',
            'action': log('capture')
          }
        },
        'child': nested(),
      });
      await tap(tester, 'go');
      expect(logged(), ['capture']);
    });

    testWidgets('stopImmediate leaves out the other handlers of the widget',
        (tester) async {
      Map<String, dynamic> two(String? propagation) => {
            'type': 'button',
            'label': 'go',
            'onTap': log('own', {'propagation': propagation}),
            'on': {'tap': log('on')},
          };
      await show(tester, two('stop'));
      await tap(tester, 'go');
      expect(logged(), ['own', 'on']);
      await show(tester, two('stopImmediate'));
      await tap(tester, 'go');
      expect(logged(), ['own']);
    });

    testWidgets('the event names the target, the current one and the phase',
        (tester) async {
      await show(tester, {
        'type': 'box',
        'id': 'outer',
        'onTap': {
          'type': 'state',
          'action': 'set',
          'binding': 'seen',
          'value': '{{event}}',
        },
        'child': {
          'type': 'button',
          'id': 'inner',
          'data-kind': 'primary',
          'label': 'go',
          'onTap': log('{{event.phase}} {{event.type}}'),
        },
      });
      await tap(tester, 'go');
      expect(logged(), ['target tap']);
      final seen = runtime.stateManager.get<Object?>('seen')! as Map;
      expect(seen['type'], 'tap');
      expect(seen['phase'], 'bubble');
      expect(seen['target'],
          {'type': 'button', 'id': 'inner', 'data-kind': 'primary'});
      expect(seen['currentTarget'], {'type': 'box', 'id': 'outer'});
      expect(seen['timestamp'], isA<int>());
    });
  });

  testWidgets('a tap in a dialog stays in it', (tester) async {
    await show(tester, {
      'type': 'box',
      'onTap': log('page'),
      'child': {
        'type': 'button',
        'label': 'open',
        'onTap': {
          'type': 'dialog',
          'dialog': {
            'type': 'customDialog',
            'content': {
              'type': 'button',
              'label': 'inside',
              'onTap': log('inside'),
            },
          },
        },
      },
    });
    await tap(tester, 'open');
    expect(logged(), ['page']);
    await tap(tester, 'inside');
    expect(logged(), ['page', 'inside']);
  });

  testWidgets('both sides of a conditional take a list', (tester) async {
    await show(tester, {
      'type': 'button',
      'label': 'go',
      'onTap': {
        'type': 'conditional',
        'condition': '{{log.length > 0}}',
        'then': [log('c'), log('d')],
        'else': [log('a'), log('b')],
      },
    });
    await tap(tester, 'go');
    await tap(tester, 'go');
    expect(logged(), ['a', 'b', 'c', 'd']);
  });

  testWidgets('a change is of the widget it is written on', (tester) async {
    await show(tester, {
      'type': 'pageView',
      'height': 200,
      'onChange': log('page'),
      'children': [
        {
          'type': 'checkbox',
          'label': 'pick',
          'value': false,
          'onChange': log('box {{event.data}}'),
        }
      ],
    });
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(logged(), ['box true']);
  });

  group('delegation', () {
    const rows = {
      'rows': [
        {'id': 'r1', 'name': 'One'},
        {'id': 'r2', 'name': 'Two'},
      ]
    };

    for (final version in ['1.4', '1.5']) {
      testWidgets('a list answers for its items ($version)', (tester) async {
        await show(
            tester,
            {
              'type': 'list',
              'items': '{{rows}}',
              'delegate': true,
              'onTap': log('{{event.target.id}}'),
              'itemTemplate': {
                'type': 'listItem',
                'id': '{{item.id}}',
                'title': '{{item.name}}',
              },
            },
            version: version,
            state: rows);
        await tap(tester, 'Two');
        // The title is drawn by the item, so the item is the target.
        expect(logged(), ['r2']);
        await tester.tapAt(const Offset(400, 580));
        await tester.pumpAndSettle();
        expect(logged(), ['r2']);
      });
    }

    testWidgets('an item with its own handler reports as well',
        (tester) async {
      await show(tester, {
        'type': 'linear',
        'direction': 'vertical',
        'delegate': true,
        'onTap': log('parent of {{event.target.id}}'),
        'children': [
          {
            'type': 'button',
            'id': 'b',
            'label': 'go',
            'onTap': log('own'),
          },
        ],
      }, version: '1.4');
      await tap(tester, 'go');
      expect(logged(), ['own', 'parent of b']);
    });

    testWidgets('a selector picks the descendants', (tester) async {
      await show(tester, {
        'type': 'linear',
        'direction': 'vertical',
        'onTap': {
          'delegate': 'box[data-action], #named',
          'action': log('{{event.target.type}}'),
        },
        'children': [
          {
            'type': 'box',
            'data-action': 'remove',
            'child': {'type': 'text', 'text': 'inside'},
          },
          {
            'type': 'box',
            'child': {'type': 'text', 'text': 'plain'},
          },
          {'type': 'text', 'id': 'named', 'text': 'by id'},
        ],
      });
      await tap(tester, 'plain');
      expect(logged(), <Object?>[]);
      await tap(tester, 'inside');
      await tap(tester, 'by id');
      expect(logged(), ['text', 'text']);
    });

    testWidgets('its items are reachable without a pointer', (tester) async {
      final handle = tester.ensureSemantics();
      await show(
          tester,
          {
            'type': 'list',
            'items': '{{rows}}',
            'delegate': true,
            'onTap': log('{{event.target.id}}'),
            'itemTemplate': {
              'type': 'text',
              'id': '{{item.id}}',
              'text': '{{item.name}}',
            },
          },
          state: rows);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(logged(), ['r2']);
      expect(tester.getSemantics(find.text('One')),
          isSemantics(label: 'One', hasTapAction: true));
      handle.dispose();
    });
  });

  group('custom events', () {
    Map<String, dynamic> emit(String name, {bool? bubble, Object? data}) => {
          'type': 'button',
          'label': 'go',
          'onTap': {
            'type': 'event',
            'action': 'emit',
            'event': name,
            'data': data ?? {'n': '{{n}}'},
            if (bubble != null) 'bubble': bubble,
          },
        };

    testWidgets('reach the ancestors that listen', (tester) async {
      await show(
          tester,
          {
            'type': 'box',
            'on': {'picked': log('far {{event.data.n}}')},
            'child': {
              'type': 'box',
              'on': {'picked': log('near {{event.data.n}}')},
              'child': emit('picked', bubble: true),
            },
          },
          version: '1.4',
          state: {'n': 7});
      await tap(tester, 'go');
      expect(logged(), ['near 7', 'far 7']);
      expect(runtime.stateManager.get<Object?>('_events.picked.data'),
          {'n': 7});
    });

    testWidgets('stay on the widget without bubble', (tester) async {
      await show(tester, {
        'type': 'box',
        'on': {'picked': log('around')},
        'child': {
          ...emit('picked'),
          'on': {'picked': log('own')},
        },
      });
      await tap(tester, 'go');
      expect(logged(), ['own']);
    });

    testWidgets('`name` is read, and `when` filters', (tester) async {
      await show(tester, {
        'type': 'box',
        'on': {
          'picked': {
            'when': "{{event.data.kind === 'a'}}",
            'action': log('a'),
          }
        },
        'child': {
          'type': 'linear',
          'direction': 'vertical',
          'children': [
            for (final kind in ['a', 'b'])
              {
                'type': 'button',
                'label': kind,
                'onTap': {
                  'type': 'event',
                  'name': 'picked',
                  'data': {'kind': kind},
                  'bubble': true,
                },
              },
          ],
        },
      });
      await tap(tester, 'b');
      expect(logged(), <Object?>[]);
      await tap(tester, 'a');
      expect(logged(), ['a']);
    });

    testWidgets('go to the bus when no ancestor listens', (tester) async {
      await show(tester, {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          emit('picked', bubble: true, data: 3),
          {
            'type': 'text',
            'text': 'beside',
            'on': {'picked': log('beside {{event.data}}')},
          },
        ],
      });
      await tap(tester, 'go');
      expect(logged(), ['beside 3']);
    });

    testWidgets('a page listens for what is in it', (tester) async {
      await show(tester, emit('picked', bubble: true, data: 3), page: {
        'on': {'picked': log('page {{event.data}}')}
      });
      await tap(tester, 'go');
      expect(logged(), ['page 3']);
    });
  });

  testWidgets('the window turns', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    await show(tester, {'type': 'text', 'text': 'now {{runtime.orientation}}'},
        page: {'onOrientationChange': log('{{runtime.orientation}}')});
    expect(find.text('now portrait'), findsOneWidget);
    expect(logged(), <Object?>[]);
    tester.view.physicalSize = const Size(800, 400);
    await tester.pumpAndSettle();
    expect(find.text('now landscape'), findsOneWidget);
    expect(logged(), ['landscape']);
  });

  testWidgets('the platform is named from 1.5 on', (tester) async {
    const content = {
      'type': 'linear',
      'direction': 'vertical',
      'children': [
        {'type': 'text', 'text': '{{runtime.platform}}'},
        {
          'type': 'mediaQuery',
          'condition': {'platform': 'apple'},
          'then': {'type': 'text', 'text': 'apple'},
          'else': {'type': 'text', 'text': 'other'},
        },
        {
          'type': 'mediaQuery',
          'condition': {'platform': 'linux'},
          'then': {'type': 'text', 'text': 'linux'},
          'else': {'type': 'text', 'text': 'not linux'},
        },
      ],
    };
    HostPlatform.override(name: 'macos');
    addTearDown(HostPlatform.override);
    await show(tester, content);
    expect(find.text('macos'), findsOneWidget);
    expect(find.text('apple'), findsOneWidget);
    expect(find.text('not linux'), findsOneWidget);
    await show(tester, content, version: '1.4');
    expect(find.text('desktop'), findsOneWidget);
  });

  testWidgets('a page holds the screen while it is shown', (tester) async {
    final lock = _Lock();
    runtime = MCPUIRuntime();
    runtime.engine.capabilities = RuntimeCapabilities(orientationLock: lock);
    Map<String, dynamic> page(String label, Map<String, dynamic> onTap,
            [String? hold]) =>
        {
          'type': 'page',
          if (hold != null) 'lockOrientation': hold,
          'content': {'type': 'button', 'label': label, 'onTap': onTap},
        };
    await runtime.initialize({
      'type': 'application',
      'title': 'a',
      'version': '1.5',
      'initialRoute': '/',
      'routes': {'/': 'ui://home', '/wide': 'ui://wide'},
    }, pageLoader: (uri) async => uri == 'ui://home'
        ? page('open',
            {'type': 'navigation', 'action': 'push', 'route': '/wide'})
        : page('back', {'type': 'navigation', 'action': 'pop'}, 'landscape'));
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    expect(lock.asked, <String>[]);
    await tap(tester, 'open');
    expect(lock.asked, ['landscape']);
    await tap(tester, 'back');
    expect(lock.asked, ['landscape', 'any']);
    await tap(tester, 'open');
    // Off the screen with the runtime still running.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(lock.asked, ['landscape', 'any', 'landscape', 'any']);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await runtime.destroy();
  });
}

class _Lock implements OrientationLockPort {
  final List<String> asked = [];

  @override
  Future<void> lock(String orientation) async => asked.add(orientation);
}
