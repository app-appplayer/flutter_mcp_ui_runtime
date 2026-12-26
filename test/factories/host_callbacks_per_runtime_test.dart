import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// `onExit` and `onOpenApp` belong to the runtime they were given to
/// (spec §4.3.2): an application opened over another closes itself alone.
void main() {
  Map<String, dynamic> page(String title) => {
        'type': 'page',
        'content': {
          'type': 'linear',
          'direction': 'vertical',
          'children': [
            {'type': 'headerBar', 'title': title},
            {
              'type': 'button',
              'label': 'leave $title',
              'click': {'type': 'navigation', 'action': 'exitApp'},
            },
          ],
        },
      };

  tearDown(NavigationActionExecutor.clearOnExitCallback);

  testWidgets('each runtime closes itself', (tester) async {
    final left = <String>[];
    final runtimes = {
      for (final name in ['one', 'two', 'three']) name: MCPUIRuntime(),
    };
    for (final entry in runtimes.entries) {
      await tester.runAsync(() => entry.value.initialize(page(entry.key)));
    }
    Widget app({bool closes = true}) => MaterialApp(
          home: Column(children: [
            for (final entry in runtimes.entries)
              Expanded(
                child: entry.value.buildUI(
                    onExit: closes && entry.key != 'three'
                        ? () => left.add(entry.key)
                        : null),
              ),
          ]),
        );
    await tester.pumpWidget(app());
    await tester.pump();

    expect(find.byIcon(Icons.close), findsNWidgets(2),
        reason: 'the third was given no way out');
    for (final name in ['one', 'two']) {
      await tester.tap(find.text('leave $name'));
      await tester.pump();
    }
    await tester.tap(find.byIcon(Icons.close).first);
    expect(left, ['one', 'two', 'one']);

    await runtimes['two']!.destroy();
    await tester.tap(find.text('leave one'));
    await tester.pump();
    expect(left.last, 'one');
    expect(left, hasLength(4));
    await tester.pumpWidget(const SizedBox());
    for (final name in ['one', 'three']) {
      await runtimes[name]!.destroy();
    }
  });

  testWidgets('one registered for the process serves a runtime without its own',
      (tester) async {
    var left = 0;
    NavigationActionExecutor.setOnExitCallback(() => left++);
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await tester.runAsync(() => runtime.initialize(page('one')));
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pump();
    await tester.tap(find.text('leave one'));
    await tester.pump();
    expect(left, 1);
  });
}
