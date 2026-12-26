import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// A runtime is destroyed and the host takes its widget off meanwhile: the
/// hooks run as they do when the widget stays (06 §6.8), and what was under
/// way before them ends first (04 §4.15).
void main() {
  Map<String, dynamic> tool(String name, [Map<String, dynamic>? more]) =>
      {'type': 'tool', 'tool': name, ...?more};

  Map<String, dynamic> hooks(String name, {bool starts = false}) => {
        if (starts)
          'onReady': [
            tool('slow$name', {
              'onSuccess': tool('late$name'),
              'onError': tool('late$name'),
            })
          ],
        'onUnmount': [
          tool('save$name', {'onSuccess': tool('saved$name')})
        ],
        'onDestroy': [tool('destroyed$name')],
      };

  Future<(List<String>, int)> end(
    WidgetTester tester, {
    required Map<String, dynamic> Function(String uri) page,
    Map<String, dynamic>? lifecycle,
    String? tap,
    int? takenOff,
    int seconds = 2,
    String version = '1.5',
  }) async {
    final calls = <String>[];
    Future<Map<String, dynamic>> call(String name, Map<String, dynamic> _) async {
      calls.add(name);
      if (name.startsWith('slow')) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
      } else if (name.startsWith('save') && !name.startsWith('saved')) {
        await Future<void>.delayed(Duration(seconds: seconds));
      }
      return {'ok': true};
    }

    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'application',
      'title': 'a',
      'version': version,
      'initialRoute': '/',
      'routes': {'/': 'a', '/b': 'b'},
      if (lifecycle != null) 'lifecycle': lifecycle,
    },
        pageLoader: (uri) async => page(uri),
        useCache: false,
        validateSchema: false,
        onToolCall: call);
    await tester.pumpWidget(
        MaterialApp(home: runtime.buildUI(onToolCall: call)));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (tap != null) {
      await tester.tap(find.text(tap));
      await tester.pumpAndSettle();
    }
    expect(find.text('shown'), findsOneWidget);

    var isOver = false;
    final ending = runtime.destroy().then((_) => isOver = true);
    if (takenOff == 0) await tester.pumpWidget(const SizedBox());
    var ms = 0;
    while (!isOver && ms < 9000) {
      await tester.pump(const Duration(milliseconds: 100));
      ms += 100;
      if (ms == takenOff) await tester.pumpWidget(const SizedBox());
    }
    await ending;
    await tester.pumpWidget(const SizedBox());
    // An answer that arrives now changes nothing.
    await tester.pump(const Duration(seconds: 10));
    expect(tester.takeException(), isNull);
    return (calls, ms);
  }

  const shown = {'type': 'text', 'content': 'shown'};
  const go = {
    'type': 'button',
    'label': 'go',
    'onTap': {'type': 'navigation', 'action': 'push', 'route': '/b'},
  };
  Map<String, dynamic> view(Map<String, dynamic> source, [String? route]) => {
        'type': 'page',
        'content': {
          'type': 'view',
          'source': source,
          if (route != null) 'route': route,
        },
      };

  for (final version in ['1.4', '1.5']) {
    for (final off in [null, 0, 500]) {
      final when = '$version, ${off == null ? 'kept' : 'taken off at $off'}';

      testWidgets('a page: $when', (tester) async {
        final (calls, ms) = await end(tester,
            version: version,
            takenOff: off,
            page: (_) => {
                  'type': 'page',
                  'content': shown,
                  'lifecycle': hooks('P', starts: true),
                });
        expect(calls, ['slowP', 'saveP', 'savedP', 'destroyedP']);
        expect(ms, 2000);
      });

      testWidgets('the pages under it: $when', (tester) async {
        final (calls, _) = await end(tester,
            version: version,
            takenOff: off,
            tap: 'go',
            page: (uri) => {
                  'type': 'page',
                  'content': uri == 'a' ? go : shown,
                  'lifecycle': hooks(uri),
                });
        expect(calls, [
          'saveb', 'savea', //
          'savedb', 'destroyedb', 'saveda', 'destroyeda',
        ]);
      });

      testWidgets('an embedded definition: $when', (tester) async {
        final (calls, _) = await end(tester,
            version: version,
            takenOff: off,
            page: (_) => view({
                  'type': 'page',
                  'version': version,
                  'content': shown,
                  'lifecycle': hooks('V', starts: true),
                }));
        expect(calls, ['slowV', 'saveV', 'savedV', 'destroyedV']);
      });

      testWidgets('a page of an embedded application: $when', (tester) async {
        final (calls, _) = await end(tester,
            version: version,
            takenOff: off,
            page: (_) => view({
                  'type': 'application',
                  'title': 'b',
                  'version': version,
                  'initialRoute': '/',
                  'lifecycle': hooks('V'),
                  'routes': {
                    '/': {
                      'type': 'page',
                      'route': '/',
                      'content': shown,
                      'lifecycle': hooks('W', starts: true),
                    },
                  },
                }, '/'));
        for (final it in ['V', 'W']) {
          expect(calls.where((name) => name.endsWith(it)), [
            if (it == 'W') 'slowW',
            'save$it', 'saved$it', 'destroyed$it', //
          ]);
        }
        expect(calls, isNot(contains('lateW')));
      });

      testWidgets('the application last: $when', (tester) async {
        final (calls, _) = await end(tester,
            version: version,
            takenOff: off,
            lifecycle: hooks('A'),
            page: (_) => {
                  'type': 'page',
                  'content': shown,
                  'lifecycle': hooks('P'),
                });
        expect(calls, [
          'saveP', 'savedP', 'destroyedP', //
          'saveA', 'savedA', 'destroyedA',
        ]);
      });

      testWidgets('a hook that takes too long is cut: $when', (tester) async {
        final (calls, ms) = await end(tester,
            version: version,
            takenOff: off,
            seconds: 8,
            page: (_) => {
                  'type': 'page',
                  'content': shown,
                  'lifecycle': hooks('P'),
                });
        expect(calls, ['saveP']);
        expect(ms, 5000);
      });
    }
  }

  testWidgets('its channels stay until its hooks are done', (tester) async {
    final runtime = MCPUIRuntime();
    Future<Map<String, dynamic>> call(String name, Map<String, dynamic> _) async {
      if (name == 'saveP') await Future<void>.delayed(const Duration(seconds: 2));
      return {'ok': true};
    }

    await runtime.initialize({
      'type': 'application',
      'title': 'a',
      'version': '1.5',
      'initialRoute': '/',
      'routes': {'/': 'a'},
    },
        pageLoader: (_) async => {
              'type': 'page',
              'content': shown,
              'channels': {
                'line': {
                  'type': 'client.watchFile',
                  'path': '/a',
                  'autoStart': false,
                },
              },
              'lifecycle': hooks('P'),
            },
        useCache: false,
        validateSchema: false,
        onToolCall: call);
    await tester.pumpWidget(
        MaterialApp(home: runtime.buildUI(onToolCall: call)));
    await tester.pump();
    await tester.pump();
    final channels = runtime.engine.channelManager;
    expect(channels.channelIds, contains('line'));
    final ending = runtime.destroy();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(channels.channelIds, contains('line'));
    await tester.pump(const Duration(seconds: 2));
    await ending;
  });
}
