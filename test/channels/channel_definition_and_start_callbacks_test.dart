import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('the endpoint of a channel (08 §8.6.1)', () {
    test('written on the definition is the one the channel opens', () {
      final config = ChannelConfig.fromJson({
        'type': 'client.websocket',
        'url': 'wss://example.com/feed',
      });
      expect(config.params?['url'], 'wss://example.com/feed');
    });

    test('params.url is the one used where both are written', () {
      final config = ChannelConfig.fromJson({
        'type': 'client.websocket',
        'url': 'wss://example.com/a',
        'params': {'url': 'wss://example.com/b'},
      });
      expect(config.params?['url'], 'wss://example.com/b');
    });
  });

  group('callbacks written on the action that starts a channel (08 §8.6.4)',
      () {
    late ChannelManager manager;

    setUp(() async {
      manager = ChannelManager();
      await manager.initializeChannels({
        'live': ChannelConfig.fromJson({
          'type': 'client.websocket',
          'url': 'wss://example.com/feed',
          'onConnect': {'type': 'state', 'binding': 'from', 'value': 'def'},
          'onError': {'type': 'state', 'binding': 'err', 'value': 'def'},
        }),
      });
    });

    tearDown(() => manager.dispose());

    List<Object?> values(String name) =>
        [for (final c in manager.callbacksOf('live', name)) c['value']];

    test('are called after the definition\'s of the same name', () {
      manager.startsWith('live', {
        'type': 'channel',
        'action': 'channel.start',
        'channel': 'live',
        'onConnect': {'type': 'state', 'binding': 'from', 'value': 'action'},
        'onMessage': {'type': 'state', 'binding': 'tick', 'value': 1},
      });

      expect(values('onConnect'), ['def', 'action']);
      expect(values('onMessage'), [1]);
      expect(values('onError'), ['def']);
      expect(values('onDisconnect'), isEmpty);
    });

    test('onError is the action\'s own until the start has succeeded', () {
      final action = {
        'onError': {'type': 'state', 'binding': 'err', 'value': 'action'},
      };
      manager.startsWith('live', action);
      expect(values('onError'), ['def']);

      manager.startedWith('live', action);
      expect(values('onError'), ['def', 'action']);
    });

    test('the next start decides again', () {
      manager.startsWith('live', {
        'onConnect': {'type': 'state', 'binding': 'from', 'value': 'action'},
      });
      manager.startsWith('live', {'type': 'channel', 'channel': 'live'});

      expect(values('onConnect'), ['def']);
    });
  });

  test('a definition callback written as a list of actions is a sequence',
      () {
    final config = ChannelConfig.fromJson({
      'type': 'client.poll',
      'onMessage': [
        {'type': 'state', 'action': 'set', 'binding': 'a', 'value': 1},
        {'type': 'state', 'action': 'set', 'binding': 'b', 'value': 2},
      ],
      'onError': [
        {'type': 'state', 'action': 'set', 'binding': 'failed', 'value': true},
      ],
    });

    expect(config.onMessage!['type'], 'sequence');
    expect(config.onMessage!['actions'], hasLength(2));
    expect(config.onError!['type'], 'state');
  });
}
