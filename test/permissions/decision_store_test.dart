import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// A host's store, kept where the test can read it.
class _HostStore implements DecisionStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  Future<Iterable<String>> keys() async => values.keys.toList();
}

void main() {
  late DecisionStore before;

  setUp(() => before = PermissionStorage.store);
  tearDown(() => PermissionStorage.store = before);

  test('decisions are kept in the store the host supplies, one entry per '
      'server', () async {
    final host = _HostStore();
    PermissionStorage.store = host;

    await (PermissionStorage()..setServerId('app-1')).storeDecision(
        'file.read', null, PermissionDecision.grant(remember: true));
    await PermissionStorage().storeDecision(
        'network.http', null, PermissionDecision.deny(remember: true));

    expect(host.values.keys, unorderedEquals(<String>[
      'mcp_permission_app-1_decisions',
      'mcp_permission_decisions',
    ]));

    // Another instance reads what the first stored.
    final again = PermissionStorage()..setServerId('app-1');
    expect((await again.getDecision('file.read', null))!.granted, isTrue);
  });

  test('clearing every server removes the decision entries and nothing '
      'else of the host\'s', () async {
    final host = _HostStore()..values['theme'] = 'dark';
    PermissionStorage.store = host;
    await (PermissionStorage()..setServerId('app-1')).storeDecision(
        'file.read', null, PermissionDecision.grant(remember: true));

    await PermissionStorage.clearEveryServer();

    expect(host.values, <String, String>{'theme': 'dark'});
  });
}
