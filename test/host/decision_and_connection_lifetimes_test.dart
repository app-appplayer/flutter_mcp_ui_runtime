import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/host/document_scope.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/client_resources/client_resource_resolver.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/runtime_engine.dart';
import 'package:flutter_test/flutter_test.dart';

class Sock implements HostSocket {
  final incoming = StreamController<Object?>();
  bool closed = false;
  Object? closeError;
  Duration closeDelay = Duration.zero;
  @override
  Stream<Object?> get messages => incoming.stream;
  @override
  void add(Object? message) {}
  @override
  Future<void> close([int? code, String? reason]) async {
    if (closeDelay != Duration.zero) await Future<void>.delayed(closeDelay);
    if (closeError != null) throw closeError!;
    closed = true;
    if (!incoming.isClosed) unawaited(incoming.close());
  }
  @override
  int? get closeCode => 1000;
  @override
  String? get closeReason => null;
}

class Socks implements SocketPort {
  Socks([this.onOpen]);
  Future<HostSocket> Function(HostRequest r, int n)? onOpen;
  final opened = <Sock>[];
  final requests = <HostRequest>[];
  @override
  Future<HostSocket> open(HostRequest request,
      {List<String>? protocols, Map<String, String>? headers}) async {
    requests.add(request);
    if (onOpen != null) {
      final s = await onOpen!(request, requests.length);
      opened.add(s as Sock);
      return s;
    }
    final s = Sock();
    opened.add(s);
    return s;
  }
}

class Files implements FilePort {
  final ops = <String>[];
  Map<String, String> links = {};
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
  @override
  Future<FileStat> stat(HostRequest r) async {
    ops.add('stat ${r.target.path}');
    return FileStat(
        exists: true, size: 2, resolvedPath: links[r.target.path] ?? r.target.path);
  }
  @override
  Future<Uint8List> read(HostRequest r, {int offset = 0, int? length}) async {
    ops.add('read ${r.target.path}');
    return Uint8List.fromList(utf8.encode('ok'));
  }
  @override
  Future<void> write(HostRequest r, Uint8List b,
      {bool append = false, bool createDirectory = true}) async {
    ops.add('write ${links[r.target.path] ?? r.target.path}');
  }
}

class Store implements DecisionStore {
  Store([this.delay = Duration.zero]);
  Duration delay;
  bool failWrites = false;
  final values = <String, String>{};
  Future<void> w() => delay == Duration.zero
      ? Future<void>.value()
      : Future<void>.delayed(delay);
  @override
  Future<String?> read(String k) async {
    final v = values[k];
    await w();
    return v;
  }
  @override
  Future<void> write(String k, String v) async {
    await w();
    if (failWrites) throw StateError('disk full');
    values[k] = v;
  }
  @override
  Future<void> remove(String k) async {
    await w();
    values.remove(k);
  }
  @override
  Future<Iterable<String>> keys() async => values.keys.toList();
}

Future<void> ms(int n) => Future<void>.delayed(Duration(milliseconds: n));
PermissionsConfig cfg(Map<String, dynamic> j) => PermissionsConfig.fromJson(j);
final http = cfg({'network.http': {'allowedDomains': ['a.com', 'b.com']}});
HostRequest httpReq(String host, {String? server, PermissionsConfig? d, Map<String, Object?>? origin}) =>
    HostRequest(
        action: 'client.httpRequest',
        permission: 'network.http',
        params: {'url': 'https://$host/x'},
        scope: PermissionScope(serverId: server, declaration: d ?? http, origin: origin));
Future<String> ans(Future<void> f) async {
  try {
    await f;
    return 'allowed';
  } on HostError catch (e) {
    return e.code;
  }
}

