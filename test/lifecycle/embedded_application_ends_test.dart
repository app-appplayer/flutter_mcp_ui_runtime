import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// An application ends the same way wherever it is shown: the hooks of its
/// pages first, then its own (06 §6.8.3).
void main() {
  Map<String, dynamic> tool(String name) => {'type': 'tool', 'tool': name};

  Map<String, dynamic> hooks(String name) => {
        'onUnmount': [tool('$name.1')],
        'onDestroy': [tool('$name.2')],
      };

  Future<(MCPUIRuntime, List<String>)> show(WidgetTester tester,
      {bool embedded = true, bool byUri = false, int slow = 300}) async {
    final calls = <String>[];
    Future<Map<String, dynamic>> call(
        String name, Map<String, dynamic> _) async {
      calls.add(name);
      await Future<void>.delayed(Duration(milliseconds: slow));
      return {'ok': true};
    }

    Map<String, dynamic> application(String name, Object page) => {
          'type': 'application',
          'title': name,
          'version': '1.5',
          'lifecycle': hooks('${name}app'),
          'initialRoute': '/',
          'routes': {'/': page},
        };
    const text = {'type': 'text', 'content': 'shown'};
    final page = {
      'type': 'page',
      'lifecycle': hooks('inpage'),
      'content': text,
    };
    final inner = application('in', byUri ? 'ui://first' : page);
    final runtime = MCPUIRuntime();
    await runtime.initialize(
        {
          ...application('out', 'a'),
          'state': {
            'initial': {'shown': true},
          },
        },
        pageLoader: (_) async => {
              'type': 'page',
              if (!embedded) 'lifecycle': hooks('outpage'),
              'content': embedded
                  ? {
                      'type': 'conditional',
                      'condition': '{{shown}}',
                      'then': {'type': 'view', 'source': inner},
                    }
                  : text,
            },
        useCache: false,
        validateSchema: false,
        onToolCall: call);
    runtime.registerDefinitionResolver((uri, _) async => page);
    await tester
        .pumpWidget(MaterialApp(home: runtime.buildUI(onToolCall: call)));
    await tester.pumpAndSettle();
    expect(find.text('shown'), findsOneWidget);
    return (runtime, calls);
  }

  Future<void> pass(WidgetTester tester, [int ms = 3000]) async {
    for (var i = 0; i < ms ~/ 100; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  const inside = ['inpage.1', 'inpage.2', 'inapp.1', 'inapp.2'];

  for (final byUri in [false, true]) {
    testWidgets('the view is removed (page by uri: $byUri)', (tester) async {
    final (runtime, calls) = await show(tester, byUri: byUri);
    runtime.stateManager.set('shown', false);
    await pass(tester);
    expect(calls, inside);
    final ending = runtime.destroy();
    await pass(tester);
    await ending;
  });

  testWidgets('the runtime is destroyed (page by uri: $byUri)', (tester) async {
    final (runtime, calls) = await show(tester, byUri: byUri);
    final ending = runtime.destroy();
    await pass(tester);
    await ending;
    expect(calls, [...inside, 'outapp.1', 'outapp.2']);
  });
  }

  testWidgets('its first page starts as a page does', (tester) async {
    final calls = <String>[];
    Future<Map<String, dynamic>> call(
        String name, Map<String, dynamic> _) async {
      calls.add(name);
      return {'ok': true};
    }

    Map<String, dynamic> starting(String name) => {
          'onInit': [tool('$name.init')],
          'onReady': [tool('$name.ready')],
        };
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'content': {
        'type': 'view',
        'source': {
          'type': 'application',
          'title': 'in',
          'version': '1.5',
          'lifecycle': starting('app'),
          'state': {
            'initial': {'a': 'app'},
          },
          'routes': {
            '/first': {
              'type': 'page',
              'lifecycle': starting('page'),
              'state': {
                'initial': {'a': 'page', 'b': 'own'},
              },
              'content': {'type': 'text', 'content': '{{a}} {{b}}'},
            },
          },
        },
      },
    }, validateSchema: false, onToolCall: call);
    await tester
        .pumpWidget(MaterialApp(home: runtime.buildUI(onToolCall: call)));
    await tester.pumpAndSettle();
    // The page's own state stands before the application's (01 §1.6.1).
    expect(find.text('page own'), findsOneWidget);
    expect(calls, ['app.init', 'app.ready', 'page.init', 'page.ready']);
    await tester.pumpWidget(const SizedBox());
    await pass(tester);
  });

  testWidgets('a page that never ends does not keep the application',
      (tester) async {
    final (runtime, calls) = await show(tester, slow: 60000);
    runtime.stateManager.set('shown', false);
    await pass(tester, 4500);
    expect(calls, ['inpage.1']);
    await pass(tester, 1000);
    expect(calls, ['inpage.1', 'inapp.1']);
    final ending = runtime.destroy();
    await pass(tester, 6000);
    await ending;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 200));
  });

  const outside = ['outpage.1', 'outpage.2', 'outapp.1', 'outapp.2'];

  for (final wait in [0, 100, 1000]) {
    testWidgets('the host takes the widget off and destroys $wait ms later',
        (tester) async {
      final (runtime, calls) = await show(tester, embedded: false);
      await tester.pumpWidget(const SizedBox());
      await pass(tester, wait);
      final ending = runtime.destroy();
      await pass(tester);
      await ending;
      expect(calls, outside);
    });
  }

  testWidgets('the host takes the widget off and keeps the runtime',
      (tester) async {
    final (runtime, calls) = await show(tester, embedded: false);
    await tester.pumpWidget(const SizedBox());
    await pass(tester);
    expect(calls, outside.take(3));
    final ending = runtime.destroy();
    await pass(tester);
    await ending;
    expect(calls, outside);
  });
}
