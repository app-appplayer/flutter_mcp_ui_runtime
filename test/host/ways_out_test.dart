// Every way from a document to the host, held to the same rules: whose call
// it is, what stands where the host has no part, what a refusal and a
// failure without a code come back as, and that the host hears of it once.
// A new way out is a row.

import 'dart:async';

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show PermissionsConfig;
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/host/document_scope.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/action_bench.dart';

/// A part of any kind that keeps the requests put to it and fails each.
class _Part
    implements
        FilePort,
        HttpPort,
        ProcessPort,
        StoragePort,
        DeviceFactsPort,
        PermissionPort,
        NotificationPort {
  final List<HostRequest> requests = [];
  Object failure = const HostError(HostErrorCodes.permissionDenied, 'no');

  Never _fail(HostRequest request) {
    requests.add(request);
    // ignore: only_throw_errors
    throw failure;
  }

  @override
  Future<NotificationFailure?> post(NotificationRequest request) async =>
      _fail(request.host!);

  @override
  Object? fact(String name, PermissionScope scope) => '/work';

  @override
  String statusOf(String permission, PermissionScope scope) => 'granted';

  late final clipboard = _Clipboard(this);
  late final links = _Links(this);
  late final sockets = _Sockets(this);

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isGetter) return null;
    if (invocation.isMethod) {
      final request =
          invocation.positionalArguments.whereType<HostRequest>().firstOrNull;
      if (request != null) _fail(request);
    }
    return super.noSuchMethod(invocation);
  }
}

/// The parts whose methods are named as another's are.
class _Clipboard implements ClipboardPort {
  _Clipboard(this.part);
  final _Part part;

  @override
  dynamic noSuchMethod(Invocation invocation) => part.noSuchMethod(invocation);
}

class _Links implements LinkPort {
  _Links(this.part);
  final _Part part;

  @override
  dynamic noSuchMethod(Invocation invocation) => part.noSuchMethod(invocation);
}

class _Sockets implements SocketPort {
  _Sockets(this.part);
  final _Part part;

  @override
  dynamic noSuchMethod(Invocation invocation) => part.noSuchMethod(invocation);
}

class _Sink implements FailureSink {
  final List<HostFailure> told = [];

  @override
  void report(HostFailure failure) => told.add(failure);
}

typedef _Way = ({
  String name,
  Map<String, dynamic> action,
  String? category,
  RuntimeCapabilities Function(_Part part) parts,
});

_Way _way(String name, Map<String, dynamic> action,
        RuntimeCapabilities Function(_Part part) parts,
        {String? category}) =>
    (name: name, action: action, category: category, parts: parts);

final List<_Way> _ways = [
  for (final (type, params, category) in const [
    ('client.selectFile', <String, dynamic>{}, 'file.read'),
    ('client.readFile', {'path': '/a.txt'}, 'file.read'),
    ('client.writeFile', {'path': '/a.txt', 'content': 'x'}, 'file.write'),
    ('client.saveFile', {'content': 'x'}, 'file.write'),
    ('client.listFiles', {'path': '/'}, 'file.read'),
  ])
    _way(type, {'type': type, ...params}, (p) => RuntimeCapabilities(files: p),
        category: category),
  _way(
      'client.httpRequest',
      {'type': 'client.httpRequest', 'url': 'https://a.com/x'},
      (p) => RuntimeCapabilities(http: p),
      category: 'network.http'),
  _way(
      'client.getSystemInfo',
      {'type': 'client.getSystemInfo'},
      (p) => RuntimeCapabilities(deviceFacts: p),
      category: 'system.info'),
  _way(
      'client.clipboard',
      {'type': 'client.clipboard', 'action': 'write', 'content': 'x'},
      (p) => RuntimeCapabilities(clipboard: p.clipboard),
      category: 'system.clipboard'),
  _way('client.exec', {'type': 'client.exec', 'command': 'ls'},
      (p) => RuntimeCapabilities(processes: p),
      category: 'system.exec'),
  _way(
      'client.notification',
      {'type': 'client.notification', 'title': 't', 'message': 'm'},
      (p) => RuntimeCapabilities(notification: p),
      category: 'system.notification'),
  for (final type in ['client.storage.get', 'client.storage.set'])
    _way(type, {'type': type, 'key': 'k', 'value': 1},
        (p) => RuntimeCapabilities(storage: p)),
  _way(
      'navigation.openUrl',
      {'type': 'navigation', 'action': 'openUrl', 'url': 'https://a.com'},
      (p) => RuntimeCapabilities(links: p.links)),
  for (final (uri, category) in const [
    ('client://file//a.txt', 'file.read'),
    ('client://workspace/a.txt', 'file.read'),
    ('client://temp/a.txt', null),
  ])
    _way(uri, {'type': 'resource', 'action': 'read', 'uri': uri},
        (p) => RuntimeCapabilities(files: p, deviceFacts: p),
        category: category),
  _way(
      'client://cache/a',
      {'type': 'resource', 'action': 'read', 'uri': 'client://cache/a'},
      (p) => RuntimeCapabilities(storage: p)),
  _way(
      'permission revoke',
      {
        'type': 'permission',
        'action': 'revoke',
        'permissions': ['file.read'],
      },
      (p) => RuntimeCapabilities(permissions: p)),
];

