import 'dart:async';
import 'package:flutter_mcp_ui_runtime/src/actions/action_result.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_parts.dart';
import 'package:flutter_test/flutter_test.dart';
export 'dart:async';
export 'package:flutter_mcp_ui_runtime/src/actions/action_result.dart';
export 'package:flutter/material.dart' hide NotificationListener;
export 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
export 'package:flutter_mcp_ui_runtime/src/host/host_parts.dart';
export 'package:flutter_test/flutter_test.dart';

/// What reached the host, in order.
final log = <String>[];

class FSock implements HostSocket {
  final c = StreamController<Object?>();
  final sent = <Object?>[];
  int? code;

  /// Whether the peer never answers the close.
  bool silent = false;
  @override
  Stream<Object?> get messages => c.stream;
  @override
  void add(Object? m) => sent.add(m);
  @override
  Future<void> close([int? a, String? r]) async {
    if (silent) return Completer<void>().future;
    if (!c.isClosed) unawaited(c.close());
  }

  @override
  int? get closeCode => code;
  @override
  String? get closeReason => null;
}

class FSockets implements SocketPort {
  final socks = <FSock>[];
  final reqs = <HostRequest>[];
  List<String>? protocols;
  Map<String, String>? headers;
  Object? fail;
  @override
  Future<HostSocket> open(HostRequest r,
      {List<String>? protocols, Map<String, String>? headers}) async {
    reqs.add(r);
    log.add('open ${r.target.uri}');
    this.protocols = protocols;
    this.headers = headers;
    if (fail != null) throw fail!;
    final s = FSock();
    socks.add(s);
    return s;
  }
}

class FFiles implements FilePort {
  final reqs = <HostRequest>[];
  final streams = <String, StreamController<FileChange>>{};
  int opens = 0, closes = 0;
  Object? fail;
  bool hang = false, closeHangs = false;
  @override
  Future<HostStream<FileChange>> watch(HostRequest r,
      {bool recursive = false}) async {
    opens++;
    reqs.add(r);
    log.add('watch ${r.target.path}');
    if (hang) await Completer<void>().future;
    if (fail != null) throw fail!;
    final c = StreamController<FileChange>.broadcast();
    streams[r.target.path!] = c;
    return HostStream(c.stream, () async {
      closes++;
      if (closeHangs) await Completer<void>().future;
    });
  }

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #stat) return Future.value(const FileStat(exists: true, size: 1));
    if (i.memberName == #read) {
      final r = i.positionalArguments[0] as HostRequest;
      log.add('read ${r.target.path} decl=${r.scope.declaration?.fileRead != null} page=${r.scope.page} v=${r.scope.dslVersion}');
      return Future<Never>.error(const HostError('NOT_FOUND', 'x'));
    }
    return super.noSuchMethod(i);
  }
}

class FFacts implements DeviceFactsPort {
  StreamController<Map<String, Object?>>? c;
  List<String>? metrics;
  Duration? interval;
  @override
  Future<HostStream<Map<String, Object?>>> monitor(
      HostRequest r, List<String> m, Duration i) async {
    metrics = m;
    interval = i;
    c = StreamController<Map<String, Object?>>.broadcast();
    return HostStream(c!.stream, () async {});
  }

  @override
  Object? fact(String n, PermissionScope s) => null;
  @override
  Listenable? get changes => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FPerm implements PermissionPort {
  final n = ValueNotifier(0);
  final rev = StreamController<PermissionRevoked>.broadcast(sync: true);
  String status = 'pending';
  @override
  String statusOf(String p, PermissionScope s) =>
      s.declaration == null ? 'unavailable' : status;
  @override
  Listenable get changes => n;
  @override
  Stream<PermissionRevoked> get revocations => rev.stream;
  @override
  Future<void> revoke(HostRequest r, List<String> p) async {
    for (final x in p) {
      rev.add(PermissionRevoked(x));
    }
  }

  @override
  Future<void> request(HostRequest r, List<String> p) async {}
  @override
  void pageOpened(HostRequest r) => log.add('pageOpened');
}

/// A document running in a runtime whose host parts are the fakes above.
class H {
  final sockets = FSockets();
  final files = FFiles();
  final facts = FFacts();
  final perm = FPerm();
  final rt = MCPUIRuntime(enableDebugMode: false);
  late WidgetTester t;
  RuntimeCapabilities caps() => RuntimeCapabilities(
      sockets: sockets, files: files, deviceFacts: facts, permissions: perm);

