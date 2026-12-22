// In a browser: a socket that cannot be made is a failure and never a
// connection, a channel the browser cannot run says so through `onError`
// without stopping the ones after it, and what the browser cannot do is
// known before anyone is asked for a permission.
@TestOn('browser')
library;

import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_types/socket_link.dart';
import 'package:flutter_mcp_ui_runtime/src/core/constants/client_action_types.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A loopback port nothing listens on.
  const closed = 'ws://127.0.0.1:59999';

  test('a socket that cannot be made fails to open', () async {
    await expectLater(
        Future<void>.sync(() => openSocketLink(closed)), throwsA(anything));
  });

  // Run with `--dart-define=SOCKET_URL=ws://127.0.0.1:<port>` against a
  // server that echoes every message and closes with 4001 on `bye`; a browser
  // test cannot serve one itself.
  const echo = String.fromEnvironment('SOCKET_URL');

  test('a socket to a live peer opens, carries text and bytes, and closes',
      () async {
    final link = await openSocketLink(echo);
    final received = <dynamic>[];
    final done = link.messages.listen(received.add).asFuture<void>();

    link.add('hello');
    link.add(<int>[1, 2, 3]);
    link.add('bye');
    await done;

    expect(received.first, 'hello');
    expect(received[1], [1, 2, 3]);
    expect(link.closeCode, 4001);
    expect(link.closeReason, 'done');
  }, skip: echo.isEmpty ? 'needs SOCKET_URL' : false);

  test('file and command actions are known to be out of reach', () {
    expect(PermissionManager.hostCannotDo(ClientActionTypes.readFile), isTrue);
    expect(PermissionManager.hostCannotDo(ClientActionTypes.writeFile), isTrue);
    expect(PermissionManager.hostCannotDo(ClientActionTypes.listFiles), isTrue);
    expect(PermissionManager.hostCannotDo(ClientActionTypes.exec), isTrue);
    expect(
        PermissionManager.hostCannotDo(ClientActionTypes.httpRequest), isFalse);
    expect(
        PermissionManager.hostCannotDo(ClientActionTypes.selectFile), isFalse);
  });

  test('channels the browser cannot run report it; the rest are set up',
      () async {
    final manager = ChannelManager();
    addTearDown(manager.dispose);
    final connected = <String>[];
    final errors = <String, Object>{};
    manager.onConnect = connected.add;
    manager.onError = (id, error) => errors[id] = error as Object;

    await manager.initializeChannels({
      'file': ChannelConfig(
        type: 'client.watchFile',
        autoStart: true,
        params: {'path': '/data/a.json'},
      ),
      'folder': ChannelConfig(
        type: 'client.watchDirectory',
        autoStart: true,
        params: {'path': '/data'},
      ),
      'socket': ChannelConfig(
        type: 'client.websocket',
        autoStart: true,
        params: {'url': closed, 'autoReconnect': false},
      ),
      'ticker': ChannelConfig(
        type: 'client.systemMonitor',
        autoStart: true,
        params: {'interval': 60000},
      ),
    });

    expect(errors['file'], isA<UnsupportedError>());
    expect(errors['folder'], isA<UnsupportedError>());
    expect(errors.keys, contains('socket'));
    expect(connected, ['ticker']);
  });

  test('a permission a browser has no use for does not hold a channel',
      () async {
    final manager = PermissionManager(PermissionsConfig.fromJson({
      'file': {
        'read': {
          'paths': ['/data'],
          'requireConfirmation': true,
        },
      },
    }));
    final watch = ChannelConfig(
      type: 'client.watchFile',
      params: {'path': '/elsewhere/a.json'},
    );
    // Not refused, not asked about: starting it answers `UNSUPPORTED`.
    expect(manager.channelRefusal(watch), isNull);
  });
}