const _channels = {
  'client.watchFile': ({'path': '/a.txt'}, 'file.read'),
  'client.watchDirectory': ({'path': '/a'}, 'file.read'),
  'client.systemMonitor': (<String, dynamic>{}, 'system.info'),
  'client.websocket': (
    {'url': 'wss://a.com/x', 'autoReconnect': false},
    'network.websocket'
  ),
};

void main() {
  final outer = PermissionsConfig.fromJson({
    'file': {
      'read': {
        'paths': ['/'],
      },
    },
  });
  final inner = PermissionsConfig.fromJson({
    'network.http': {
      'domains': ['a.com'],
    },
  });

  DocumentScope page(String version) => DocumentScope.application(
        serverId: 'app',
        dslVersion: version,
        declaration: outer,
      ).page(route: '/home');

  DocumentScope embedded(String version) => page(version).embed(
        origin: {'connection': 'device'},
        dslVersion: version,
        declaration: inner,
      );

  void expectScope(HostRequest request, DocumentScope from) {
    final scope = request.scope;
    expect(scope.serverId, 'app');
    expect(scope.page, '/home');
    expect(scope.dslVersion, from.dslVersion);
    expect(scope.identity, from.permission.identity);
    expect(scope.isEmbedded, from.origin != null);
    expect(scope.declaration, same(from.declaration));
    expect(scope.enclosing, from.enclosing);
    expect(scope.embedder?.identity, from.embedder?.permission.identity);
  }

  for (final way in _ways) {
    group(way.name, () {
      late ActionBench bench;
      late _Part part;
      late _Sink sink;

      setUp(() {
        part = _Part();
        sink = _Sink();
        bench = ActionBench();
        bench.parts = way.parts(part).copyWith(failures: sink);
      });

      Future<ActionResult> run(DocumentScope from) {
        final RenderContext context = bench.context.createChildContext()
          ..documentScope = from;
        return bench.handler.execute(way.action, context);
      }

      test('says whose call it is', () async {
        for (final from in [page('1.5'), embedded('1.5'), page('1.4')]) {
          part.requests.clear();
          await run(from);
          expect(part.requests, isNotEmpty);
          for (final request in part.requests) {
            expectScope(request, from);
          }
          if (way.category case final category?) {
            expect(part.requests.first.permission, category);
          }
        }
      });

      test('a refusal comes back as it was given, and is told once', () async {
        final result = await run(page('1.5'));
        expect(result.success, isFalse);
        expect(result.errorCode, HostErrorCodes.permissionDenied);
        expect(result.error, contains('no'));
        expect(sink.told.map((f) => f.code),
            [HostErrorCodes.permissionDenied]);
      });

      test('a failure without a code is FAILED from 1.5 on', () async {
        part.failure = StateError('broken');
        final named = (await run(page('1.5'))).errorCode;
        final before = (await run(page('1.4'))).errorCode;
        if (way.name == 'client.notification') {
          expect([named, before], everyElement('NOTIFICATION_FAILED'));
        } else {
          expect(named, HostErrorCodes.failed);
          expect(before, isNull);
        }
      });

      test('with no part it is UNSUPPORTED', () async {
        bench.parts = RuntimeCapabilities(failures: sink);
        for (final version in ['1.4', '1.5']) {
          sink.told.clear();
          final result = await run(page(version));
          expect(result.errorCode, HostErrorCodes.unsupported);
          expect(sink.told.map((f) => f.code), [HostErrorCodes.unsupported]);
        }
      });
    });
  }

  for (final MapEntry(key: type, value: (params, category))
      in _channels.entries) {
    group('channel $type', () {
      late _Part part;
      late ChannelManager manager;

      /// The code the start came back with, or was thrown with.
      Future<String?> start(DocumentScope from,
          {bool supplied = true}) async {
        manager = ChannelManager()
          ..capabilitiesSource = (() => supplied
              ? RuntimeCapabilities(
                  files: part, sockets: part.sockets, deviceFacts: part)
              : RuntimeCapabilities.none)
          ..documentScope = (() => from);
        addTearDown(manager.dispose);
        await manager.initChannel('c',
            ChannelConfig(type: type, params: Map.of(params)));
        try {
          return (await manager.startChannel('c'))?.code;
        } on HostError catch (error) {
          return error.code;
        }
      }

      setUp(() => part = _Part());

      test('says whose call it is', () async {
        for (final from in [page('1.5'), embedded('1.5')]) {
          part.requests.clear();
          await start(from);
          expect(part.requests, isNotEmpty);
          expectScope(part.requests.first, from);
          expect(part.requests.first.permission, category);
          expect(part.requests.first.action, type);
        }
      });

      test('a refusal, a failure without a code, and no part', () async {
        expect(await start(page('1.5')), HostErrorCodes.permissionDenied);
        part.failure = StateError('broken');
        expect(await start(page('1.5')), HostErrorCodes.failed);
        expect(await start(page('1.5'), supplied: false),
            HostErrorCodes.unsupported);
      });
    });
  }
}
