// Every client action against every trust level (spec 08 §8.4.3).
//
// The level table is keyed by permission names, and the gate looks those
// names up from `ClientPermissions`. When the two spelled the same permission
// differently, HTTP, notifications, the clipboard and system info fell through
// to the "unknown" default and opened only at `full`, while every unit test
// of the table passed, because each side was tested with its own spelling.
// This matrix goes through the gate's own lookup, so a spelling that drifts
// shows up as a wrong cell.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/src/core/constants/client_action_types.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/trust_level.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The lowest level that admits each action.
const _lowest = <String, TrustLevel>{
  ClientActionTypes.getSystemInfo: TrustLevel.basic,
  ClientActionTypes.notification: TrustLevel.basic,
  'clipboard read': TrustLevel.basic,
  'clipboard write': TrustLevel.elevated,
  ClientActionTypes.selectFile: TrustLevel.elevated,
  ClientActionTypes.readFile: TrustLevel.elevated,
  ClientActionTypes.listFiles: TrustLevel.elevated,
  ClientActionTypes.httpRequest: TrustLevel.elevated,
  ClientActionTypes.writeFile: TrustLevel.full,
  ClientActionTypes.saveFile: TrustLevel.full,
  ClientActionTypes.exec: TrustLevel.full,
};

(String, Map<String, dynamic>) _call(String row) => switch (row) {
      'clipboard read' => (
          ClientActionTypes.clipboard,
          <String, dynamic>{'params': <String, dynamic>{}},
        ),
      'clipboard write' => (
          ClientActionTypes.clipboard,
          <String, dynamic>{
            'params': <String, dynamic>{'action': 'write', 'content': 'x'},
          },
        ),
      _ => (row, <String, dynamic>{}),
    };

void main() {
  group('action x trust level', () {
    for (final entry in _lowest.entries) {
      for (final level in TrustLevel.values) {
        final expected = level.index >= entry.value.index;
        test(
            '${entry.key} at ${level.name} is '
            '${expected ? 'admitted' : 'refused'}', () {
          final (type, params) = _call(entry.key);
          final manager = PermissionManager(null)..trustLevel = level;
          expect(manager.trustAllows(type, params), expected);
        });
      }
    }

    test('storage actions are not gated by the trust level', () {
      final manager = PermissionManager(null)
        ..trustLevel = TrustLevel.untrusted;
      expect(manager.trustAllows(ClientActionTypes.storageGet, {}), isTrue);
    });
  });

  group('shorthand spellings resolve to the same level as the constants', () {
    final table = TrustLevelManager();
    const pairs = {
      'http': 'network.http',
      'systemInfo': 'system.info',
      'notification': 'system.notification',
      'clipboard.read': 'system.clipboard',
      'clipboard.write': 'system.clipboard.write',
      'websocket': 'network.websocket',
      'shell': 'system.exec',
      'exec': 'system.exec',
    };
    for (final pair in pairs.entries) {
      test('${pair.key} = ${pair.value}', () {
        expect(table.getRequiredLevel(pair.key),
            table.getRequiredLevel(pair.value));
        if (pair.value != 'system.exec') {
          expect(table.getRequiredLevel(pair.value), isNot(TrustLevel.full),
              reason: 'only file.write and system.exec are full; anything '
                  'else landing on full fell through to the unknown default');
        }
      });
    }
    test('file.write and system.exec need full', () {
      expect(table.getRequiredLevel('file.write'), TrustLevel.full);
      expect(table.getRequiredLevel('system.exec'), TrustLevel.full);
    });
  });

  group('a clipboard read is asked every time', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

    Future<BuildContext> surface(WidgetTester tester) async {
      late BuildContext context;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (ctx) {
          context = ctx;
          return const Scaffold(body: Text('page'));
        }),
      ));
      return context;
    }

    testWidgets('even when declared, at full trust, with a remembered grant',
        (tester) async {
      final context = await surface(tester);
      final manager =
          PermissionManager(PermissionsConfig.fromJson({'clipboard': true}))
            ..trustLevel = TrustLevel.full;
      await tester.runAsync(manager.init);
      var asked = 0;
      manager.registerPromptHandler((BuildContext c, String t, Map p) async {
        asked++;
        return PermissionDecision.grant(remember: true);
      });

      for (var i = 0; i < 2; i++) {
        final result = await tester.runAsync(() => manager.checkAndPrompt(
              context: context,
              actionType: ClientActionTypes.clipboard,
              params: {'params': <String, dynamic>{}},
            ));
        expect(result!.allowed, isTrue);
      }
      expect(asked, 2,
          reason: 'a "remember" answer must not let the next read through '
              'unasked');
      final stored = await tester.runAsync(manager.getAllDecisions);
      expect(stored, isEmpty, reason: 'the answer to a read is never stored');
    });

    testWidgets('the user saying no refuses the read', (tester) async {
      final context = await surface(tester);
      final manager =
          PermissionManager(PermissionsConfig.fromJson({'clipboard': true}));
      await tester.runAsync(manager.init);
      manager.registerPromptHandler(
          (BuildContext c, String t, Map p) async => PermissionDecision.deny());

      final result = await tester.runAsync(() => manager.checkAndPrompt(
            context: context,
            actionType: ClientActionTypes.clipboard,
            params: {'params': <String, dynamic>{}},
          ));
      expect(result!.allowed, isFalse);
    });

    testWidgets('a write follows its declaration and is not prompted',
        (tester) async {
      final context = await surface(tester);
      final manager =
          PermissionManager(PermissionsConfig.fromJson({'clipboard': true}))
            ..trustLevel = TrustLevel.elevated;
      await tester.runAsync(manager.init);
      var asked = 0;
      manager.registerPromptHandler((BuildContext c, String t, Map p) async {
        asked++;
        return PermissionDecision.grant();
      });

      final result = await tester.runAsync(() => manager.checkAndPrompt(
            context: context,
            actionType: ClientActionTypes.clipboard,
            params: {
              'params': <String, dynamic>{'action': 'write', 'content': 'x'},
            },
          ));
      expect(result!.allowed, isTrue);
      expect(asked, 0);
    });
  });
}