  Future<void> open(WidgetTester tester, Map<String, dynamic> def,
      {Map<String, Map<String, dynamic>>? pages, RuntimeCapabilities? c}) async {
    t = tester;
    log.clear();
    rt.engine.capabilities = c ?? caps();
    await tester.runAsync(() => rt
        .initialize(def, pageLoader: pages == null ? null : (u) async => pages[u]!)
        .timeout(const Duration(seconds: 2)));
    await tester.pumpWidget(MaterialApp(home: rt.buildUI()));
    await settle();
  }

  Future<void> settle([int ms = 40]) async {
    for (var i = 0; i < 4; i++) {
      await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms ~/ 4 + 1)));
      await t.pump(const Duration(milliseconds: 400));
    }
  }

  Future<ActionResult> act(Map<String, dynamic> a) async {
    late ActionResult r;
    await t.runAsync(() async {
      r = await rt.engine.actionHandler
          .execute(a, rt.engine.renderer.createRootContext(null))
          .timeout(const Duration(seconds: 2));
    });
    await settle();
    return r;
  }

  Future<void> go(String a, [String? r]) async {
    unawaited(rt.engine.actionHandler.execute(
        {'type': 'navigation', 'action': a, if (r != null) 'route': r},
        rt.engine.renderer.createRootContext(null)));
    await settle(80);
    await settle(80);
  }

  List<String?> texts() => t
      .widgetList<Text>(find.byType(Text, skipOffstage: false))
      .map((x) => x.data)
      .toList();
  dynamic st(String k) => rt.stateManager.get<dynamic>(k);
  Future<void> end() async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => rt.destroy().timeout(const Duration(seconds: 2)));
    await t.pump(const Duration(seconds: 1));
  }
}

Map<String, dynamic> txt(String s) => {'type': 'text', 'content': s};
Map<String, dynamic> col(List<Map<String, dynamic>> c) =>
    {'type': 'linear', 'direction': 'vertical', 'children': c};
Map<String, dynamic> set_(String b, Object? v) =>
    {'type': 'state', 'action': 'set', 'binding': b, 'value': v};
Map<String, dynamic> append(String b, Object? v) =>
    {'type': 'state', 'action': 'append', 'binding': b, 'value': v};
Map<String, dynamic> page(Map<String, dynamic> ch, List<Map<String, dynamic>> c,
        {String v = '1.5', Map<String, dynamic>? state, Map<String, dynamic>? more}) =>
    {
      'type': 'page',
      'version': v,
      'title': 'P',
      if (ch.isNotEmpty) 'channels': ch,
      if (state != null) 'state': {'initial': state},
      'content': col(c),
      ...?more,
    };

Map<String, dynamic> app(List<String> routes,
        {Map<String, dynamic>? channels,
        Map<String, dynamic>? more,
        String v = '1.5'}) =>
    {
      'type': 'application',
      'title': 'A',
      'version': v,
      'initialRoute': routes.first,
      'routes': {for (final r in routes) r: 'ui:/$r'},
      if (channels != null) 'channels': channels,
      ...?more,
    };
const auto = {'autoStart': true};
Map<String, dynamic> ws(String host,
        {Map<String, dynamic> life = auto, Map<String, dynamic>? more}) =>
    {
      'type': 'client.websocket',
      'url': 'wss://$host.example/x',
      'lifecycle': life,
      ...?more,
    };
Map<String, dynamic> fw(String path,
        {Map<String, dynamic> life = auto, Map<String, dynamic>? more}) =>
    {
      'type': 'client.watchFile',
      'params': {'path': path},
      'lifecycle': life,
      ...?more,
    };
Map<String, dynamic> stream(String uri,
        {Map<String, dynamic> life = const {}, Map<String, dynamic>? more}) =>
    {
      'type': 'client.mcpStream',
      'params': {'uri': uri},
      'lifecycle': life,
      ...?more,
    };
Map<String, dynamic> ev(String b, [String v = '{{event}}']) => append(b, v);
Map<String, dynamic> chan(String op, String name,
        [Map<String, dynamic>? more]) =>
    {'type': 'channel', 'action': op, 'channel': name, ...?more};
Map<String, dynamic> button(String label, Map<String, dynamic> click) =>
    {'type': 'button', 'label': label, 'click': click};
String stateOf(H h, String c) => h.rt.channelManager!.getChannelState(c).name;

/// A document test that ends its runtime.
void documentTest(String name, Future<void> Function(WidgetTester, H) body) =>
    testWidgets(name, (tester) async {
      final h = H();
      await body(tester, h);
      await h.end();
    });
