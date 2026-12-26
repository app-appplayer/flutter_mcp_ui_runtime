// In a browser: a socket that cannot be made is a failure and never a
// connection, a channel the host has no part for says so through `onError`
// without stopping the ones after it, and what the host has no part for is
// known before anyone is asked for a permission.
@TestOn('browser')
library;

import 'package:flutter_mcp_ui_runtime/src/capabilities/runtime_capabilities.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/core/constants/client_action_types.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/trust_level.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/host_parts/built_in_host_parts.dart';
import '../support/host_parts/socket_link.dart';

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

  test('a category the host has no part for is unavailable', () {
    final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;
    policy.over(RuntimeCapabilities(http: BuiltInHttpPort()));

    expect(policy.manager.hostLacks, containsAll(<String>[
      ClientPermissions.fileRead,
      ClientPermissions.fileWrite,
      ClientPermissions.shell,
    ]));
    expect(policy.manager.hostLacks, isNot(contains(ClientPermissions.http)));
    expect(policy.manager.statusOf('file.read'), 'unavailable');
  });

  test('each channel the host has no part for reports it, and none stops '
      'the next',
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

    expect(errors['file'],
        isA<ChannelRefused>().having((e) => e.code, 'code', 'UNSUPPORTED'));
    expect(errors['folder'],
        isA<ChannelRefused>().having((e) => e.code, 'code', 'UNSUPPORTED'));
    expect(errors.keys, containsAll(<String>['socket', 'ticker']));
    expect(connected, isEmpty);
  });

  test('a permission the host has no part for does not hold a channel',
      () async {
    final manager = PermissionManager(PermissionsConfig.fromJson({
      'file': {
        'read': {
          'paths': ['/data'],
          'requireConfirmation': true,
        },
      },
    }))
      ..hostLacks = {ClientPermissions.fileRead, ClientPermissions.fileWrite};
    final watch = ChannelConfig(
      type: 'client.watchFile',
      params: {'path': '/elsewhere/a.json'},
    );
    // Not refused, not asked about: starting it answers `UNSUPPORTED`.
    expect(manager.channelRefusal(watch), isNull);
  });
}
