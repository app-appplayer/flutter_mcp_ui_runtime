// What a document is told about a channel's start: `onConnect` only once the
// channel is really connected, `onError` when it cannot start, and one
// channel that cannot start does not keep the others from being set up.

import 'dart:async';
import 'dart:io';

import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/host_parts/built_in_host_parts.dart';

void main() {
  late ChannelManager manager;
  late List<String> connected;
  late Map<String, Object> errors;

  setUp(() {
    final parts = BuiltInHostParts.operations();
    manager = ChannelManager()..capabilitiesSource = () => parts;
    connected = [];
    errors = {};
    manager.onConnect = connected.add;
    manager.onError = (id, error) => errors[id] = error as Object;
  });

  tearDown(() => manager.dispose());

  test('a channel that cannot start reports it and the next one is set up',
      () async {
    await manager.initializeChannels({
      'missing': ChannelConfig(
        type: 'client.watchFile',
        autoStart: true,
        params: {'path': '/no/such/file.txt'},
      ),
      'ticker': ChannelConfig(
        type: 'client.systemMonitor',
        autoStart: true,
        params: {'interval': 60000},
      ),
    });

    expect(errors.keys, ['missing']);
    expect(manager.getChannelState('missing'), ChannelState.failed);
    expect(connected, ['ticker']);
  });

  test('a socket still dialling is not announced as connected', () async {
    await manager.initializeChannels({
      'socket': ChannelConfig(
        type: 'client.websocket',
        autoStart: true,
        params: {
          'url': 'ws://127.0.0.1:1',
          'reconnectDelay': 20,
          'maxReconnectAttempts': 1,
        },
      ),
    });

    expect(connected, isEmpty);
    expect(manager.getChannelState('socket'), isNot(ChannelState.connected));

    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(connected, isEmpty);
    expect(errors.keys, ['socket'], reason: 'the failed dial is reported');
  });

  test('a socket whose peer comes up later is announced when it connects',
      () async {
    // Reserve a port, release it, and bring the server up on it only after
    // the channel has started dialling.
    final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();

    await manager.initializeChannels({
      'socket': ChannelConfig(
        type: 'client.websocket',
        autoStart: true,
        params: {
          'url': 'ws://127.0.0.1:$port',
          'reconnectDelay': 150,
          'maxReconnectAttempts': 5,
        },
      ),
    });
    expect(connected, isEmpty);

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await WebSocketTransformer.upgrade(request);
    });

    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (connected.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(connected, ['socket']);
    expect(manager.getChannelState('socket'), ChannelState.connected);
  });
}
