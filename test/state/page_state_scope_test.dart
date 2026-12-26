import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// A page of an application has its own state from 1.5 on (01 §1.6.1,
/// §1.7.5.1; 03 §3.4, §3.8 – §3.10).
void main() {
  Map<String, dynamic> set(String binding, Object? value) =>
      {'type': 'state', 'action': 'set', 'binding': binding, 'value': value};

  Map<String, dynamic> button(String label, Object click) =>
      {'type': 'button', 'label': label, 'click': click};

  Map<String, dynamic> go(String action, [String? route]) => {
        'type': 'navigation',
        'action': action,
        if (route != null) 'route': route,
      };

  Map<String, dynamic> page(String name, {String? version}) => {
        'type': 'page',
        if (version != null) 'version': version,
        'state': {
          'initial': {'k': '${name}0', 'shared': 'page-$name'},
          'computed': {'twice': '{{k + k}}'},
          'watchers': [
            {
              'watch': 'k',
              'actions': [
                {'type': 'tool', 'tool': 'watched-$name'},
              ],
            },
          ],
        },
        'content': {
          'type': 'linear',
          'direction': 'vertical',
          'children': [
            {
              'type': 'text',
              'content': '$name k={{k}} page={{page.k}} app={{app.k}} '
                  'shared={{shared}} top={{top}} twice={{twice}} '
                  'total={{total}} got={{got}} fresh={{fresh}}',
            },
            button('$name set', set('k', '${name}X')),
            button('$name top', set('top', 'by-$name')),
            button('$name fresh', set('fresh', 'by-$name')),
            button('$name app', set('app.k', 'app-by-$name')),
            button('$name own', set('page.top', 'own-$name')),
            button('$name tool', {'type': 'tool', 'tool': 'give'}),
            button('$name push', go('push', '/b')),
            button('$name pop', go('pop')),
          ],
        },
      };

  Future<(MCPUIRuntime, List<String>)> open(WidgetTester tester,
      {required String version,
      String? pageVersion,
      Map<String, dynamic>? restore}) async {
    final calls = <String>[];
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'application',
      'title': 't',
      'version': version,
      'initialRoute': '/a',
      'state': {
        'initial': {'top': 'app0', 'n': 2},
        'computed': {'total': '{{n * 10}}'},
      },
      'routes': {
        '/a': page('A', version: pageVersion),
        '/b': page('B', version: pageVersion),
      },
    },
        validateSchema: false,
        pageLoader: (uri) async => <String, dynamic>{},
        onToolCall: (name, _) async {
          calls.add(name);
          return name == 'give' ? {'got': 'answer'} : {'ok': true};
        });
    if (restore != null) runtime.restoreState(restore);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    return (runtime, calls);
  }

  String shown(WidgetTester tester, String name) => tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data ?? '')
      .lastWhere((data) => data.startsWith('$name k='));

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  testWidgets('1.5: each page has its own state', (tester) async {
    final (runtime, calls) = await open(tester, version: '1.5');
    expect(
        shown(tester, 'A'),
        'A k=A0 page=A0 app= shared=page-A top=app0 twice=A0A0 '
        'total=20 got= fresh=');

    await tap(tester, 'A push');
    expect(shown(tester, 'B'), startsWith('B k=B0 page=B0 app= shared=page-B'));

    // A write goes to the scope that holds the name, else to the page.
    await tap(tester, 'B set');
    await tap(tester, 'B top');
    await tap(tester, 'B fresh');
    await tap(tester, 'B tool');
    expect(
        shown(tester, 'B'),
        'B k=BX page=BX app= shared=page-B top=by-B twice=BXBX '
        'total=20 got=answer fresh=by-B');
    expect(runtime.stateManager.get<dynamic>('top'), 'by-B');
    expect(runtime.stateManager.get<dynamic>('k'), isNull);
    expect(runtime.stateManager.get<dynamic>('got'), isNull);
    expect(runtime.stateManager.get<dynamic>('fresh'), isNull);
    expect(calls, contains('watched-B'));
    expect(calls, isNot(contains('watched-A')));

    // `app.` and `page.` name their scope whatever the other holds.
    await tap(tester, 'B app');
    await tap(tester, 'B own');
    expect(shown(tester, 'B'),
        startsWith('B k=BX page=BX app=app-by-B shared=page-B top=own-B'));
    expect(runtime.stateManager.get<dynamic>('top'), 'by-B');

    // The page under it kept its own, and reads what the application holds.
    await tap(tester, 'B pop');
    expect(
        shown(tester, 'A'),
        'A k=A0 page=A0 app=app-by-B shared=page-A top=by-B twice=A0A0 '
        'total=20 got= fresh=');

    // Application state reaches every page that does not hold the name.
    runtime.stateManager.set('n', 7);
    await tester.pumpAndSettle();
    expect(shown(tester, 'A'), contains('total=70'));

    // A page opened again has what it held.
    await tap(tester, 'A push');
    expect(
        shown(tester, 'B'),
        'B k=BX page=BX app=app-by-B shared=page-B top=own-B twice=BXBX '
        'total=70 got=answer fresh=by-B');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  // A host leaves an application without ending it: the view is gone and
  // the runtime runs on. Shown again, the page has what it held.
  for (final version in ['1.5', '1.4']) {
    testWidgets(
        '$version: a page keeps its state while the host has the view away',
        (tester) async {
      final (runtime, _) = await open(tester, version: version);
      await tap(tester, 'A set');
      await tap(tester, 'A fresh');
      expect(shown(tester, 'A'), startsWith('A k=AX page=AX'));

      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      await tester.pumpAndSettle();

      expect(shown(tester, 'A'), startsWith('A k=AX page=AX'));
      expect(shown(tester, 'A'), contains('twice=AXAX'));
      expect(shown(tester, 'A'), endsWith('fresh=by-A'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('1.5: a view back before the page hooks are done has the state',
      (tester) async {
    final (runtime, _) = await open(tester, version: '1.5');
    await tap(tester, 'A set');

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();

    expect(shown(tester, 'A'), startsWith('A k=AX page=AX'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('1.5: a page gone back from has its state when opened again',
      (tester) async {
    final (runtime, _) = await open(tester, version: '1.5');
    await tap(tester, 'A push');
    await tap(tester, 'B set');
    expect(shown(tester, 'B'), startsWith('B k=BX'));

    // The view goes while B is on top, and comes back: the application
    // opens on its first page again.
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    await tap(tester, 'A push');
    expect(shown(tester, 'B'), startsWith('B k=BX'));

    // Gone back from and opened again.
    await tap(tester, 'B pop');
    await tap(tester, 'A push');
    expect(shown(tester, 'B'), startsWith('B k=BX'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('1.5: a runtime that ended keeps nothing', (tester) async {
    final (runtime, _) = await open(tester, version: '1.5');
    await tap(tester, 'A set');
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(seconds: 1));
    expect(runtime.engine.keepsPageState('/a'), isTrue);
    await runtime.destroy();
    await tester.pump(const Duration(seconds: 1));
    expect(runtime.engine.keepsPageState('/a'), isFalse);
  });


  for (final (label, version, pageVersion) in [
    ('1.4', '1.4', null),
    ('a 1.4 page of a 1.5 application', '1.5', '1.4'),
  ]) {
    testWidgets('$label: the pages share the application\'s state',
        (tester) async {
      final (runtime, calls) =
          await open(tester, version: version, pageVersion: pageVersion);
      expect(shown(tester, 'A'),
          startsWith('A k=A0 page=A0 app=A0 shared=page-A top=app0 twice=A0A0'));
      await tap(tester, 'A push');
      // The first page's values stay; `state.initial` fills what is empty.
      expect(shown(tester, 'B'), startsWith('B k=A0 page=A0 app=A0 shared=page-A'));
      await tap(tester, 'B set');
      await tap(tester, 'B tool');
      expect(runtime.stateManager.get<dynamic>('k'), 'BX');
      expect(runtime.stateManager.get<dynamic>('got'), 'answer');
      expect(calls, containsAll(['watched-A', 'watched-B']));
      await tap(tester, 'B pop');
      expect(shown(tester, 'A'), contains('k=BX'));
      expect(shown(tester, 'A'), contains('got=answer'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('1.5: a subscription writes where it was made', (tester) async {
    final runtime = MCPUIRuntime();
    Map<String, dynamic> subscribe(String uri, String binding) => {
          'type': 'resource',
          'action': 'subscribe',
          'uri': uri,
          'binding': binding,
        };
    await runtime.initialize({
      'type': 'application',
      'title': 't',
      'version': '1.5',
      'initialRoute': '/a',
      'routes': {
        '/a': {
          'type': 'page',
          'content': {
            'type': 'linear',
            'direction': 'vertical',
            'children': [
              {'type': 'text', 'content': 'A live={{live}} kept={{kept}}'},
              button('go', go('push', '/b')),
            ],
          },
        },
        '/b': {
          'type': 'page',
          'lifecycle': {
            'onInit': [
              subscribe('data://live', 'live'),
              subscribe('data://kept', 'app.kept'),
            ],
          },
          'content': {
            'type': 'linear',
            'direction': 'vertical',
            'children': [
              {'type': 'text', 'content': 'B live={{live}} kept={{kept}}'},
              button('back', go('pop')),
            ],
          },
        },
      },
    }, validateSchema: false, pageLoader: (uri) async => <String, dynamic>{});
    await tester.pumpWidget(MaterialApp(
        home: runtime.buildUI(onResourceSubscribe: (uri, binding) async {})));
    await tester.pumpAndSettle();
    await tap(tester, 'go');

    Future<void> arrives(String uri, Object value) async {
      await runtime.handleNotification({
        'method': 'notifications/resources/updated',
        'params': {'uri': uri},
      },
          resourceReader: (String _) async => jsonEncode(value));
      await tester.pumpAndSettle();
    }

    await arrives('data://live', 1);
    await arrives('data://kept', 2);
    List<String> texts() => tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data ?? '')
        .where((data) => data.contains('live='))
        .toList();
    expect(texts(), contains('B live=1 kept=2'));
    expect(runtime.stateManager.get<dynamic>('live'), isNull);
    expect(runtime.stateManager.get<dynamic>('kept'), 2);

    // The page is gone: what it bound to its own state is written nowhere,
    // what it bound to the application still arrives.
    await tap(tester, 'back');
    await arrives('data://live', 3);
    await arrives('data://kept', 4);
    expect(texts(), ['A live= kept=4']);
    expect(runtime.stateManager.get<dynamic>('live'), isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  for (final version in ['1.5', '1.4']) {
    testWidgets('$version: the pages of an application shown in a view',
        (tester) async {
      final calls = <String>[];
      Future<dynamic> call(String name, Map<String, dynamic> _) async {
        calls.add(name);
        return name == 'give' ? {'got': 'answer'} : {'ok': true};
      }

      final runtime = MCPUIRuntime();
      await runtime.initialize({
        'type': 'page',
        'version': '1.5',
        'content': {
          'type': 'view',
          'source': {
            'type': 'application',
            'title': 'in',
            'version': version,
            'initialRoute': '/a',
            'state': {
              'initial': {'top': 'app0', 'n': 2},
              'computed': {'total': '{{n * 10}}'},
            },
            'routes': {'/a': page('A'), '/b': page('B')},
          },
        },
      }, validateSchema: false, onToolCall: call);
      await tester
          .pumpWidget(MaterialApp(home: runtime.buildUI(onToolCall: call)));
      await tester.pumpAndSettle();
      final isolated = version == '1.5';
      expect(
          shown(tester, 'A'),
          isolated
              ? 'A k=A0 page=A0 app= shared=page-A top=app0 twice=A0A0 '
                  'total=20 got= fresh='
              : 'A k=A0 page=A0 app=A0 shared=page-A top=app0 twice=A0A0 '
                  'total=20 got= fresh=');
      await tap(tester, 'A push');
      expect(shown(tester, 'B'),
          startsWith(isolated ? 'B k=B0 page=B0 app= ' : 'B k=A0 page=A0 '));
      await tap(tester, 'B set');
      await tap(tester, 'B top');
      await tap(tester, 'B tool');
      expect(shown(tester, 'B'), contains('k=BX'));
      expect(shown(tester, 'B'), contains('twice=BXBX'));
      expect(shown(tester, 'B'), contains('top=by-B'));
      expect(shown(tester, 'B'), contains('got=answer'));
      expect(calls, contains('watched-B'));
      await tap(tester, 'B pop');
      expect(
          shown(tester, 'A'),
          isolated
              ? 'A k=A0 page=A0 app= shared=page-A top=by-B twice=A0A0 '
                  'total=20 got= fresh='
              : 'A k=BX page=BX app=BX shared=page-A top=by-B twice=BXBX '
                  'total=20 got=answer fresh=');
      if (isolated) {
        await tap(tester, 'A push');
        // Opened again, the page has what it held.
        expect(shown(tester, 'B'), startsWith('B k=BX page=BX app= '));
      }
      // Nothing of the embedded application reaches its embedder's state.
      expect(runtime.stateManager.get<dynamic>('top'), isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('1.5: the pages of a tab shell keep their state with the view away',
      (tester) async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'application',
      'title': 't',
      'version': '1.5',
      'initialRoute': '/a',
      'routes': {'/a': page('A'), '/b': page('B')},
      'navigation': {
        'type': 'bottom',
        'items': [
          {'title': 'First', 'route': '/a'},
          {'title': 'Second', 'route': '/b'},
        ],
      },
    },
        validateSchema: false,
        pageLoader: (uri) async => <String, dynamic>{},
        onToolCall: (name, _) async => {'ok': true});
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    await tap(tester, 'A set');
    await tap(tester, 'Second');
    await tap(tester, 'B set');

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();

    await tap(tester, 'Second');
    expect(shown(tester, 'B'), startsWith('B k=BX '));
    await tap(tester, 'First');
    expect(shown(tester, 'A'), startsWith('A k=AX '));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  // What a definition shown in a `view` holds lasts as long as the
  // application that shows it.
  for (final version in ['1.5', '1.4']) {
    testWidgets(
        '$version: an application in a view keeps its state with the view away',
        (tester) async {
      Future<dynamic> call(String name, Map<String, dynamic> _) async =>
          {'ok': true};
      final runtime = MCPUIRuntime();
      await runtime.initialize({
        'type': 'page',
        'version': '1.5',
        'content': {
          'type': 'view',
          'source': {
            'type': 'application',
            'title': 'in',
            'version': version,
            'initialRoute': '/a',
            'state': {
              'initial': {'top': 'app0', 'n': 2},
            },
            'routes': {'/a': page('A'), '/b': page('B')},
          },
        },
      }, validateSchema: false, onToolCall: call);
      await tester
          .pumpWidget(MaterialApp(home: runtime.buildUI(onToolCall: call)));
      await tester.pumpAndSettle();
      await tap(tester, 'A set');
      await tap(tester, 'A top');
      await tap(tester, 'A push');
      await tap(tester, 'B set');
      await tap(tester, 'B pop');
      expect(shown(tester, 'A'), contains('k=${version == '1.5' ? 'AX' : 'BX'}'));

      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(seconds: 1));
      await tester
          .pumpWidget(MaterialApp(home: runtime.buildUI(onToolCall: call)));
      await tester.pumpAndSettle();

      expect(shown(tester, 'A'), contains('k=${version == '1.5' ? 'AX' : 'BX'}'));
      expect(shown(tester, 'A'), contains('top=by-A'));
      await tap(tester, 'A push');
      expect(shown(tester, 'B'), contains('k=BX'));
      expect(tester.takeException(), isNull);

      // A runtime that ended keeps nothing of it.
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(seconds: 1));
      await runtime.destroy();
      await tester.pump(const Duration(seconds: 1));
      expect(runtime.snapshotState()['views'], isEmpty);
    });
  }

  // `app.<name>` is redrawn when the application's value changes, also where
  // the page holds the same name.
  testWidgets('1.5: a write to app.<name> a page also holds is shown at once',
      (tester) async {
    Future<dynamic> call(String name, Map<String, dynamic> _) async =>
        {'ok': true};
    final application = {
      'type': 'application',
      'title': 'in',
      'version': '1.5',
      'initialRoute': '/a',
      'state': {
        'initial': {'k': 'app0'},
      },
      'routes': {'/a': page('A')},
    };
    for (final definition in [
      application,
      {
        'type': 'page',
        'version': '1.5',
        'content': {'type': 'view', 'source': application},
      },
    ]) {
      final runtime = MCPUIRuntime();
      await runtime.initialize(definition,
          validateSchema: false,
          pageLoader: (uri) async => <String, dynamic>{},
          onToolCall: call);
      await tester
          .pumpWidget(MaterialApp(home: runtime.buildUI(onToolCall: call)));
      await tester.pumpAndSettle();
      expect(shown(tester, 'A'), startsWith('A k=A0 page=A0 app=app0 '));
      await tap(tester, 'A app');
      expect(shown(tester, 'A'), startsWith('A k=A0 page=A0 app=app-by-A '));
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(seconds: 1));
      await runtime.destroy();
      await tester.pump(const Duration(seconds: 1));
    }
  });

  testWidgets('1.5: a host carries what an application holds to another runtime',
      (tester) async {
    final (first, _) = await open(tester, version: '1.5');
    await tap(tester, 'A set');
    await tap(tester, 'A top');
    await tap(tester, 'A push');
    await tap(tester, 'B set');

    // Read with both pages mounted, B on the screen.
    final held = jsonDecode(jsonEncode(first.snapshotState()))
        as Map<String, dynamic>;
    expect((held['app'] as Map)['top'], 'by-A');
    expect(((held['pages'] as Map)['/a'] as Map)['k'], 'AX');
    expect(((held['pages'] as Map)['/b'] as Map)['k'], 'BX');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await first.destroy();
    await tester.pump(const Duration(seconds: 1));

    final (second, _) = await open(tester, version: '1.5', restore: held);
    expect(shown(tester, 'A'), startsWith('A k=AX page=AX'));
    expect(shown(tester, 'A'), contains('top=by-A'));
    await tap(tester, 'A push');
    expect(shown(tester, 'B'), startsWith('B k=BX'));
    expect(second.stateManager.get<dynamic>('k'), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('1.5: a page hidden on a tab keeps its state', (tester) async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'application',
      'title': 't',
      'version': '1.5',
      'initialRoute': '/a',
      'routes': {'/a': page('A'), '/b': page('B')},
      'navigation': {
        'type': 'bottom',
        'items': [
          {'title': 'First', 'route': '/a'},
          {'title': 'Second', 'route': '/b'},
        ],
      },
    },
        validateSchema: false,
        pageLoader: (uri) async => <String, dynamic>{},
        onToolCall: (name, _) async => {'ok': true});
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    await tap(tester, 'A set');
    expect(shown(tester, 'A'), startsWith('A k=AX '));
    await tap(tester, 'Second');
    await tap(tester, 'B set');
    await tap(tester, 'First');
    expect(shown(tester, 'A'), startsWith('A k=AX '));
    await tap(tester, 'Second');
    expect(shown(tester, 'B'), startsWith('B k=BX '));
    expect(runtime.stateManager.get<dynamic>('k'), isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  for (final version in ['1.5', '1.4']) {
    testWidgets('$version: what the host reads is written where it was asked',
        (tester) async {
      final runtime = MCPUIRuntime();
      Map<String, dynamic> resource(String action, String uri, String to) =>
          {'type': 'resource', 'action': action, 'uri': uri, 'binding': to};
      await runtime.initialize({
        'type': 'application',
        'title': 't',
        'version': version,
        'initialRoute': '/a',
        'routes': {
          '/a': {
            'type': 'page',
            'state': {
              'initial': {'one': '-', 'many': <Object?>[], 'live': '-'},
            },
            'lifecycle': {
              'onInit': [resource('subscribe', 'data://live', 'live')],
            },
            'content': {
              'type': 'linear',
              'direction': 'vertical',
              'children': [
                {'type': 'text', 'content': 'r {{one}} {{many[0].name}} {{live}}'},
                button('read', resource('read', 'data://one', 'one')),
                button('list', resource('list', 'data://many/*', 'many')),
              ],
            },
          },
        },
      }, validateSchema: false, pageLoader: (uri) async => <String, dynamic>{});
      await tester.pumpWidget(MaterialApp(
          home: runtime.buildUI(
        // A host registers the subscription itself, as hosts do.
        onResourceSubscribe: (uri, binding) async {
          runtime.registerResourceSubscription(uri, binding);
          runtime.writeResource(uri, binding, 'L0');
        },
        onResourceRead: (uri, binding) async =>
            runtime.writeResource(uri, binding, 'R'),
        onResourceList: (uri, binding) async =>
            runtime.writeResource(uri, binding, [
          {'uri': 'data://many/a', 'name': 'a'},
          {'uri': 'data://other', 'name': 'o'},
          {'uri': 'data://many/a/deep', 'name': 'deep'},
        ]),
      )));
      await tester.pumpAndSettle();
      expect(find.text('r -  L0'), findsOneWidget);
      await tap(tester, 'read');
      await tap(tester, 'list');
      await runtime.handleNotification({
        'method': 'notifications/resources/updated',
        'params': {'uri': 'data://live'},
      }, resourceReader: (String _) async => '"L1"');
      await tester.pumpAndSettle();
      expect(find.text('r R a L1'), findsOneWidget);
      expect(runtime.stateManager.get<dynamic>('one'),
          version == '1.5' ? isNull : 'R');
      expect(runtime.stateManager.get<dynamic>('many'),
          version == '1.5'
              ? isNull
              : [
                  {'uri': 'data://many/a', 'name': 'a'},
                  {'uri': 'data://other', 'name': 'o'},
                  {'uri': 'data://many/a/deep', 'name': 'deep'},
                ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
