import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// A page of an application is never drawn without its `state.initial`:
/// its own state from 1.5 on, the keys of the shared state that hold nothing
/// below it (01 §1.6.1, §1.7.5.1).
void main() {
  Map<String, dynamic> page(String name) => {
        'type': 'page',
        'state': {
          'initial': {name: 'own', 'shared': 'page'},
        },
        'content': {
          'type': 'linear',
          'direction': 'vertical',
          'children': [
            {'type': 'text', 'content': '$name={{$name}} shared={{shared}}'},
            {
              'type': 'button',
              'label': 'next',
              'click': {'type': 'navigation', 'action': 'push', 'route': '/b'},
            },
          ],
        },
      };

  for (final version in ['1.5', '1.4']) {
  testWidgets('$version: first page and a pushed one', (tester) async {
    final own = version == '1.5';
    final shared = own ? 'page' : 'app';
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'application',
      'title': 't',
      'version': version,
      'initialRoute': '/a',
      'state': {
        'initial': {'shared': 'app'},
      },
      'routes': {'/a': page('a'), '/b': page('b')},
    }, validateSchema: false, pageLoader: (uri) async => page(uri));
    final seen = <String>{};
    final changes = <String>[];
    runtime.stateManager.stream.listen((e) => changes.add(e.path));

    Future<void> frames() async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        for (final text in tester.widgetList<Text>(find.byType(Text))) {
          final data = text.data ?? '';
          if (data.contains('shared=')) seen.add(data);
        }
      }
    }

    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await frames();
    expect(seen, {'a=own shared=$shared'});
    // Where the state is shared, the rest of the application hears of what
    // the page wrote.
    expect(changes, own ? isEmpty : ['a']);

    await tester.tap(find.text('next'));
    await frames();
    expect(seen, {'a=own shared=$shared', 'b=own shared=$shared'});
    expect(changes, own ? isEmpty : ['a', 'b']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
  }
}
