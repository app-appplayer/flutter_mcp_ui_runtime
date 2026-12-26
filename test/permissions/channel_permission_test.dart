// What a channel is held to before it starts (spec 08 §8.6.2).
//
// A document that declares nothing for a channel's category runs the channel
// as it always has. Where the declaration in effect declares the category,
// the channel is held to it: a file watch to the `file.read` paths, a
// WebSocket to the `network.websocket` hosts. The declaration is that of the
// page that declared the channel, laid over the application's.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/prefs_decision_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/host_parts/built_in_host_parts.dart';

ChannelConfig _watch(String path) =>
    ChannelConfig(type: 'client.watchFile', params: {'path': path});

ChannelConfig _socket(String url) =>
    ChannelConfig(type: 'client.websocket', params: {'url': url});

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  PermissionManager managerOf(Map<String, dynamic>? declaration,
      {TrustLevel trust = TrustLevel.full}) {
    return PermissionManager(
        declaration == null ? null : PermissionsConfig.fromJson(declaration))
      ..trustLevel = trust;
  }

  group('what a channel is weighed by', () {
    test('a file watch needs file.read over its path', () {
      final manager = managerOf({
        'file': {
          'read': {
            'paths': ['/data'],
          },
        },
      });
      expect(manager.channelRefusal(_watch('/data/a.json')), isNull);
      expect(manager.channelRefusal(_watch('/etc/passwd')), isNotNull);
    });

    test('a directory watch is held to the paths, not to the extensions', () {
      final manager = managerOf({
        'file': {
          'read': {
            'paths': ['/data'],
            'extensions': ['json'],
          },
        },
      });
      final directory = ChannelConfig(
          type: 'client.watchDirectory', params: {'path': '/data/in'});
      expect(manager.channelRefusal(directory), isNull);
      expect(manager.channelRefusal(_watch('/data/a.txt')), isNotNull);
    });

    test('a system monitor starts with or without system.info', () {
      final monitor = ChannelConfig(type: 'client.systemMonitor');
      expect(managerOf({'system.info': true}).channelRefusal(monitor), isNull);
      expect(managerOf({}).channelRefusal(monitor), isNull);
    });

    test('a WebSocket needs network.websocket over its host', () {
      final manager = managerOf({
        'network': {
          'websocket': {
            'domains': ['live.example.com'],
          },
        },
      });
      expect(manager.channelRefusal(_socket('wss://live.example.com/feed')),
          isNull);
      expect(manager.channelRefusal(_socket('wss://other.example.com/feed')),
          isNotNull);
    });

    test('a network.http declaration does not hold a WebSocket', () {
      final manager = managerOf({
        'network': {
          'http': {
            'domains': ['live.example.com'],
          },
        },
      });
      expect(manager.channelRefusal(_socket('wss://other.example.com/feed')),
          isNull);
    });

    test('a poll and an MCP stream need none', () {
      final manager = managerOf(null, trust: TrustLevel.basic);
      expect(
          manager.channelRefusal(
              ChannelConfig(type: 'client.poll', params: {'interval': 1000})),
          isNull);
      expect(
          manager.channelRefusal(ChannelConfig(
              type: 'client.mcpStream', params: {'uri': 'app://ticks'})),
          isNull);
    });

    test('without a declaration every channel starts, as it always has', () {
      final manager = managerOf(null, trust: TrustLevel.basic);
      expect(manager.channelRefusal(_watch('/data/a.json')), isNull);
      expect(
          manager.channelRefusal(ChannelConfig(type: 'client.systemMonitor')),
          isNull);
      expect(manager.channelRefusal(_socket('wss://live.example.com/feed')),
          isNull);
    });

    test('a category the declaration leaves out does not hold a channel', () {
      final manager = managerOf({
        'network': {
          'http': {
            'domains': ['api.example.com'],
          },
        },
      });
      expect(manager.channelRefusal(_watch('/data/a.json')), isNull);
    });

    test('the declaring page\'s declaration lies over the application\'s', () {
      final manager = managerOf({
        'file': {
          'read': {
            'paths': ['/app'],
          },
        },
      });
      final page = PermissionsConfig.fromJson({
        'file': {
          'read': {
            'paths': ['/page'],
          },
        },
      });
      expect(
          manager.channelRefusal(_watch('/page/a.json'), page: page), isNull);
      expect(
          manager.channelRefusal(_watch('/app/a.json'), page: page), isNotNull);
      expect(manager.channelRefusal(_watch('/app/a.json')), isNull);
    });

    test('a permission that asks for consent starts only once it is granted',
        () {
      final manager = managerOf({
        'file': {
          'read': {
            'paths': ['/data'],
            'requireConfirmation': true,
          },
        },
      });
      expect(
          manager.channelRefusal(_watch('/data/a.json')), contains('consent'));
      manager.grant('file.read');
      expect(manager.channelRefusal(_watch('/data/a.json')), isNull);
    });

    test('a consent given for one path does not speak for another', () async {
      final manager = managerOf({
        'file': {
          'read': {
            'paths': ['/data'],
            'requireConfirmation': true,
          },
        },
      });
      await manager.ready;
      await PermissionStorage().storeDecision('file.read', '/data/a.json',
          PermissionDecision.grant(remember: true, scope: '/data/a.json'));
      // The next session: what it holds is what the store kept.
      PermissionStorage.store = PrefsDecisionStore();
      final next = managerOf({
        'file': {
          'read': {
            'paths': ['/data'],
            'requireConfirmation': true,
          },
        },
      });
      await next.ready;
      expect(next.channelRefusal(_watch('/data/a.json')), isNull);
      expect(next.channelRefusal(_watch('/data/b.json')), contains('consent'));
    });

    test('with the gate off every channel starts', () {
      final manager = managerOf(null)..enabled = false;
      expect(manager.channelRefusal(_watch('/etc/passwd')), isNull);
    });
  });

  group('a refused channel', () {
    test('does not start, and says why', () async {
      final tmp = Directory.systemTemp.createTempSync('channel_gate_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final inside = File('${tmp.path}/in/a.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('a');
      final outside = File('${tmp.path}/out/b.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('b');

      final manager = managerOf({
        'file': {
          'read': {
            'paths': ['${tmp.path}/in'],
          },
        },
      });
      final parts =
          BuiltInPolicy(manager: manager).over(BuiltInHostParts.operations());
      final channels = ChannelManager();
      addTearDown(channels.dispose);
      final errors = <String, String>{};
      final connected = <String>[];
      channels
        ..onError = ((id, error) => errors[id] = '$error')
        ..onConnect = connected.add
        ..capabilitiesSource = () => parts;

      await channels.initChannel(
          'inside',
          ChannelConfig(
              type: 'client.watchFile',
              autoStart: true,
              params: {'path': inside.path}));
      await channels.initChannel(
          'outside',
          ChannelConfig(
              type: 'client.watchFile',
              autoStart: true,
              params: {'path': outside.path}));

      expect(connected, ['inside']);
      expect(channels.getChannelState('outside'), ChannelState.disconnected);
      expect(errors['outside'], startsWith('PERMISSION_DENIED'));
      expect(errors.containsKey('inside'), isFalse);
    });
  });

  group('a channel started from a page', () {
    late Directory tmp;
    late String path;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('channel_page_');
      path = '${tmp.path}/a.txt';
      File(path).writeAsStringSync('a');
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Future<MCPUIRuntime> pump(WidgetTester tester) async {
      final runtime = MCPUIRuntime()
        ..engine.capabilities = BuiltInHostParts.all();
      await tester.runAsync(() => runtime.initialize({
            'type': 'page',
            'permissions': {
              'file': {
                'read': {
                  'paths': [tmp.path],
                  'requireConfirmation': true,
                },
              },
            },
            'channels': {
              'watch': {
                'type': 'client.watchFile',
                'autoStart': false,
                'params': {'path': path},
                'onError': {
                  'type': 'state',
                  'action': 'set',
                  'binding': 'channelError',
                  'value': '{{event.code}}',
                },
              },
            },
            'content': {
              'type': 'linear',
              'direction': 'vertical',
              'children': [
                {
                  'type': 'button',
                  'label': 'Watch',
                  'onTap': {
                    'type': 'channel',
                    'action': 'start',
                    'channel': 'watch',
                    'onError': {
                      'type': 'state',
                      'action': 'set',
                      'binding': 'startError',
                      'value': '{{event.code}}',
                    },
                  },
                },
              ],
            },
          }));
      runtime.setTrustLevel(TrustLevel.full);
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      await settle(tester);
      return runtime;
    }

    testWidgets('asks the user when its permission waits for consent',
        (tester) async {
      final runtime = await pump(tester);
      final asked = <Map<String, dynamic>>[];
      var answer = PermissionDecision.deny();
      runtime.permissionManager!.registerPromptHandler(
          (BuildContext context, String type, Map<String, dynamic> params) {
        asked.add(params);
        return answer;
      });

      await tester.tap(find.text('Watch'));
      await settle(tester);
      expect(asked.single['path'], path);
      expect(runtime.stateManager.get('startError'), 'PERMISSION_DENIED');
      expect(runtime.stateManager.get('channelError'), 'PERMISSION_DENIED');
      expect(runtime.channelManager!.getChannelState('watch'),
          ChannelState.disconnected);

      answer = PermissionDecision.grant(remember: true);
      await tester.tap(find.text('Watch'));
      await settle(tester);
      expect(runtime.channelManager!.getChannelState('watch'),
          ChannelState.connected);
      await tester.runAsync(() => runtime.channelManager!.stopChannel('watch'));
    });
  });

  group('a declaration installed on a running handler', () {
    test('keeps whose decisions these are, and what the host granted', () {
      final parts = BuiltInHostParts.all();
      final actions = ActionHandler()..capabilitiesSource = () => parts;
      actions.permissionManager!
        ..setServerId('app:one')
        ..grant('system.notification');

      actions.setPermissionsConfig(PermissionsConfig.fromJson({
        'system': {'notification': true},
      }));

      expect(actions.permissionManager!.serverId, 'app:one');
      expect(
          actions.permissionManager!.isGranted('system.notification'), isTrue);
    });
  });

  group('the decisions stored on a device', () {
    test('are all cleared, whichever server they were stored for', () async {
      final unnamed = PermissionStorage();
      final first = PermissionStorage()..setServerId('server-a');
      final second = PermissionStorage()..setServerId('server-b');
      for (final storage in [unnamed, first, second]) {
        await storage.storeDecision(
            'file.read', null, PermissionDecision.grant(remember: true));
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('theme', 'dark');

      await PermissionStorage.clearEveryServer();

      for (final storage in [unnamed, first, second]) {
        expect(await storage.getAllDecisions(), isEmpty);
      }
      expect(prefs.getString('theme'), 'dark',
          reason: 'what is not a permission decision is left alone');
    });
  });
}
