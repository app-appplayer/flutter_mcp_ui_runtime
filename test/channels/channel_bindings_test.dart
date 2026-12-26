import 'package:flutter_mcp_ui_runtime/src/binding/channel_binding_resolver.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_test/flutter_test.dart';

/// `channels.<name>.*` (08 §8.6.6).
void main() {
  late ChannelManager manager;
  late ChannelBindingResolver resolver;

  setUp(() async {
    manager = ChannelManager();
    resolver = ChannelBindingResolver()..setChannelManager(manager);
    await manager.initializeChannels({
      'ticks': ChannelConfig(
        type: 'client.poll',
        params: const {'interval': 60000},
      ),
    });
  });

  tearDown(() => manager.dispose());

  test('active is false for a channel that is declared and not running', () {
    expect(resolver.resolve('{{channels.ticks.state}}'), 'disconnected');
    expect(resolver.resolve('{{channels.ticks.active}}'), isFalse);
  });

  test('error reads the last error the channel reported', () {
    expect(resolver.resolve('{{channels.ticks.error}}'), isNull);

    manager.noteError(
        'ticks', {'message': 'no source', 'code': 'UNSUPPORTED'});

    expect(resolver.resolve('{{channels.ticks.error.code}}'), 'UNSUPPORTED');
    expect(resolver.resolve('{{channels.ticks.error.message}}'), 'no source');
  });

  test('lastMessage is null before any message arrived', () {
    expect(resolver.resolve('{{channels.ticks.lastMessage}}'), isNull);
  });
}
