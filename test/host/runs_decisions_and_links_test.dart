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

class Lnk extends Files {
  // only paths listed exist; others: exists false, no resolvedPath
  Lnk(this.where);
  final Map<String, String> where;
  @override
  Future<FileStat> stat(HostRequest r) async {
    final w = where[r.target.path];
    return FileStat(exists: w != null, size: 2, resolvedPath: w);
  }
}
class BadRead extends Store {
  int fails = 1 << 30;
  @override
  Future<String?> read(String k) async {
    if (fails-- > 0) throw StateError('locked');
    return super.read(k);
  }
}
/// A run of a channel and a decision each end when they are ended (08 §8.6,
/// §8.7), whatever is still being awaited; a link leads where it leads
/// (07 §7.3.1).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Store store;
  setUp(() => PermissionStorage.store = store = Store());
  ChannelManager cm(SocketPort s) => ChannelManager()
    ..capabilitiesSource = (() => RuntimeCapabilities(sockets: s));
  ChannelConfig ws([Map<String, dynamic> p = const {}]) => ChannelConfig(
      type: 'client.websocket',
      params: {'url': 'wss://a.com/s', 'reconnectDelay': 20, ...p});
  Socks slow(int d) => Socks((r, n) async { await ms(d); return Sock(); });

  test('a channel stopped while it opens starts again', () async {
    final s = slow(40); final m = cm(s);
    await m.initChannel('c', ws());
    unawaited(m.startChannel('c')); await ms(5);
    await m.stopChannel('c');
    final r = await m.startChannel('c');
    await ms(150);
    expect([r, m.getChannelState('c').name], [null, 'connected']);
  });
  test('a restart while a channel opens leaves one connection', () async {
    final s = slow(40); final m = cm(s);
    final log = <String>[];
    m.onConnect = (_) => log.add('connect');
    m.onDisconnect = (_) => log.add('disconnect');
    m.onData = (_, d) { if (d is Map && d['type'] == 'message') log.add('msg'); };
    await m.initChannel('c', ws());
    unawaited(m.startChannel('c')); await ms(5);
    await m.restartChannel('c');
    await ms(100);
    s.opened.last.incoming.add('hi'); await ms(5);
    expect([log, m.getChannelState('c').name], [['connect', 'msg'], 'connected']);
  });
  test('a restart ends the connection it replaces', () async {
    final m = cm(Socks()); final log = <String>[];
    m.onConnect = (_) => log.add('connect');
    m.onDisconnect = (_) => log.add('disconnect');
    await m.initChannel('c', ws()); await m.startChannel('c');
    await m.restartChannel('c'); await m.stopChannel('c');
    expect(log, ['connect', 'disconnect', 'connect', 'disconnect']);
  });
  for (final cb in ['onError', 'onDisconnect']) {
    test('a stop from $cb outranks restartOnError', () async {
      final s = Socks(); final m = cm(s);
      if (cb == 'onError') m.onError = (c, _) => m.stopChannel(c);
      if (cb == 'onDisconnect') m.onDisconnect = (c) => m.stopChannel(c);
      await m.initChannel('c', ws({'autoReconnect': false, 'restartOnError': true, 'restartDelay': 20, 'heartbeatInterval': 20, 'heartbeatTimeout': 5}));
      await m.startChannel('c'); await ms(200);
      final st = m.getChannelState('c').name; final n = s.requests.length;
      await m.stopChannel('c');
      expect([st, n], ['disconnected', 1]);
    });
  }
  test('a start from onDisconnect takes the place of the restart', () async {
    final s = Socks((r, n) async => Sock()); final m = cm(s); final log = <String>[];
    m.onConnect = (_) => log.add('connect');
    m.onDisconnect = (c) { log.add('disconnect'); if (log.length < 4) m.startChannel(c); };
    await m.initChannel('c', ws({'autoReconnect': false, 'restartOnError': true, 'restartDelay': 40, 'heartbeatInterval': 100, 'heartbeatTimeout': 5}));
    await m.startChannel('c'); await ms(180);
    expect([log, s.requests.length], [['connect', 'disconnect', 'connect'], 2]);
  });
  test('a heartbeat timeout longer than the interval still fires', () async {
    final s = Socks(); final m = cm(s);
    await m.initChannel('c', ws({'heartbeatInterval': 20, 'heartbeatTimeout': 30}));
    await m.startChannel('c'); await ms(300);
    final n = s.requests.length; await m.stopChannel('c');
    expect(n, greaterThan(1));
  });
  test('a page let go ends every channel at once', () async {
    final s = Socks(); final m = cm(s); final got = <String>[];
    m.onData = (c, d) => got.add(c);
    ChannelConfig a() => ChannelConfig(type: 'client.websocket', params: {'url': 'wss://a.com/s'}, autoDispose: true);
    await m.initChannel('a', a()); await m.initChannel('b', a());
    await m.startChannel('a'); await m.startChannel('b');
    s.opened[0].closeDelay = const Duration(milliseconds: 200);
    unawaited(m.disposeAutoChannels()); await ms(50);
    if (!s.opened[1].incoming.isClosed) s.opened[1].incoming.add('x'); await ms(5);
    final r = [m.getChannelState('b').name, got];
    await ms(250);
    expect(r, ['stopped', <String>[]]);
  });
  Map<String, dynamic> doc(Map<String, dynamic> c) => {
    'type': 'page', 'content': {'type': 'text', 'text': 'x'}, 'channels': {'c': {'type': 'client.websocket', ...c}}};
  Future<RuntimeEngine> eng(Map<String, dynamic> d, SocketPort s) async {
    final e = RuntimeEngine();
    e.capabilities = BuiltInPolicy(manager: PermissionManager(null)..trustLevel = TrustLevel.full).over(RuntimeCapabilities(sockets: s));
    await e.initialize(definition: d); await e.markReady(); return e;
  }
  Map<String, dynamic> act(String a) => {'type': 'channel', 'action': 'channel.$a', 'channel': 'c'};
  for (final cb in ['onError', 'onDisconnect']) {
    test('channel.stop in $cb outranks restartOnError in a document', () async {
      final s = Socks();
      final e = await eng(doc({'params': {'url': 'wss://a.com/s', 'autoReconnect': false, 'heartbeatInterval': 20, 'heartbeatTimeout': 5},
        'lifecycle': {'autoStart': true, 'restartOnError': true, 'restartDelay': 20}, cb: act('stop')}), s);
      await ms(200);
      final st = e.channelManager.getChannelState('c').name; final n = s.requests.length;
      await e.destroy();
      expect([st, n], ['disconnected', 1]);
    });
  }
  test('channel.restart works while opening and after a failed close', () async {
    final s = slow(60);
    final e = await eng(doc({'params': {'url': 'wss://a.com/s'}}), s);
    final ctx = e.renderer.createRootContext(null);
    unawaited(e.actionHandler.execute(act('start'), ctx)); await ms(10);
    final r = await e.actionHandler.execute(act('restart'), ctx);
    await ms(150);
    final a = [r.success, e.channelManager.getChannelState('c').name];
    await e.actionHandler.execute(act('stop'), ctx);
    await e.actionHandler.execute(act('start'), ctx);
    s.opened.last.closeError = StateError('gone');
    final r2 = await e.actionHandler.execute(act('restart'), ctx);
    await ms(150);
    final b = [r2.success, e.channelManager.getChannelState('c').name];
    await e.destroy();
    expect([a, b], [[true, 'connected'], [true, 'connected']]);
  });

  test('a revocation while the document closes stops its channels', () async {
    final s = Socks();
    final e = RuntimeEngine();
    final policy = BuiltInPolicy(
        manager: PermissionManager(null)..trustLevel = TrustLevel.full);
    e.capabilities = policy.over(RuntimeCapabilities(sockets: s));
    await e.initialize(definition: doc({
      'params': {'url': 'wss://a.com/s'},
      'lifecycle': {'autoStart': true},
    }));
    await e.markReady();
    await ms(20);
    expect(e.channelManager.getChannelState('c').name, 'connected');
    final held = Completer<void>();
    e.setResourceHandlers(
        onResourceSubscribe: (_, __) {},
        onResourceUnsubscribe: (_) => held.future);
    e.registerResourceSubscription('data://x', 'x');
    final closing = e.destroy();
    await policy.manager.revokePermission('network.websocket');
    await ms(5);
    expect(s.opened.single.closed, isTrue);
    held.complete();
    await closing;
  });

  BuiltInPolicy pol([PermissionsConfig? c]) => BuiltInPolicy(manager: PermissionManager(c)..trustLevel = TrustLevel.full);
  test('what is read while every server is cleared is dropped', () async {
    PermissionStorage.store = store = Store(const Duration(milliseconds: 5));
    final m = PermissionManager(null)..setServerId('A');
    await m.recordDecision('network.http', PermissionDecision.deny(remember: true));
    await m.recordDecision('file.read', PermissionDecision.grant(remember: true));
    final f = PermissionStorage.clearEveryServer();
    m.statusOf('file.read');
    await f; await ms(30);
    expect([store.values, await m.holdsGrant('client.readFile', {'path': '/x'})], [<String, String>{}, false]);
  });
  test("a host that grants as it reopens leaves the person's revocation", () async {
    PermissionManager open() => PermissionManager(null)..setServerId('A')..grant('network.http');
    final m = open(); await m.ready;
    await m.revokePermission('network.http');
    final n = open(); await n.ready; await ms(5);
    expect([m.isRevoked('network.http'), store.values.values.join().contains('revoked')], [true, true]);
  });
  test('an answer lets the request through where the store fails', () async {
    final d = cfg({'file': {'write': {'paths': ['/d']}}});
    HostRequest r() => HostRequest(action: 'client.writeFile', permission: 'file.write', params: {'path': '/d/x', 'content': 'x'}, scope: PermissionScope(declaration: d));
    final out = <String>[];
    for (final st in [Store()..failWrites = true, BadRead()]) {
      PermissionStorage.store = st;
      final p = pol(d)..manager.requestPromptHandler = (_) async => PermissionDecision.grant(remember: true);
      for (var i = 0; i < 2; i++) {
        try { await p.admit(r()); out.add('allowed'); } catch (e) { out.add('$e'); }
      }
    }
    expect(out, everyElement('allowed'));
  });
  test('revoking everything covers what could not be read yet', () async {
    final b = BadRead()..fails = 1;
    PermissionStorage.store = b..values['mcp_permission_decisions'] = jsonEncode({'file.read': PermissionDecision.grant(remember: true).toJson()});
    final m = PermissionManager(null);
    await m.revokeAllPermissions();
    expect(await m.holdsGrant('client.readFile', {'path': '/x'}), false);
  });
  test('the later of a grant and a revocation stands', () async {
    PermissionStorage.store = store = Store(const Duration(milliseconds: 20));
    final m = PermissionManager(null);
    final a = m.recordDecision('network.http', PermissionDecision.grant(remember: true));
    final b = m.revokePermission('network.http');
    await Future.wait([a, b]);
    expect(m.isRevoked('network.http'), true);
  });

  FilePort held(Files f) => (BuiltInPolicy()..manager.trustLevel = TrustLevel.full).over(RuntimeCapabilities(files: f)).files!;
  HostRequest file(String a, String path, List<String> roots, {Map<String, Object?>? params}) => HostRequest(action: a, params: params ?? {'path': path},
      target: HostTarget(path: path), scope: PermissionScope(declaration: cfg({'file': {'read': {'paths': roots}, 'write': {'paths': roots, 'requireConfirmation': false}}})));
  test('a declared directory that is not there yet is followed', () async {
    final f = Lnk({'/tmp': '/private/tmp', '/': '/'});
    expect(await ans(held(f).write(file('client.writeFile', '/tmp/out/a.txt', ['/tmp/out']), Uint8List(0))), 'allowed');
  });
  test('a relative declared directory that is not there yet is followed', () async {
    final f = Lnk({'data': '/w/app/data'});
    expect(await ans(held(f).write(file('client.writeFile', './data/out/a.txt', ['./data/out']), Uint8List(0))), 'allowed');
  });
  test('every path is admitted under *, beside another path as alone', () async {
    final f = Files()..links = {'/data/l': '/mnt/x'};
    expect(await ans(held(f).read(file('client.readFile', '/data/l', ['*', '/data']))), 'allowed');
  });
  test('a place the person chose is theirs', () async {
    final f = Files()..links = {'/data/l/x': '/mnt/x'};
    final p = held(f);
    expect([
      await ans(p.write(file('client.saveFile', '/mnt/x', ['/data'], params: {'content': ''}), Uint8List(0))),
      await ans(p.write(file('client.saveFile', '/data/l/x', ['/data'], params: {'content': ''}), Uint8List(0)))],
      ['allowed', 'allowed']);
  });
  test('a workspace write makes the directories it needs', () async {
    final f = Lnk({'/ws': '/ws', '/ws/sub': '/ws/sub', '/': '/'});
    final parts = BuiltInPolicy(manager: PermissionManager(null)..trustLevel = TrustLevel.full);
    final d = cfg({'file': {'write': {'paths': ['/ws/out'], 'requireConfirmation': false}}});
    final r = ClientResourceResolver(files: parts.over(RuntimeCapabilities(files: f)).files, scope: DocumentScope.application(declaration: d))..workingDirectory = '/ws';
    final w = await r.write('client://workspace/out/n/a.txt', 'x');
    expect([w.success, w.error], [true, null]);
  });
  test('a link is held to the declared extensions', () async {
    final files = Files()..links = {'/data/l.txt': '/data/keys.pem'};
    final d = cfg({'file': {'read': {'paths': ['/data'], 'extensions': ['txt']}}});
    final f = (BuiltInPolicy()..manager.trustLevel = TrustLevel.full).over(RuntimeCapabilities(files: files)).files!;
    expect(await ans(f.read(HostRequest(action: 'client.readFile', params: {'path': '/data/l.txt'},
      target: const HostTarget(path: '/data/l.txt'), scope: PermissionScope(declaration: d)))), 'PERMISSION_DENIED');
  });
  for (final slowKeys in [false, true]) {
    test('an action weighed while clearing keeps nothing, slowKeys=$slowKeys', () async {
      PermissionStorage.store = store = slowKeys ? SlowKeys() : Store(const Duration(milliseconds: 5));
      final m = PermissionManager(null)..setServerId('A');
      await m.recordDecision('file.read', PermissionDecision.grant(remember: true));
      final f = PermissionStorage.clearEveryServer();
      final during = m.holdsGrant('client.readFile', {'path': '/x'});
      await f; await during; await ms(30);
      expect([store.values, await m.holdsGrant('client.readFile', {'path': '/x'})], [<String, String>{}, false]);
    });
  }
  test('a start stopped while the person is asked does not hold the next', () async {
    final p = BuiltInPolicy(manager: PermissionManager(null)..trustLevel = TrustLevel.full);
    await p.manager.revokePermission('network.websocket');
    final first = Completer<PermissionDecision?>(); var asked = 0;
    p.manager.requestPromptHandler = (_) => asked++ == 0 ? first.future : Future.value(PermissionDecision.grantOnce());
    final s = Socks();
    final m = ChannelManager()..capabilitiesSource = (() => p.over(RuntimeCapabilities(sockets: s)));
    await m.initChannel('c', ChannelConfig(type: 'client.websocket', params: {'url': 'wss://a.com/s'}));
    unawaited(m.startChannel('c')); await ms(5);
    await m.stopChannel('c');
    final running = m.isRunning('c');
    final again = m.startChannel('c'); await ms(5);
    first.complete(PermissionDecision.grantOnce());
    await again; await ms(30);
    final st = m.getChannelState('c').name; await m.stopChannel('c');
    expect([running, st], [false, 'connected']);
  });
}
class SlowKeys extends Store {
  @override
  Future<Iterable<String>> keys() async { final k = values.keys.toList(); await ms(5); return k; }
}
