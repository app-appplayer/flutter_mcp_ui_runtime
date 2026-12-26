// Revoking a permission and reading its status (spec 08 §8.4.5, §8.4.6,
// §8.7).
//
// A revocation withdraws the grant itself: what was stored for the
// permission is cleared, the next action under it is asked for again, a
// channel running under it stops, and `{{permissions.<name>.status}}` reads
// `revoked` in the tick the revocation is made.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/client_action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/core/constants/client_action_types.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/trust_level.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/prefs_decision_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/host_parts/built_in_host_parts.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the status of a permission', () {
    late PermissionManager manager;

    setUp(() async {
      manager = PermissionManager(PermissionsConfig.fromJson({
        'file': {
          'read': {
            'paths': ['/data'],
          },
          'write': {
            'paths': ['/data'],
            'requireConfirmation': true,
          },
        },
      }))
        ..trustLevel = TrustLevel.full;
      await manager.ready;
    });

    test('is granted when it is declared and asks for no consent', () {
      expect(manager.statusOf('file.read'), 'granted');
    });

    test('is pending while it waits for the user\'s consent', () {
      expect(manager.statusOf('file.write'), 'pending');
    });

    test('is granted once the host grants it', () {
      manager.grant('file.write');
      expect(manager.statusOf('file.write'), 'granted');
    });

    test('is denied once the user refuses it', () async {
      await PermissionStorage().storeDecision(
          'file.write', null, PermissionDecision.deny(remember: true));
      // The next session: what it holds is what the store kept.
      PermissionStorage.store = PrefsDecisionStore();
      final next = PermissionManager(PermissionsConfig.fromJson({
        'file.write': {
          'allowedPaths': ['/data'],
          'requireConfirmation': true,
        },
      }))
        ..trustLevel = TrustLevel.full;
      await next.ready;
      expect(next.statusOf('file.write'), 'denied');
    });

    test('is unavailable when the declaration leaves it out', () {
      expect(manager.statusOf('network.http'), 'unavailable');
    });

    test('is unavailable when the trust level does not admit it', () {
      manager.trustLevel = TrustLevel.basic;
      expect(manager.statusOf('file.read'), 'unavailable');
    });

    test('is read against the page\'s declaration', () {
      final page = PermissionsConfig.fromJson({
        'network': {
          'http': {
            'domains': ['api.example.com'],
          },
        },
      });
      expect(manager.statusOf('network.http', page: page), 'granted');
      expect(manager.statusOf('file.read', page: page), 'granted',
          reason: 'a category the page leaves out is the application\'s');
    });

    test('a grant from the host ends a revocation', () async {
      await manager.revokePermission('file.read');
      expect(manager.statusOf('file.read'), 'revoked');
      manager.grant('file.read');
      expect(manager.statusOf('file.read'), 'granted');
    });

    test('is read from the decisions of the server in use', () async {
      await (PermissionStorage()..setServerId('server-a')).storeDecision(
          'file.write', null, PermissionDecision.grant(remember: true));
      expect(manager.statusOf('file.write'), 'pending');

      manager.setServerId('server-a');
      await manager.ready;
      expect(manager.statusOf('file.write'), 'granted');

      manager.setServerId('server-b');
      await manager.ready;
      expect(manager.statusOf('file.write'), 'pending');
    });

    test('forgets what was decided once every decision is cleared', () async {
      await manager.revokePermission('file.read');
      expect(manager.statusOf('file.read'), 'revoked');

      await PermissionStorage.clearEveryServer();
      expect(manager.statusOf('file.read'), 'granted');
      expect(manager.isRevoked('file.read'), isFalse);
    });

    test('is revoked in the tick it is revoked', () {
      manager.grant('file.read');
      // Not awaited: the status has turned before the store is written.
      final written = manager.revokePermission('file.read');
      expect(manager.statusOf('file.read'), 'revoked');
      expect(manager.isRevoked('file.read', scope: '/data/a.txt'), isTrue);
      return written;
    });

    test('is unavailable for a name the host has no feature for', () {
      expect(manager.statusOf('telepathy.read'), 'unavailable');
    });

    test('reads the short name of a category', () async {
      await manager.revokePermission('fileRead');
      expect(manager.statusOf('fileRead'), 'revoked');
    });

    test('announces each change', () async {
      var changes = 0;
      manager.statusRevision.addListener(() => changes++);
      manager.grant('file.read');
      await manager.revokePermission('file.read');
      expect(changes, greaterThanOrEqualTo(2));
    });
  });

  group('a revocation', () {
    test('clears the grants stored for the permission', () async {
      final storage = PermissionStorage();
      await storage.storeDecision('file.read', '/data/a.txt',
          PermissionDecision.grant(remember: true, scope: '/data/a.txt'));
      await storage.storeDecision('file.write', '/data/a.txt',
          PermissionDecision.grant(remember: true, scope: '/data/a.txt'));

      final manager = PermissionManager(PermissionsConfig.fromJson({
        'file.read': {
          'allowedPaths': ['/data'],
          'requireConfirmation': true,
        },
      }))
        ..trustLevel = TrustLevel.full;
      await manager.ready;
      expect(
          await manager.holdsGrant('client.readFile', {'path': '/data/a.txt'}),
          isTrue);

      await manager.revokePermission('file.read');

      final stored = await storage.getAllDecisions();
      expect(stored.keys, isNot(contains('file.read:/data/a.txt')));
      expect(stored['file.read']?.revoked, isTrue);
      expect(stored['file.write:/data/a.txt']?.granted, isTrue,
          reason: 'another permission keeps its grants');
    });

    test('outlives the session it was made in', () async {
      final first = PermissionManager(null);
      await first.ready;
      await first.revokePermission('file.read');

      final next = PermissionManager(null);
      await next.ready;
      expect(next.isRevoked('file.read'), isTrue);
    });

    test('is announced by the name of the permission', () async {
      final manager = PermissionManager(null);
      final announced = <String>[];
      final listening = manager.revocations
          .listen((revoked) => announced.add(revoked.permission));
      addTearDown(listening.cancel);
      await manager.revokePermission('fileRead');
      expect(announced, ['file.read']);
    });

    test('stops the channels that run under the permission', () async {
      final tmp = Directory.systemTemp.createTempSync('revocation_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final watched = File('${tmp.path}/a.txt')..writeAsStringSync('a');

      final parts = BuiltInHostParts.operations();
      final channels = ChannelManager()..capabilitiesSource = () => parts;
      final stopped = <String>[];
      channels.onDisconnect = stopped.add;
      await channels.initChannel(
          'watch',
          ChannelConfig(
            type: 'client.watchFile',
            autoStart: true,
            params: {'path': watched.path},
          ));
      await channels.initChannel(
          'tick',
          ChannelConfig(
            type: 'client.poll',
            autoStart: true,
            params: {'interval': 60000},
          ));
      addTearDown(channels.dispose);

      channels.runs
          .endRevoked(const PermissionRevoked(ClientPermissions.fileRead));

      expect(stopped, ['watch']);
      expect(channels.getChannelState('watch'), ChannelState.disconnected);
      expect(
          channels.getChannelState('tick'), isNot(ChannelState.disconnected));
    });
  });

  test('a channel whose permission stands revoked does not start', () async {
    final tmp = Directory.systemTemp.createTempSync('revocation_start_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final watched = File('${tmp.path}/a.txt')..writeAsStringSync('a');

    final manager = PermissionManager(PermissionsConfig.fromJson({
      'file': {
        'read': {
          'paths': [tmp.path],
        },
      },
    }));
    await manager.revokePermission('file.read');

    final channels = ChannelManager();
    addTearDown(channels.dispose);
    final errors = <String>[];
    channels.onError = (id, error) => errors.add('$error');
    manager.trustLevel = TrustLevel.full;
    final parts =
        BuiltInPolicy(manager: manager).over(BuiltInHostParts.operations());
    channels.capabilitiesSource = () => parts;
    await channels.initChannel(
        'watch',
        ChannelConfig(
          type: 'client.watchFile',
          autoStart: true,
          params: {'path': watched.path},
        ));

    expect(channels.getChannelState('watch'), ChannelState.disconnected);
    expect(errors.single, startsWith('PERMISSION_DENIED'));
    expect((await channels.startChannel('watch'))?.code, 'PERMISSION_DENIED');
  });

  RenderContext headless(BuiltInPolicy policy) {
    final state = StateManager()..initialize(<String, dynamic>{});
    final bindings = BindingEngine();
    final parts = BuiltInHostParts.all(policy: policy);
    final actions = ActionHandler()..capabilitiesSource = () => parts;
    addTearDown(bindings.dispose);
    return RenderContext(
      renderer: Renderer(
        widgetRegistry: WidgetRegistry(),
        bindingEngine: bindings,
        actionHandler: actions,
        stateManager: state,
      ),
      stateManager: state,
      bindingEngine: bindings,
      actionHandler: actions,
      themeManager: ThemeManager.instance,
    );
  }

  test('an action running when its permission is revoked ends refused',
      () async {
    final handler = ClientActionHandler(PermissionsConfig.fromJson({
      'system': {
        'exec': {
          'commands': ['sleep'],
        },
      },
    }));
    final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;

    final running = handler.execute({
      'type': 'client.exec',
      'params': {
        'command': 'sleep',
        'args': ['1'],
      },
    }, headless(policy));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await policy.manager.revokePermission('system.exec');

    final asked = Stopwatch()..start();
    final result = await running;
    expect(result.success, isFalse);
    expect(result.errorCode, 'PERMISSION_DENIED');
    expect(asked.elapsedMilliseconds, lessThan(150),
        reason: 'the action ends at the revocation, not when the command does');
  }, skip: Platform.isWindows);

  group('on a page', () {
    late Directory tmp;
    late String path;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('revocation_page_');
      path = '${tmp.path}/a.txt';
      File(path).writeAsStringSync('the content');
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
                },
              },
            },
            'state': {
              'initial': {
                'permissions': <String, dynamic>{'roles': 'editor'},
              },
            },
            'content': {
              'type': 'linear',
              'direction': 'vertical',
              'children': [
                {
                  'type': 'text',
                  'text': 'File access: {{permissions.file.read.status}}',
                },
                {
                  'type': 'text',
                  'text': '{{permissions.file.read.status}}',
                },
                {
                  'type': 'text',
                  'text':
                      "{{permissions.file.read.status == 'revoked' ? 'Access was withdrawn' : 'Access stands'}}",
                },
                {
                  'type': 'text',
                  'text':
                      'Declared: {{permissions.file.read}} / {{permissions.file.write}}',
                },
                {
                  'type': 'text',
                  'text': 'Roles: {{permissions.roles}}',
                },
                {
                  'type': 'button',
                  'label': 'Revoke',
                  'onTap': {
                    'type': 'permission',
                    'action': 'revoke',
                    'permissions': ['file.read'],
                    'onSuccess': {
                      'type': 'state',
                      'action': 'set',
                      'binding': 'revokeDone',
                      'value': true,
                    },
                  },
                },
                {
                  'type': 'button',
                  'label': 'Read',
                  'onTap': {
                    'type': 'client.readFile',
                    'params': {'path': path},
                    'onSuccess': {
                      'type': 'state',
                      'action': 'set',
                      'binding': 'read',
                      'value': '{{event.content}}',
                    },
                    'onError': {
                      'type': 'state',
                      'action': 'set',
                      'binding': 'read',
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

    Future<void> tap(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      await settle(tester);
    }

    testWidgets('the status binding reads the status, and follows it',
        (tester) async {
      final runtime = await pump(tester);
      expect(find.text('File access: granted'), findsOneWidget);
      expect(find.text('granted'), findsOneWidget);
      expect(find.text('Access stands'), findsOneWidget);
      expect(find.text('Declared: true / false'), findsOneWidget);
      expect(find.text('Roles: editor'), findsOneWidget,
          reason: 'the document\'s own state under `permissions` is state');

      await tap(tester, 'Revoke');
      expect(find.text('File access: revoked'), findsOneWidget);
      expect(find.text('revoked'), findsOneWidget);
      expect(find.text('Access was withdrawn'), findsOneWidget);
      expect(runtime.stateManager.get('revokeDone'), isTrue,
          reason: 'the revoke action completes');

      // A change no state write carries redraws what shows the status.
      runtime.permissionManager!.grant('file.read');
      await settle(tester);
      expect(find.text('File access: granted'), findsOneWidget);
    });

    testWidgets('a revoked permission is asked for again', (tester) async {
      final runtime = await pump(tester);
      final asked = <String>[];
      var answer = PermissionDecision.deny();
      runtime.permissionManager!.registerPromptHandler(
          (BuildContext context, String type, Map<String, dynamic> params) {
        asked.add(type);
        return answer;
      });

      await tap(tester, 'Read');
      expect(runtime.stateManager.get('read'), 'the content');
      expect(asked, isEmpty, reason: 'the declaration asks for no prompt');

      await tap(tester, 'Revoke');
      await tap(tester, 'Read');
      expect(asked, [ClientActionTypes.readFile]);
      expect(runtime.stateManager.get('read'), 'PERMISSION_DENIED');
      expect(find.text('File access: revoked'), findsOneWidget);

      answer = PermissionDecision.grant(remember: true);
      await tap(tester, 'Read');
      expect(runtime.stateManager.get('read'), 'the content');
      expect(find.text('File access: granted'), findsOneWidget);

      await tap(tester, 'Read');
      expect(asked, hasLength(2), reason: 'the new grant answers from now on');
    });
  });
}