/// How long decisions, revocations and connections stand (08 §8.4.4, §8.6,
/// §8.7): each outlives what is awaited beside it — a slow store, a socket
/// that does not close, a question still open.
///
/// A store whose first read fails.
class FlakyStore extends Store {
  int reads = 0;
  @override
  Future<String?> read(String k) async {
    if (reads++ == 0) throw StateError('locked');
    return super.read(k);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Store store;
  setUp(() => PermissionStorage.store = store = Store());

  ChannelManager cm(SocketPort s) => ChannelManager()
    ..capabilitiesSource = (() => RuntimeCapabilities(sockets: s));
  ChannelConfig ws([Map<String, dynamic> p = const {}]) => ChannelConfig(
      type: 'client.websocket',
      params: {'url': 'wss://a.com/s', 'reconnectDelay': 20, ...p});

  group('a socket', () {
    test('one that fell silent is closed', () async {
      final s = Socks();
      final m = cm(s);
      await m.initChannel('c', ws({'heartbeatInterval': 20, 'heartbeatTimeout': 10}));
      await m.startChannel('c');
      for (var i = 0; i < 100 && s.opened.length < 2; i++) {
        await ms(10);
      }
      expect(s.opened.length, greaterThan(1));
      await m.stopChannel('c');
      expect(s.opened.map((x) => x.closed).toList(), everyElement(isTrue));
    });
    test('one let go does not end the one that replaced it', () async {
      final s = Socks();
      final m = cm(s);
      final log = <String>[];
      m.onConnect = (_) => log.add('connect');
      m.onDisconnect = (_) => log.add('disconnect');
      var pong = false;
      s.onOpen = (r, n) async {
        if (n > 1) pong = true;
        return Sock();
      };
      await m.initChannel('c', ws({'heartbeatInterval': 40, 'heartbeatTimeout': 10}));
      await m.startChannel('c');
      while (!pong) {
        await ms(2);
      }
      await ms(5);
      final at = s.opened.length;
      expect(m.getChannelState('c'), ChannelState.connected);
      unawaited(s.opened.first.incoming.close());
      await ms(5);
      final state = m.getChannelState('c');
      await ms(25);
      final opens = s.opened.length;
      await m.stopChannel('c');
      expect([state, opens - at, log.take(2).toList()],
          [ChannelState.connected, 0, ['connect', 'disconnect']]);
    });
    test('connects and disconnects are those of real connections', () async {
      final s = Socks();
      s.onOpen = (r, n) async => n == 1 ? Sock() : throw StateError('down');
      final m = cm(s);
      final log = <String>[];
      m.onConnect = (_) => log.add('connect');
      m.onDisconnect = (_) => log.add('disconnect');
      await m.initChannel('c', ws({'heartbeatInterval': 20, 'heartbeatTimeout': 10, 'maxReconnectAttempts': 2}));
      await m.startChannel('c');
      await ms(200);
      final st = m.getChannelState('c');
      final act = m.isActive('c');
      await m.stopChannel('c');
      expect([log, st, act], [['connect', 'disconnect'], ChannelState.disconnected, false]);
    });
    test('an attempt that fails leaves the channel reconnecting', () async {
      final s = Socks();
      s.onOpen = (r, n) async => n == 1 ? Sock() : throw StateError('down');
      final m = cm(s);
      await m.initChannel('c', ws({'reconnectDelay': 40}));
      await m.startChannel('c');
      await s.opened.first.close();
      await ms(10);
      final a = m.getChannelState('c');
      await ms(50); // first retry failed, second scheduled
      final b = m.getChannelState('c');
      final running = m.isRunning('c');
      final n = s.requests.length;
      await ms(100);
      final more = s.requests.length > n;
      await m.stopChannel('c');
      expect([a.name, b.name, running, more], ['reconnecting', 'reconnecting', true, true]);
    });
    test('one that does not close keeps no other open under a revocation', () async {
      final s = Socks();
      final m = cm(s);
      final off = <String>[];
      m.onDisconnect = off.add;
      await m.initChannel('a', ws());
      await m.initChannel('b', ws());
      await m.startChannel('a');
      await m.startChannel('b');
      s.opened.first.closeError = StateError('already gone');
      m.runs.endRevoked(const PermissionRevoked('network.websocket'));
      await ms(20);
      expect([m.getChannelState('a').name, m.getChannelState('b').name, off, s.opened[1].closed],
          ['disconnected', 'disconnected', ['a', 'b'], true]);
    });
    test('one slow to close delays no other', () async {
      final s = Socks();
      final m = cm(s);
      await m.initChannel('a', ws());
      await m.initChannel('b', ws());
      await m.startChannel('a');
      await m.startChannel('b');
      s.opened.first.closeDelay = const Duration(milliseconds: 300);
      m.runs.endRevoked(const PermissionRevoked('network.websocket'));
      await ms(50);
      final st = [m.getChannelState('a').name, m.getChannelState('b').name];
      await ms(400);
      expect(st, ['disconnected', 'disconnected']);
    });
    test("a reconnection is the page's request as the start was", () async {
      final s = Socks();
      final m = cm(s);
      await m.initChannel('c', ws());
      m.startsFrom('c', scope: DocumentScope.none.page(route: '/live'));
      await m.startChannel('c');
      await s.opened.first.close();
      await ms(60);
      await m.stopChannel('c');
      expect(s.requests.map((r) => r.scope.page).toList(), ['/live', '/live']);
    });
    test('a channel stopped while it waits for its restart disconnected once', () async {
      final s = Socks();
      final m = cm(s);
      final log = <String>[];
      m.onConnect = (_) => log.add('connect');
      m.onDisconnect = (_) => log.add('disconnect');
      await m.initChannel('c', ws({'autoReconnect': false, 'restartOnError': true, 'restartDelay': 500, 'heartbeatInterval': 20, 'heartbeatTimeout': 10}));
      await m.startChannel('c');
      await ms(60);
      await m.stopChannel('c');
      expect(log, ['connect', 'disconnect']);
    });
    test('a stop during a restart wins', () async {
      final s = Socks();
      final m = cm(s);
      await m.initChannel('c', ws());
      await m.startChannel('c');
      s.opened.first.closeDelay = const Duration(milliseconds: 30);
      final r = m.restartChannel('c');
      await ms(5);
      await m.stopChannel('c');
      await r;
      await ms(20);
      final st = m.getChannelState('c').name;
      await m.stopChannel('c');
      expect(st, 'disconnected');
    });
    test('a channel that never connected has no disconnect', () async {
      final s = Socks();
      s.onOpen = (r, n) async => throw StateError('down');
      final m = cm(s);
      final log = <String>[];
      m.onDisconnect = (_) => log.add('disconnect');
      await m.initChannel('c', ws({'reconnectDelay': 100}));
      await m.startChannel('c');
      await ms(20);
      final st = m.getChannelState('c').name;
      await m.stopChannel('c');
      expect([st, log], ['reconnecting', <String>[]]);
    });
  });

  group('a decision', () {
    BuiltInPolicy pol([PermissionsConfig? c]) =>
        BuiltInPolicy(manager: PermissionManager(c)..trustLevel = TrustLevel.full);

    test("revoking everything revokes the host's grant whole", () async {
      final p = pol();
      final m = p.manager;
      m.grant('network.http');
      await m.recordDecision('network.http', PermissionDecision.grant(remember: true, scope: 'a.com'));
      await m.revokeAllPermissions();
      expect([await ans(p.admit(httpReq('a.com'))), await ans(p.admit(httpReq('b.com'))), m.isGranted('network.http')],
          ['PERMISSION_DENIED', 'PERMISSION_DENIED', false]);
    });
    test('a revocation is stored for the server it was made for', () async {
      PermissionStorage.store = store = Store(const Duration(milliseconds: 5));
      final m = PermissionManager(null)..setServerId('A');
      final f = m.revokePermission('network.http');
      m.setServerId('B');
      await f;
      expect(store.values.keys.toList(), ['mcp_permission_A_decisions']);
    });
    test('a store that fails leaves none of the revoked standing', () async {
      final p = pol();
      p.manager..grant('network.http')..grant('file.write');
      await p.manager.inServer('A', () => p.manager.ready);
      store.failWrites = true;
      final r = HostRequest(action: 'permission', scope: const PermissionScope(serverId: 'A'));
      try {
        await p.revoke(r, ['network.http', 'file.write']);
      } catch (_) {}
      expect(p.manager.inServer('A', () => [p.manager.isRevoked('network.http'), p.manager.isRevoked('file.write')]),
          [true, true]);
    });
    test('a grant that follows a revocation is stored after it', () async {
      PermissionStorage.store = store = Store(const Duration(milliseconds: 5));
      final m = PermissionManager(null)..trustLevel = TrustLevel.full;
      await m.ready;
      final f = m.revokePermission('network.http');
      await m.recordDecision('network.http', PermissionDecision.grant(remember: true));
      final mem = m.isRevoked('network.http');
      await f;
      await ms(50);
      final disk = jsonDecode(store.values.values.first) as Map;
      expect([mem, disk['network.http']['granted']], [false, true]);
    });
    test('a refusal to be remembered answers for a revoked permission', () async {
      final p = pol();
      await p.manager.revokePermission('network.http');
      var asked = 0;
      p.manager.requestPromptHandler = (_) async {
        asked++;
        return PermissionDecision.deny(remember: true);
      };
      await ans(p.admit(httpReq('a.com')));
      await ans(p.admit(httpReq('a.com')));
      expect(asked, 1);
    });
    test('clearing every server outlasts a write under way', () async {
      PermissionStorage.store = store = Store(const Duration(milliseconds: 10));
      final m = PermissionManager(null);
      await m.recordDecision('network.http', PermissionDecision.grant(remember: true));
      final w = m.recordDecision('file.read', PermissionDecision.grant(remember: true));
      await ms(3);
      await PermissionStorage.clearEveryServer();
      await w;
      expect(store.values, isEmpty);
    });
    test('an embedded view is refused, not asked, under a stored revocation', () async {
      store.values['mcp_permission_A_decisions'] =
          jsonEncode({'network.http': PermissionDecision.revoke().toJson()});
      final p = pol()..manager.grant('network.http');
      var asked = 0;
      p.manager.requestPromptHandler = (_) async {
        asked++;
        return PermissionDecision.deny();
      };
      final o = {'serverId': 'dev'};
      final first = await ans(p.admit(httpReq('a.com', server: 'A', origin: o)));
      final a1 = asked;
      await ans(p.admit(httpReq('a.com', server: 'A', origin: o)));
      expect([first, a1, asked], ['PERMISSION_DENIED', 0, 0]);
    });
    test("the host's grant leaves an earlier session's revocation, read or not", () async {
      Future<bool> run(bool loadFirst) async {
        PermissionStorage.store = Store()
          ..values['mcp_permission_decisions'] =
              jsonEncode({'network.http': PermissionDecision.revoke().toJson()});
        final m = PermissionManager(null);
        if (loadFirst) await m.ready;
        m.grant('network.http');
        await m.ready;
        return m.isRevoked('network.http');
      }
      expect([await run(false), await run(true)], [true, true]);
    });
    test('every upfront category is asked for before an action under one', () async {
      final d = PermissionsConfig.fromJson({
        'file': {'read': {'paths': ['/d'], 'requireConfirmation': true, 'requestTiming': 'upfront'},
          'write': {'paths': ['/d'], 'requestTiming': 'upfront'}},
      });
      final p = pol(d);
      final order = <String>[];
      final gate = Completer<void>();
      p.manager.requestPromptHandler = (r) async {
        order.add('${r.action}:${r.permission}');
        if (order.length == 1) await gate.future;
        return PermissionDecision.grantOnce();
      };
      p.pageOpened(HostRequest(action: 'page.open', scope: PermissionScope(serverId: 'A', declaration: d)));
      final act = ans(p.admit(HostRequest(action: 'client.writeFile', permission: 'file.write',
          params: {'path': '/d/x', 'content': 'x'}, scope: PermissionScope(serverId: 'A', declaration: d))));
      await ms(20);
      gate.complete();
      await act;
      await ms(20);
      expect(order, ['page.open:file.read', 'page.open:file.write']);
    });
    test('a revocation for one target ends nothing on another', () async {
      final p = pol();
      final done = Completer<int>();
      final f = p.guarded<int>(httpReq('b.com'), () => done.future);
      final out = f.then<Object>((v) => v, onError: (Object e) => (e as HostError).code);
      await ms(5);
      await p.manager.revokePermission('network.http', scope: 'a.com');
      done.complete(1);
      expect(await out, 1);
    });
    test('an upfront category is asked for again after everything is revoked', () async {
      final d = PermissionsConfig.fromJson({'file': {'read': {'paths': ['/d'], 'requireConfirmation': true, 'requestTiming': 'upfront'}}});
      Future<int> run(Future<void> Function(PermissionManager) revoke) async {
        PermissionStorage.store = Store();
        final p = pol(d);
        var asked = 0;
        p.manager.requestPromptHandler = (r) async {
          asked++;
          return PermissionDecision.grant(remember: true);
        };
        final r = HostRequest(action: 'page.open', scope: PermissionScope(declaration: d));
        p.pageOpened(r);
        await ms(5);
        await revoke(p.manager);
        p.pageOpened(r);
        await ms(5);
        return asked;
      }
      expect([await run((m) => m.revokePermission('file.read')), await run((m) => m.revokeAllPermissions())], [2, 2]);
    });
    test('revoking everything holds where the store fails', () async {
      final m = PermissionManager(null);
      await m.recordDecision('network.http', PermissionDecision.grant(remember: true));
      await m.recordDecision('file.read', PermissionDecision.grant(remember: true));
      store.failWrites = true;
      try { await m.revokeAllPermissions(); } catch (_) {}
      expect([m.isRevoked('network.http'), m.isRevoked('file.read')], [true, true]);
    });
    test('no grant is held under a revocation', () async {
      final m = PermissionManager(null)..grant('network.http');
      await m.revokePermission('network.http');
      expect(await m.holdsGrant('client.httpRequest', {'url': 'https://a.com'}), false);
    });
    test('revoking everything is for the server it was asked for', () async {
      PermissionStorage.store = store = Store(const Duration(milliseconds: 5));
      final m = PermissionManager(null)..setServerId('A');
      await m.recordDecision('network.http', PermissionDecision.grant(remember: true));
      await m.recordDecision('file.read', PermissionDecision.grant(remember: true));
      final f = m.revokeAllPermissions();
      await ms(2);
      m.setServerId('B');
      await f;
      expect(m.inServer('A', () => [m.isRevoked('network.http'), m.isRevoked('file.read')]), [true, true]);
    });
  });

  group('a store that cannot be read', () {
    test('has the person asked, and is read again by the next request',
        () async {
      PermissionStorage.store = FlakyStore()
        ..values['mcp_permission_decisions'] =
            jsonEncode({'network.http': PermissionDecision.revoke().toJson()});
      final p = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.full
        ..manager.grant('network.http');
      p.manager.statusRevision
          .addListener(() => p.manager.statusOf('network.http'));
      var asked = 0;
      p.manager.requestPromptHandler = (_) async {
        asked++;
        return PermissionDecision.grantOnce();
      };
      expect(await ans(p.admit(httpReq('a.com'))), 'allowed');
      expect(asked, 1);
      expect(p.manager.statusOf('network.http'), 'pending');
      await ans(p.admit(httpReq('a.com')));
      expect(asked, 2);
      expect(p.manager.statusOf('network.http', page: http), 'revoked');
    });
  });

  test('two windows that each ask for the other\'s category both answer',
      () async {
    final d = cfg({
      'file': {
        'read': {'paths': ['/d'], 'requireConfirmation': true},
        'write': {'paths': ['/d']},
      },
    });
    final m = PermissionManager(d)..trustLevel = TrustLevel.full;
    Future<PermissionCheckResult> act(String type) => m.checkAndPrompt(
        context: null, actionType: type, params: {'path': '/d/a', 'content': ''});
    var depth = 0;
    m.requestPromptHandler = (r) async {
      if (depth++ < 2) {
        await ms(5);
        await act(depth.isOdd ? 'client.writeFile' : 'client.readFile');
      }
      return PermissionDecision.grantOnce();
    };
    final both = await Future.wait(
            [act('client.readFile'), act('client.writeFile')])
        .timeout(const Duration(seconds: 2));
    expect(both.every((result) => result.allowed), isTrue);
  });

  group('a link', () {
    final d = cfg({
      'file': {
        'read': {'paths': ['/data']},
        'write': {'paths': ['/data'], 'requireConfirmation': false},
      },
    });
    HostRequest file(String action, String path) => HostRequest(
        action: action,
        params: {'path': path},
        target: HostTarget(path: path),
        scope: PermissionScope(declaration: d));
    FilePort held(Files files) => (BuiltInPolicy()
          ..manager.trustLevel = TrustLevel.full)
        .over(RuntimeCapabilities(files: files))
        .files!;

    test('holds a client action as it holds a reference', () async {
      final files = Files()
        ..links = {'/data/l': '/etc/passwd', '/data/in': '/data/x'};
      final parts = held(files);
      expect(await ans(parts.read(file('client.readFile', '/data/l'))),
          'PERMISSION_DENIED');
      expect(
          await ans(parts.write(
              file('client.writeFile', '/data/l'), Uint8List(0))),
          'PERMISSION_DENIED');
      expect(await ans(parts.read(file('client.readFile', '/data/in'))),
          'allowed');
    });

    test('that the declared directory is itself reached through admits it',
        () async {
      final files = Files()
        ..links = {'/data': '/private/data', '/data/a': '/private/data/a'};
      expect(await ans(held(files).read(file('client.readFile', '/data/a'))),
          'allowed');
    });

    test('a temp write does not follow a link out of the directory', () async {
      final files = Files()..links = {'/tmp/mcp_x': '/etc/target'};
      final p = BuiltInPolicy(manager: PermissionManager(null)..trustLevel = TrustLevel.untrusted);
      final parts = p.over(RuntimeCapabilities(files: files));
      final r = ClientResourceResolver(files: parts.files)..tempDirectory = '/tmp';
      final read = await r.resolve('client://temp/x');
      final write = await r.write('client://temp/x', 'evil');
      expect([read.success, write.success, files.ops.where((o) => o.startsWith('write'))], [false, false, isEmpty]);
    });
    test('a file whose link leads out of the declared paths is refused', () async {
      final files = Files()..links = {'/data/l.txt': '/etc/passwd.txt'};
      final d = PermissionsConfig.fromJson({'file': {'read': {'paths': ['/data']}}});
      final p = BuiltInPolicy(manager: PermissionManager(d)..trustLevel = TrustLevel.full);
      final parts = p.over(RuntimeCapabilities(files: files));
      final r = ClientResourceResolver(files: parts.files, scope: DocumentScope.application(declaration: d));
      final res = await r.resolve('client://file//data/l.txt');
      expect([res.success, files.ops], [false, isNot(contains('read /etc/passwd.txt'))]);
    });
  });

  group('a document', () {
    Map<String, dynamic> page() => {
          'type': 'page',
          'content': {'type': 'text', 'text': 'x'},
          'channels': {
            'c': {'type': 'client.websocket', 'params': {'url': 'wss://a.com/s'}, 'lifecycle': {'autoStart': true}},
          },
        };
    test('a runtime that names no server ignores the revocation of another', () async {
      final p = BuiltInPolicy(manager: PermissionManager(null)..trustLevel = TrustLevel.full);
      p.manager.setServerId('A');
      final e = RuntimeEngine();
      e.capabilities = p.over(RuntimeCapabilities(sockets: Socks()));
      await e.initialize(definition: page());
      await e.markReady();
      await ms(20);
      final before = e.channelManager.getChannelState('c').name;
      await p.manager.inServer('B', () => p.manager.revokePermission('network.websocket'));
      await ms(20);
      final after = e.channelManager.getChannelState('c').name;
      await e.destroy();
      expect([before, after], ['connected', 'connected']);
    });
    test('a revocation while the document opens stops its channels', () async {
      final p = BuiltInPolicy(manager: PermissionManager(null)..trustLevel = TrustLevel.full);
      final gate = Completer<void>();
      final socks = Socks();
      socks.onOpen = (r, n) async {
        if (n == 2) await gate.future;
        return Sock();
      };
      final e = RuntimeEngine();
      e.capabilities = p.over(RuntimeCapabilities(sockets: socks));
      final d = page();
      (d['channels'] as Map)['d'] = {'type': 'client.websocket', 'params': {'url': 'wss://b.com/s'}, 'lifecycle': {'autoStart': true}};
      await e.initialize(definition: d);
      final init = e.markReady();
      await ms(50);
      final before = e.channelManager.getChannelState('c').name;
      await p.manager.revokePermission('network.websocket');
      await ms(20);
      gate.complete();
      await init;
      await ms(20);
      final after = [e.channelManager.getChannelState('c').name, e.channelManager.getChannelState('d').name];
      await e.destroy();
      expect([before, after], ['connected', ['disconnected', 'disconnected']]);
    });
  });
}
