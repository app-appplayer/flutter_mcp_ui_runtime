// A decision the host took from the user on its own surface, recorded
// through the running manager, stands as one given in the runtime's own
// prompt (spec 08 §8.4.5, §8.7).

import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/trust_level.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late PermissionManager manager;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    manager = PermissionManager(PermissionsConfig.fromJson({
      'network': {
        'http': {
          'domains': ['api.example.com'],
        },
      },
    }))
      ..trustLevel = TrustLevel.full;
  });

  test('a refusal shows in the status at once and is stored', () async {
    expect(manager.statusOf('network.http'), 'granted');
    var changes = 0;
    manager.statusRevision.addListener(() => changes++);

    await manager.recordDecision(
        'network.http', PermissionDecision.deny(remember: true),
        scope: 'api.example.com');

    expect(manager.statusOf('network.http'), 'denied');
    expect(changes, greaterThan(0));
    final stored = await PermissionStorage()
        .getDecision('network.http', 'api.example.com');
    expect(stored?.granted, isFalse);
  });

  test('a grant for the permission ends its revocation', () async {
    await manager.revokePermission('network.http');
    expect(manager.statusOf('network.http'), 'revoked');

    await manager.recordDecision(
        'network.http', PermissionDecision.grant(remember: true));

    expect(manager.statusOf('network.http'), 'granted');
    expect(manager.isRevoked('network.http'), isFalse);

    // The next session reads the same.
    final next = PermissionManager(manager.declarationInEffect(null))
      ..trustLevel = TrustLevel.full;
    await next.ready;
    expect(next.statusOf('network.http'), 'granted');
  });

  test('a grant for one host ends the revocation for that host alone',
      () async {
    await manager.revokePermission('network.http');

    await manager.recordDecision(
        'network.http', PermissionDecision.grant(remember: true),
        scope: 'api.example.com');

    expect(manager.isRevoked('network.http', scope: 'api.example.com'),
        isFalse);
    expect(manager.isRevoked('network.http', scope: 'other.example.com'),
        isTrue);
    expect(manager.isRevoked('network.http'), isTrue);
  });

  test('a grant not to be remembered holds for the session only', () async {
    await manager.recordDecision('network.http', PermissionDecision.grant());

    expect(manager.statusOf('network.http'), 'granted');
    expect(await PermissionStorage().getDecision('network.http', null),
        isNull);
  });

  test('a decision not to be remembered is not stored', () async {
    await manager.recordDecision(
        'network.http', PermissionDecision.deny(remember: false),
        scope: 'api.example.com');

    expect(
        await PermissionStorage()
            .getDecision('network.http', 'api.example.com'),
        isNull);
    expect(manager.statusOf('network.http'), 'granted');
  });

  test('the short name of a category is the same permission', () async {
    await manager.recordDecision(
        'http', PermissionDecision.deny(remember: true),
        scope: 'api.example.com');
    expect(manager.statusOf('network.http'), 'denied');
  });
}
