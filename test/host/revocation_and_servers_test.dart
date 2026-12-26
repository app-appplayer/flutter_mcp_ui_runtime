import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/host/document_scope.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/runtime_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/prefs_decision_store.dart';

/// What a revocation ends and what it leaves (08 §8.7), and how one policy
/// serves several servers at once (08 §8.4.4).

class _Socket implements HostSocket {
  final StreamController<Object?> incoming = StreamController<Object?>();
  bool closed = false;

  @override
  Stream<Object?> get messages => incoming.stream;

  @override
  void add(Object? message) {}

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    if (!incoming.isClosed) await incoming.close();
  }

  @override
  int? get closeCode => 1000;

  @override
  String? get closeReason => null;
}

class _Sockets implements SocketPort {
  _Sockets([this._open]);

  final Future<HostSocket> Function()? _open;

  @override
  Future<HostSocket> open(HostRequest request,
          {List<String>? protocols, Map<String, String>? headers}) =>
      _open?.call() ?? Future<HostSocket>.value(_Socket());
}

class _Files implements FilePort {
  final List<String> operations = [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);

  @override
  Future<FileStat> stat(HostRequest request) async {
    operations.add('stat');
    return const FileStat(exists: true, size: 2);
  }

  @override
  Future<Uint8List> read(HostRequest request,
      {int offset = 0, int? length}) async {
    operations.add('read');
    return Uint8List.fromList(utf8.encode('ok'));
  }

  @override
  Future<void> write(HostRequest request, Uint8List bytes,
      {bool append = false, bool createDirectory = true}) async {
    operations.add('write');
  }
}

class _MemoryStore implements DecisionStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  Future<Iterable<String>> keys() async => values.keys.toList();
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 30));

