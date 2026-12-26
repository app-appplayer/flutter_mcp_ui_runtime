import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// What a drawn page reads of its channels (08 §8.6.6): alone, inside a
/// sentence and inside an expression, as the channel comes and goes.
void main() {
  testWidgets('a page follows its channel', (tester) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await tester.runAsync(() => runtime.initialize({
          'type': 'page',
          'channels': {
            for (final name in ['tick', 'live-feed'])
              name: {
                'type': 'client.poll',
                'params': {'interval': 60000},
                'autoStart': false,
              },
          },
          'content': {
            'type': 'linear',
            'direction': 'vertical',
            'children': [
              for (final content in [
                '{{channels.tick.state}}',
                '{{channels.tick.active}}',
                'is {{channels.tick.state}}',
                "{{channels.tick.state == 'connected' ? 'YES' : 'NO'}}",
                'error {{channels.tick.error.code}}',
                '{{channels.live-feed.state}}',
                '{{channels.none}}',
              ])
                {'type': 'text', 'content': content},
            ],
          },
        }));
    runtime.stateManager.set('channels', {'none': 'mine'});
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pump();

    List<String?> shown() => tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data)
        .toList();
    Future<void> settle() async {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }

    expect(shown(), [
      'disconnected',
      'false',
      'is disconnected',
      'NO',
      'error ',
      'disconnected',
      'mine',
    ]);

    final channels = runtime.channelManager!;
    await tester.runAsync(() => channels.startChannel('tick'));
    await settle();
    expect(shown().take(4), ['connected', 'true', 'is connected', 'YES']);

    channels.noteError('tick', {'message': 'gone', 'code': 'FAILED'});
    await settle();
    expect(shown()[4], 'error FAILED');

    await tester.runAsync(() => channels.stopChannel('tick'));
    await settle();
    expect(shown()[1], 'false');
    expect(shown()[3], 'NO');
  });
}
