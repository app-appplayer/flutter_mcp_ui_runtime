import 'dart:async';

import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store implements DecisionStore {
  final values = <String, String>{};
  Future<void> _wait() => Future<void>.delayed(const Duration(milliseconds: 5));
  @override
  Future<String?> read(String key) async {
    final value = values[key];
    await _wait();
    return value;
  }

  @override
  Future<void> write(String key, String value) async {
    await _wait();
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    await _wait();
    values.remove(key);
  }

  @override
  Future<Iterable<String>> keys() async => values.keys.toList();
}

/// An answer the host cleared from the store is as if never given (08 §8.7).
void main() {
  late _Store store;
  setUp(() => PermissionStorage.store = store = _Store());

  final declared = PermissionsConfig.fromJson(const {
    'file.read': {
      'allowedPaths': ['/notes'],
      'requireConfirmation': true,
    },
  });
  PermissionManager open(String? id) => PermissionManager(declared)
    ..trustLevel = TrustLevel.full
    ..setServerId(id);
  Future<PermissionManager> granted(String? id, {String? scope}) async {
    final manager = open(id);
    await manager.recordDecision(
        'file.read', PermissionDecision.grant(remember: true, scope: scope));
    return manager;
  }

  PermissionStorage storage(String? id) => PermissionStorage()..setServerId(id);

  final ways = <String, Future<void> Function(String?)>{
    'one decision': (id) => storage(id).clearDecision('file.read', null),
    'the decisions of a server': (id) => storage(id).clearAllDecisions(),
    'every server': (_) => PermissionStorage.clearEveryServer(),
  };

  ways.forEach((name, clear) {
    for (final id in ['A', null]) {
      test('clearing $name takes effect at once, server $id', () async {
        final manager = await granted(id);
        expect(manager.statusOf('file.read'), 'granted');
        final ended = <PermissionRevoked>[];
        manager.revocations.listen(ended.add);
        final cleared = clear(id);
        expect(manager.statusOf('file.read'), 'pending');
        expect([for (final e in ended) (e.permission, e.serverId)],
            [('file.read', id)]);
        final during = open(id);
        await during.ready;
        expect(during.statusOf('file.read'), 'pending');
        await cleared;
        final after = open(id);
        await after.ready;
        expect(after.statusOf('file.read'), 'pending');
        expect(after.isRevoked('file.read'), isFalse);
      });
    }

    test('clearing $name while it is being read brings nothing back',
        () async {
      await granted('A');
      final kept = Map.of(store.values);
      PermissionStorage.store = store = _Store()..values.addAll(kept);
      final manager = open('A');
      final reading = manager.ready;
      final cleared = clear('A');
      await Future.wait([reading, cleared]);
      await manager.ready;
      expect(manager.statusOf('file.read'), 'pending');
    });

    test('an answer given after clearing $name stands and is stored',
        () async {
      final manager = await granted('A');
      final cleared = clear('A');
      await cleared;
      await manager.recordDecision(
          'file.read', PermissionDecision.deny(remember: true));
      expect(manager.statusOf('file.read'), 'denied');
      expect(await storage('A').getDecision('file.read', null), isNotNull);
    });
  });

  test('clearing for one server leaves another', () async {
    await granted('A');
    final other = await granted('B');
    final ended = <PermissionRevoked>[];
    other.revocations.listen(ended.add);
    await storage('A').clearAllDecisions();
    expect(other.statusOf('file.read'), 'granted');
    expect(ended.map((e) => e.serverId), ['A']);
  });

  test('clearing one target leaves the rest, and names the target', () async {
    final manager = await granted('A', scope: '/notes/a');
    await manager.recordDecision('file.read',
        PermissionDecision.grant(remember: true, scope: '/notes/b'));
    final ended = <String?>[];
    manager.revocations.listen((e) => ended.add(e.scope));
    await storage('A').clearDecision('file.read', '/notes/a');
    expect(ended, ['/notes/a']);
    expect(await manager.getAllDecisions(), hasLength(1));
  });

  test('forgetting a refusal or a revocation ends nothing', () async {
    final manager = await granted('A');
    await manager.revokePermission('file.read');
    final ended = <PermissionRevoked>[];
    manager.revocations.listen(ended.add);
    await storage('A').clearDecision('file.read', null);
    expect(manager.statusOf('file.read'), 'pending');
    expect(ended, isEmpty);
  });
}
