// The hooks of what leaves the tree, or is paused in it, act (01 §1.5.2,
// 06 §6.8.3): on every place a definition is mounted, for every version.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> set(String binding, Object? value) => {
      'type': 'state',
      'action': 'set',
      'binding': binding,
      'value': value,
    };

Map<String, dynamic> add(String value) => {
      'type': 'state',
      'action': 'append',
      'binding': 'log',
      'value': value,
    };

Map<String, dynamic> text(String value, [Map<String, dynamic>? lifecycle]) => {
      'type': 'text',
      'content': value,
      if (lifecycle != null) 'lifecycle': lifecycle,
    };

void main() {
  late MCPUIRuntime runtime;

  Future<void> open(WidgetTester tester, Map<String, dynamic> definition,
      {Map<String, Map<String, dynamic>> pages = const {}}) async {
    runtime = MCPUIRuntime();
    await tester.runAsync(() => runtime.initialize(definition,
        pageLoader: (uri) async => pages[uri]!, useCache: false));
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
  }

  Future<void> remove(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();
  }

  Object? state(String key) => runtime.stateManager.get<Object?>(key);

  for (final version in ['1.4', '1.5']) {
    group('in $version onUnmount writes state', () {
      Map<String, dynamic> page(Map<String, dynamic> content,
              [Map<String, dynamic>? lifecycle]) =>
          {
            'type': 'page',
            'version': version,
            'state': {
              'initial': {'gone': 'no', 'show': true, 'items': [1, 2]},
            },
            if (lifecycle != null) 'lifecycle': lifecycle,
            'content': content,
          };

      testWidgets('of a widget removed with its page', (tester) async {
        await open(tester, page(text('x', {'onUnmount': set('gone', 'yes')})));
        await remove(tester);
        expect(state('gone'), 'yes');
        expect(tester.takeException(), isNull);
      });

      testWidgets('of a widget a condition removes', (tester) async {
        await open(
            tester,
            page({
              'type': 'linear',
              'direction': 'vertical',
              'children': [
                text('gone={{gone}}'),
                {
                  'type': 'conditional',
                  'condition': '{{show}}',
                  'then': text('x', {'onUnmount': set('gone', 'yes')}),
                },
              ],
            }));
        runtime.stateManager.set('show', false);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        // What reads the value is drawn again.
        expect(find.text('gone=yes'), findsOneWidget);
      });

      testWidgets('of a page document', (tester) async {
        await open(tester, page(text('x'), {'onUnmount': set('gone', 'yes')}));
        await remove(tester);
        expect(state('gone'), 'yes');
      });

      testWidgets('of a routed page that is replaced', (tester) async {
        await open(tester, {
          'type': 'application',
          'title': 'A',
          'version': version,
          'initialRoute': '/a',
          'routes': {'/a': 'ui://a', '/b': 'ui://b'},
        }, pages: {
          'ui://a': page({
            'type': 'button',
            'label': 'go',
            'click': {'type': 'navigation', 'action': 'replace', 'route': '/b'},
          }, {
            // What the next page reads is the application's (03 §3.4).
            'onUnmount': set('app.gone', 'yes'),
          }),
          'ui://b': page(text('gone={{app.gone}}')),
        });
        await tester.tap(find.text('go'));
        await tester.pumpAndSettle();
        expect(find.text('gone=yes'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets('a definition is mounted again where it is shown again, and '
      'destroyed once', (tester) async {
    await open(tester, {
      'type': 'page',
      'version': '1.5',
      'state': {
        'initial': {'log': <Object?>[]},
      },
      'lifecycle': {
        for (final hook in ['onInit', 'onMount', 'onReady', 'onUnmount',
          'onDestroy'])
          hook: add(hook),
      },
      'content': text('x'),
    });
    expect(state('log'), ['onInit', 'onMount', 'onReady']);
    await remove(tester);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    expect((state('log')! as List).skip(3), ['onUnmount', 'onMount']);

    // Shown in another place in the same frame, it never left.
    await tester.pumpWidget(
        MaterialApp(home: Center(key: UniqueKey(), child: runtime.buildUI())));
    await tester.pumpAndSettle();
    expect((state('log')! as List).skip(5), isEmpty);

    // Destroyed while it is shown: unmounted first.
    await tester.runAsync(runtime.destroy);
    expect((state('log')! as List).skip(5), ['onUnmount', 'onDestroy']);
  });

  testWidgets('what leaves the tree is done before the runtime is destroyed',
      (tester) async {
    await open(tester, {
      'type': 'page',
      'version': '1.5',
      'state': {
        'initial': {'log': <Object?>[]},
      },
      'lifecycle': {'onUnmount': add('page'), 'onDestroy': add('destroyed')},
      'content': text('x', {
        'onUnmount': [add('widget 1'), add('widget 2')],
      }),
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(runtime.destroy);
    final log = state('log')! as List;
    expect(log, containsAllInOrder(['widget 1', 'widget 2', 'destroyed']));
    expect(log, containsAllInOrder(['page', 'destroyed']));
    expect(log, hasLength(4));
  });

  testWidgets('a page a tab leaves pauses and resumes with a write',
      (tester) async {
    Map<String, dynamic> page(String name) => {
          'type': 'page',
          'version': '1.5',
          'lifecycle': {
            'onPause': set('app.$name-paused', true),
            'onResume': set('app.$name-paused', false),
          },
          'content': text('$name {{seen}}', {
            'onPause': set('app.$name-inner', true),
          }),
        };
    await open(tester, {
      'type': 'application',
      'title': 'A',
      'version': '1.5',
      'initialRoute': '/a',
      'routes': {'/a': 'ui://a', '/b': 'ui://b'},
      'navigation': {
        'type': 'bottom',
        'items': [
          {'title': 'First', 'route': '/a'},
          {'title': 'Second', 'route': '/b'},
        ],
      },
    }, pages: {
      'ui://a': page('a'),
      'ui://b': page('b'),
    });
    await tester.tap(find.text('Second'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(state('a-paused'), isTrue);
    expect(state('a-inner'), isTrue);
    await tester.tap(find.text('First'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(state('a-paused'), isFalse);
  });

  group('runs under the declaration it was drawn under', () {
    // The host is told who asks: the page a request comes from.
    late List<String?> asked;
    setUp(() => asked = []);

    Map<String, dynamic> copy(String text) =>
        {'type': 'client.clipboard', 'action': 'write', 'content': text};

    Map<String, dynamic> page(String route, Map<String, dynamic> content) => {
          'type': 'page',
          'version': '1.5',
          'route': route,
          'permissions': {
            'system': {'clipboard': true},
          },
          'lifecycle': {'onUnmount': copy('page')},
          'content': content,
        };

    testWidgets('a routed page and a widget in it', (tester) async {
      await open(tester, {
        'type': 'application',
        'title': 'A',
        'version': '1.5',
        'initialRoute': '/a',
        'routes': {'/a': 'ui://a', '/b': 'ui://b'},
      }, pages: {
        'ui://a': page('/a', {
          'type': 'button',
          'label': 'go',
          'lifecycle': {'onUnmount': copy('widget')},
          'click': {'type': 'navigation', 'action': 'replace', 'route': '/b'},
        }),
        'ui://b': {
          'type': 'page',
          'version': '1.5',
          'route': '/b',
          'content': text('b'),
        },
      });
      runtime.engine.capabilities =
          RuntimeCapabilities(clipboard: _Clipboard(asked));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(asked, hasLength(2));
      expect(asked, everyElement('/a declared'));
    });

    testWidgets('a page of an embedded application', (tester) async {
      await open(tester, {
        'type': 'page',
        'version': '1.5',
        'content': {
          'type': 'view',
          'source': {
            'type': 'application',
            'title': 'E',
            'version': '1.5',
            'initialRoute': '/a',
            'routes': {
              '/a': page('/a', text('a')),
              '/c': page('/c', {
                'type': 'button',
                'label': 'go',
                'click': {
                  'type': 'navigation',
                  'action': 'replace',
                  'route': '/b',
                },
              }),
              '/b': {
                'type': 'page',
                'version': '1.5',
                'route': '/b',
                'content': text('b'),
              },
            },
          },
          'route': '/c',
        },
      });
      runtime.engine.capabilities =
          RuntimeCapabilities(clipboard: _Clipboard(asked));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('b'), findsOneWidget);
      expect(asked, ['/c declared']);
    });
  });

  for (final version in ['1.4', '1.5']) {
    group('in $version an application opened on an inner route', () {
      Future<List<String>> openInner(WidgetTester tester,
          {Completer<void>? initOf}) async {
        final calls = <String>[];
        Map<String, dynamic> hooks(String who, List<String> names) => {
              for (final name in names)
                name: {'type': 'tool', 'tool': '$who $name'},
            };
        const all = ['onInit', 'onReady', 'onPause', 'onResume'];
        runtime = MCPUIRuntime();
        await tester.runAsync(() => runtime.initialize({
              'type': 'application',
              'title': 'App',
              'version': version,
              'initialRoute': '/',
              'routes': {'/': 'ui://first', '/inner': 'ui://inner'},
            },
                launchRoute: '/inner',
                pageLoader: (uri) async => {
                      'type': 'page',
                      'version': version,
                      'lifecycle':
                          hooks(uri == 'ui://first' ? 'first' : 'inner', all),
                      'content': uri == 'ui://first'
                          ? {
                              'type': 'linear',
                              'direction': 'vertical',
                              'children': [
                                text(uri,
                                    hooks('widget', ['onPause', 'onResume'])),
                                {
                                  'type': 'view',
                                  'source': {
                                    'type': 'page',
                                    'version': version,
                                    'lifecycle': hooks('view', all),
                                    'content': text('embedded'),
                                  },
                                },
                              ],
                            }
                          : text(uri),
                    },
                useCache: false));
        await tester.pumpWidget(MaterialApp(
            home: runtime.buildUI(onToolCall: (String name, _) async {
          calls.add(name);
          if (name == 'first onInit') await initOf?.future;
          return <String, dynamic>{};
        })));
        await tester.pumpAndSettle();
        return calls;
      }

      Iterable<String> of(List<String> calls, String who) =>
          calls.where((c) => c.startsWith(who));

      testWidgets('pauses the page under it, and resumes it on the way back',
          (tester) async {
        final calls = await openInner(tester);
        expect(of(calls, 'first'), ['first onInit', 'first onReady', 'first onPause']);
        expect(of(calls, 'widget'), ['widget onPause']);
        expect(of(calls, 'view'), ['view onInit', 'view onReady', 'view onPause']);
        expect(of(calls, 'inner'), ['inner onInit', 'inner onReady']);

        calls.clear();
        runtime.navigatorKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(of(calls, 'first'), ['first onResume']);
        expect(of(calls, 'widget'), ['widget onResume']);
        expect(of(calls, 'view'), ['view onResume']);
        await remove(tester);
        await tester.runAsync(runtime.destroy);
      });

      testWidgets('the pause waits for onReady', (tester) async {
        final init = Completer<void>();
        final calls = await openInner(tester, initOf: init);
        expect(of(calls, 'first'), ['first onInit']);
        init.complete();
        await tester.pumpAndSettle();
        expect(of(calls, 'first'), ['first onInit', 'first onReady', 'first onPause']);
        await remove(tester);
        await tester.runAsync(runtime.destroy);
      });
    });
  }
}

class _Clipboard implements ClipboardPort {
  _Clipboard(this.asked);
  final List<String?> asked;

  @override
  Future<String?> read(HostRequest request) async => null;

  @override
  Future<void> write(HostRequest request, String text) async {
    final declared = request.scope.declaration == null ? '' : ' declared';
    asked.add('${request.scope.page}$declared');
  }
}