HostRequest _read(PermissionsConfig declared, String server) => HostRequest(
      action: 'client.readFile',
      permission: 'file.read',
      params: const {'path': '/data/a.txt'},
      scope: PermissionScope(serverId: server, declaration: declared),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final http = PermissionsConfig.fromJson({
    'network.http': {
      'allowedDomains': ['api.example.com'],
    },
  });

  late _MemoryStore store;
  setUp(() {
    store = _MemoryStore();
    PermissionStorage.store = store;
  });
  tearDown(() => PermissionStorage.store = PrefsDecisionStore());

  group('a revocation', () {
    test('made while the stored decisions are read brings no grant back',
        () async {
      store.values['mcp_permission_decisions'] = jsonEncode({
        'network.http:api.example.com': PermissionDecision.grant(
                remember: true, scope: 'api.example.com')
            .toJson(),
      });
      final manager = PermissionManager(http)..trustLevel = TrustLevel.full;
      var asked = 0;
      manager.requestPromptHandler = (_) async {
        asked++;
        return PermissionDecision.deny();
      };
      manager.statusRevision.addListener(() => manager.statusOf('network.http'));

      await manager.revokePermission('network.http');
      await settle();
      final result = await manager.checkAndPrompt(
          context: null,
          actionType: 'client.httpRequest',
          params: {'url': 'https://api.example.com/x'});

      expect(manager.statusOf('network.http'), 'revoked');
      expect(result.allowed, isFalse);
      expect(asked, 1);
    });

    test('of a host-granted category the document leaves out reads revoked, '
        'for that server alone', () async {
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;
      policy.manager.grant('network.http');
      await policy.revoke(
          HostRequest(
              action: 'permission',
              scope: const PermissionScope(serverId: 'A')),
          ['network.http']);

      expect(policy.statusOf('network.http', const PermissionScope(serverId: 'A')),
          'revoked');
      expect(policy.statusOf('network.http', const PermissionScope(serverId: 'B')),
          'granted');
    });
  });

  test('a refusal of one target stands for a channel under a wider grant',
      () async {
    final manager = PermissionManager(PermissionsConfig.fromJson({
      'file.read': {
        'allowedPaths': ['/data'],
      },
    }))
      ..trustLevel = TrustLevel.full;
    await manager.recordDecision(
        'file.read', PermissionDecision.grant(remember: true));
    await manager.recordDecision(
        'file.read', PermissionDecision.deny(remember: true),
        scope: '/data/secret.txt');
    Future<String?> watch(String path) => manager.admitChannel(
        ChannelConfig(type: 'client.watchFile', params: {'path': path}));

    expect(await watch('/data/secret.txt'), contains('denied'));
    expect(await watch('/data/open.txt'), isNull);
  });

  group('several servers', () {
    test('a question left open for one holds up no other', () async {
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;
      final declared = PermissionsConfig.fromJson({
        'file.read': {
          'allowedPaths': ['/data'],
          'requireConfirmation': true,
        },
      });
      final asked = Completer<void>();
      final answer = Completer<PermissionDecision?>();
      policy.manager.requestPromptHandler = (_) {
        asked.complete();
        return answer.future;
      };
      await policy.manager.inServer(
          'B',
          () => policy.manager.recordDecision(
              'file.read', PermissionDecision.grant(remember: true)));

      final waiting = policy.admit(_read(declared, 'A'));
      await asked.future;
      await policy.admit(_read(declared, 'B')).timeout(const Duration(seconds: 2));
      await policy
          .revoke(_read(declared, 'B'), ['file.read'])
          .timeout(const Duration(seconds: 2));

      answer.complete(PermissionDecision.grant(remember: true));
      await waiting;
      final page = PermissionScope(serverId: 'A', declaration: declared);
      final other = PermissionScope(serverId: 'B', declaration: declared);
      expect(policy.statusOf('file.read', page), 'granted');
      expect(policy.statusOf('file.read', other), 'revoked');
    });

    test('a status signals when the decisions of its server arrive', () async {
      store.values['mcp_permission_B_decisions'] = jsonEncode({
        'file.write': PermissionDecision.grant(remember: true).toJson(),
      });
      final manager = PermissionManager(PermissionsConfig.fromJson({
        'file.write': {
          'allowedPaths': ['/data'],
        },
      }))
        ..trustLevel = TrustLevel.full
        ..setServerId('A');
      await manager.ready;
      expect(manager.statusOf('file.write', serverId: 'B'), 'pending');
      final before = manager.statusRevision.value;
      await settle();

      expect(manager.statusOf('file.write', serverId: 'B'), 'granted');
      expect(manager.statusRevision.value, greaterThan(before));
    });
  });

  group('a window that asks for the category it is answering', () {
    PermissionManager asking() => PermissionManager(PermissionsConfig.fromJson({
          'file.read': {
            'allowedPaths': ['/data'],
            'requireConfirmation': true,
          },
        }))
          ..trustLevel = TrustLevel.full;
    Future<PermissionCheckResult> read(PermissionManager manager) =>
        manager.checkAndPrompt(
            context: null,
            actionType: 'client.readFile',
            params: {'path': '/data/a.txt'});

    test('is not held up by its own turn', () async {
      final manager = asking();
      var depth = 0;
      manager.requestPromptHandler = (_) async {
        if (depth++ == 0) await read(manager);
        return PermissionDecision.grant();
      };
      final result = await read(manager).timeout(const Duration(seconds: 2));
      expect(result.allowed, isTrue);
    });

    test('waits its turn again once that question is over', () async {
      final manager = asking();
      final go = Completer<void>();
      final late = Completer<PermissionCheckResult>();
      var open = 0;
      var most = 0;
      var count = 0;
      manager.requestPromptHandler = (_) async {
        if (count++ == 0) {
          go.future.then((_) async => late.complete(await read(manager)));
        }
        open++;
        if (open > most) most = open;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        open--;
        return PermissionDecision.grant();
      };
      await read(manager);
      final second = read(manager);
      go.complete();
      await Future.wait([second, late.future]);
      expect(count, 3);
      expect(most, 1, reason: 'one question at a time');
    });
  });

  group('a client:// reference', () {
    late _Files files;
    late BuiltInPolicy policy;
    setUp(() {
      files = _Files();
      policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;
    });
    ClientResourceResolver resolver(Map<String, dynamic> declared) =>
        ClientResourceResolver(
          files: policy.over(RuntimeCapabilities(files: files)).files,
          scope: DocumentScope.application(
              serverId: 's', declaration: PermissionsConfig.fromJson(declared)),
        )..tempDirectory = '/tmp/app';

    test('is asked about once however often the file is looked at', () async {
      var asked = 0;
      policy.manager.requestPromptHandler = (_) async {
        asked++;
        return PermissionDecision.grant();
      };
      final resolve = resolver({
        'file.read': {
          'allowedPaths': ['data'],
          'requireConfirmation': true,
        },
      });
      final result = await resolve.resolve('client://file/data/a.txt');
      expect(result.success, isTrue, reason: '${result.error}');
      // Looked at before the person is asked, and again under the answer.
      expect(files.operations, ['stat', 'stat', 'read']);
      expect(asked, 1);

      await resolve.resolve('client://file/data/a.txt');
      expect(asked, 2, reason: 'another reference is another call');
    });

    test('writes no more than the declared maxSize', () async {
      final resolve = resolver({
        'file.write': {
          'allowedPaths': ['data'],
          'maxSize': 4,
          'requireConfirmation': false,
        },
      });
      expect((await resolve.write('client://file/data/a.txt', '0123456789'))
          .success, isFalse);
      expect(files.operations, isEmpty);
      expect((await resolve.write('client://file/data/a.txt', '0123')).success,
          isTrue);
    });

    test('into the temp directory is under no file category', () async {
      final resolve = resolver({});
      expect((await resolve.write('client://temp/a.txt', 'x')).success, isTrue);
      expect((await resolve.resolve('client://temp/a.txt')).success, isTrue);
      expect((await resolve.resolve('client://file/data/a.txt')).success,
          isFalse);
    });
  });

  group('the channels of a running document', () {
    late RuntimeEngine engine;
    late BuiltInPolicy policy;
    setUp(() {
      engine = RuntimeEngine(enableDebugMode: false);
      policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;
      engine.capabilities =
          policy.over(RuntimeCapabilities(sockets: _Sockets()));
    });
    tearDown(() => engine.destroy());

    Future<void> open({Map<String, dynamic>? permissions}) =>
        engine.initialize(definition: {
          'type': 'page',
          if (permissions != null) 'permissions': permissions,
          'content': {'type': 'text', 'content': 'x'},
          'channels': {
            'feed': {
              'type': 'client.websocket',
              'params': {'url': 'wss://ws.example.com/feed'},
            },
          },
        });
    Future<void> start() async {
      await engine.actionHandler.execute(
        {'type': 'channel', 'action': 'channel.start', 'channel': 'feed'},
        engine.renderer.createRootContext(null),
      );
      await settle();
    }

    ChannelState? state() => engine.channelManager.getChannelState('feed');
    const declared = {
      'network.websocket': {
        'allowedDomains': ['ws.example.com'],
      },
    };

    for (final permissions in [null, declared]) {
      test(
          'stop when the host revokes, with the category '
          '${permissions == null ? 'left out' : 'declared'} and no status shown',
          () async {
        await open(permissions: permissions);
        await start();
        expect(state(), ChannelState.connected);

        await policy.manager.revokePermission('network.websocket');
        await settle();
        expect(state(), ChannelState.disconnected);
      });
    }

    for (final decision in [
      PermissionDecision.grant(remember: true, scope: 'ws.example.com'),
      PermissionDecision.grantOnce(),
    ]) {
      test(
          'run on after a grant ${decision.remember ? 'for one host' : 'given once'}'
          ' that follows a revocation', () async {
        await open(permissions: declared);
        engine.actionHandler.permissionPort;
        await policy.manager.revokePermission('network.websocket');
        policy.manager.requestPromptHandler = (_) async => decision;
        await start();
        expect(state(), ChannelState.connected);

        policy.manager.grant('system.notification');
        await settle();
        expect(state(), ChannelState.connected);

        await policy.manager.revokePermission('network.websocket');
        await settle();
        expect(state(), ChannelState.disconnected);
      });
    }
  });

  test('a socket that opens after its channel stopped is closed', () async {
    final sockets = <_Socket>[];
    final second = Completer<HostSocket>();
    var opens = 0;
    final manager = ChannelManager()
      ..capabilitiesSource = (() => RuntimeCapabilities.none.copyWith(
            sockets: _Sockets(() {
              if (++opens == 2) return second.future;
              final socket = _Socket();
              sockets.add(socket);
              return Future.value(socket);
            }),
          ));
    addTearDown(manager.dispose);
    await manager.initChannel(
      'feed',
      ChannelConfig(type: 'client.websocket', autoStart: true, params: {
        'url': 'wss://example.com/feed',
        'reconnectDelay': 1,
      }),
    );
    await sockets.single.incoming.close();
    for (var i = 0; i < 200 && opens < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await manager.stopChannel('feed');
    final late = _Socket();
    second.complete(late);
    await settle();

    expect(late.closed, isTrue);
    expect(manager.isActive('feed'), isFalse);
    expect(manager.getChannelState('feed'), ChannelState.disconnected);
  });
}
