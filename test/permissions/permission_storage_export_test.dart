// `PermissionStorage` and `PermissionDecision` are public.
//
// A host's own capability (a JS bundle's HTTP, say) shares the person's
// consent with the screens' `client.httpRequest`: one grant per app. It does
// that by reading and writing the same record the runtime's PermissionManager
// keeps — same app (server id), same type, same scope (the host name).

import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('a grant written through the public storage is the manager\'s record',
      () async {
    final hostSide = PermissionStorage()..setServerId('app-1');
    await hostSide.storeDecision('network.http', 'api.example.com',
        PermissionDecision.grant(remember: true, scope: 'api.example.com'));

    final manager = PermissionManager(null)..setServerId('app-1');
    await manager.init();
    final decisions = await manager.getAllDecisions();

    expect(decisions['network.http:api.example.com']?.granted, isTrue,
        reason: 'the screen and the host capability must see one consent');
  });

  test('another app does not see the grant', () async {
    final hostSide = PermissionStorage()..setServerId('app-1');
    await hostSide.storeDecision('network.http', 'api.example.com',
        PermissionDecision.grant(remember: true));

    final other = PermissionStorage()..setServerId('app-2');
    expect(await other.getDecision('network.http', 'api.example.com'), isNull);
  });

  test('a revocation the manager stores is seen through the public storage',
      () async {
    final hostSide = PermissionStorage()..setServerId('app-1');
    await hostSide.storeDecision('network.http', 'api.example.com',
        PermissionDecision.grant(remember: true));

    final manager = PermissionManager(null)..setServerId('app-1');
    await manager.init();
    await manager.revokePermission('network.http', scope: 'api.example.com');

    final read = await hostSide.getDecision('network.http', 'api.example.com');
    expect(read?.revoked, isTrue,
        reason: 'revoking on the screen side revokes for the app\'s JS too');
  });
}
