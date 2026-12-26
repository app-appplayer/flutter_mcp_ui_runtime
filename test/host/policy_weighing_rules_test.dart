import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// The rules the standard policy weighs by (08 §8.4), each driven through
/// the guarded parts a host receives from [BuiltInPolicy.over].

class _Http implements HttpPort {
  final List<String> sent = [];

  @override
  Future<HttpAnswer> send(HostRequest request, HttpExchange exchange) async {
    sent.add('${request.params['url']}');
    return HttpAnswer(status: 200, body: Uint8List(0));
  }
}

class _Files implements FilePort {
  final List<String> read_ = [];
  int picks = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);

  @override
  Future<Uint8List> read(HostRequest request,
      {int offset = 0, int? length}) async {
    read_.add('${request.params['path']}');
    return Uint8List(0);
  }

  @override
  Future<List<PickedFile>> pick(
      HostRequest request, FilePickOptions options) async {
    picks++;
    return const [];
  }
}

class _Clipboard implements ClipboardPort {
  final List<String> written = [];
  int reads = 0;

  @override
  Future<String?> read(HostRequest request) async {
    reads++;
    return 'copied';
  }

  @override
  Future<void> write(HostRequest request, String text) async =>
      written.add(text);
}

/// A store whose reads take a turn of the event loop, as a real one does.
class _SlowStore implements DecisionStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async {
    await Future<void>.delayed(Duration.zero);
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    await Future<void>.delayed(Duration.zero);
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  Future<Iterable<String>> keys() async => values.keys.toList();
}

HostRequest _get(String url, PermissionsConfig? declared, {String? server}) =>
    HostRequest(
      action: 'client.httpRequest',
      permission: 'network.http',
      target: HostTarget(uri: Uri.parse(url)),
      params: {'url': url},
      scope: PermissionScope(serverId: server, declaration: declared),
    );

Future<Object?> _errorOf(Future<Object?> call) async {
  try {
    await call;
    return null;
  } catch (error) {
    return error;
  }
}

void main() {
  late DecisionStore previous;

  setUp(() {
    previous = PermissionStorage.store;
    PermissionStorage.store = _SlowStore();
  });

  tearDown(() => PermissionStorage.store = previous);

  final domains = PermissionsConfig.fromJson({
    'network.http': {
      'allowedDomains': ['api.example.com'],
    },
  });

  group('a request that is not itself a client action', () {
    test('a client:// read is weighed as a file read', () async {
      final files = _Files();
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.untrusted;
      final parts = policy.over(RuntimeCapabilities(files: files));

      final error = await _errorOf(parts.files!.read(HostRequest(
        action: 'resource.read',
        permission: 'file.read',
        target: const HostTarget(path: '/etc/passwd'),
        params: const {'path': '/etc/passwd'},
      )));

      expect(error, isA<HostError>());
      expect((error! as HostError).code, HostErrorCodes.permissionDenied);
      expect(files.read_, isEmpty);
    });

    test('a client:// read the declaration admits goes through', () async {
      final files = _Files();
      final declared = PermissionsConfig.fromJson({
        'file.read': {
          'allowedPaths': ['/workspace'],
        },
      });
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;
      final parts = policy.over(RuntimeCapabilities(files: files));
      HostRequest read(String path) => HostRequest(
            action: 'resource.read',
            permission: 'file.read',
            target: HostTarget(path: path),
            params: {'path': path},
            scope: PermissionScope(declaration: declared),
          );

      expect(await _errorOf(parts.files!.read(read('/workspace/a.txt'))),
          isNull);
      expect(await _errorOf(parts.files!.read(read('/elsewhere/a.txt'))),
          isA<HostError>());
      expect(files.read_, ['/workspace/a.txt']);
    });

    test('a validation the runtime sends is weighed as an HTTP request',
        () async {
      final http = _Http();
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;
      final parts = policy.over(RuntimeCapabilities(http: http));
      HostRequest validation(String url, PermissionsConfig? declared) =>
          HostRequest(
            action: 'validation.remote',
            target: HostTarget(uri: Uri.parse(url)),
            params: {'url': url, 'method': 'POST'},
            scope: PermissionScope(declaration: declared),
          );
      const post = HttpExchange(method: 'POST');

      expect(
          await _errorOf(parts.http!
              .send(validation('https://evil.example/check', null), post)),
          isA<HostError>(),
          reason: 'nothing is declared');
      expect(
          await _errorOf(parts.http!
              .send(validation('https://evil.example/check', domains), post)),
          isA<HostError>(),
          reason: 'the host is not among the declared ones');
      expect(
          await _errorOf(parts.http!.send(
              validation('https://api.example.com/check', domains), post)),
          isNull);
      expect(http.sent, ['https://api.example.com/check']);
    });

    test('a picker the person opened on a widget is the consent', () async {
      final files = _Files();
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.untrusted;
      final parts = policy.over(RuntimeCapabilities(files: files));

      await parts.files!.pick(
          HostRequest(action: 'fileInput', userInitiated: true),
          const FilePickOptions());

      expect(files.picks, 1);
    });

    test('a copy control the person pressed writes; a write nobody pressed '
        'is weighed', () async {
      final clipboard = _Clipboard();
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.untrusted;
      final parts = policy.over(RuntimeCapabilities(clipboard: clipboard));

      await parts.clipboard!.write(
          HostRequest(action: 'codeEditor.copy', userInitiated: true), 'a');
      final error = await _errorOf(parts.clipboard!
          .write(HostRequest(action: 'codeEditor.copy'), 'b'));

      expect(clipboard.written, ['a']);
      expect(error, isA<HostError>());
    });
  });

  group("the host's grant", () {
    test('does not widen what the document declared', () async {
      final http = _Http();
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.elevated
        ..manager.grant('network.http');
      final parts = policy.over(RuntimeCapabilities(http: http));

      final error = await _errorOf(parts.http!.send(
          _get('http://localhost:9/secret', domains),
          const HttpExchange(method: 'GET')));

      expect(error, isA<HostError>());
      expect(http.sent, isEmpty);
    });

    test('stands in for a category the document leaves out, and the status '
        'says so', () async {
      final http = _Http();
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.elevated
        ..manager.grant('network.http');
      final parts = policy.over(RuntimeCapabilities(http: http));

      await parts.http!.send(_get('https://api.example.com/v1', null),
          const HttpExchange(method: 'GET'));

      expect(http.sent, hasLength(1));
      expect(policy.statusOf('network.http', const PermissionScope()),
          'granted');
    });

    test('does not open what the trust level closes', () async {
      final http = _Http();
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.basic
        ..manager.grant('network.http');
      final parts = policy.over(RuntimeCapabilities(http: http));

      expect(
          await _errorOf(parts.http!.send(
              _get('https://api.example.com/v1', domains),
              const HttpExchange(method: 'GET'))),
          isA<HostError>());
      expect(policy.statusOf('network.http',
              PermissionScope(declaration: domains)),
          'unavailable');
    });

    test('does not outrank a refusal the person left: status and action '
        'agree', () async {
      final http = _Http();
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.elevated;
      final parts = policy.over(RuntimeCapabilities(http: http));
      await policy.manager.recordDecision(
          'network.http', PermissionDecision.deny(remember: true));
      policy.manager.grant('network.http');

      final error = await _errorOf(parts.http!.send(
          _get('https://api.example.com/v1', domains),
          const HttpExchange(method: 'GET')));

      expect(error, isA<HostError>());
      expect(
          policy.statusOf(
              'network.http', PermissionScope(declaration: domains)),
          'denied');
    });

    test('answers for the consent a write waits for', () async {
      final declared = PermissionsConfig.fromJson({
        'file.write': {
          'allowedPaths': ['/workspace'],
        },
      });
      var asked = 0;
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.full
        ..requestPromptHandler = (request) async {
          asked++;
          return null;
        };
      Future<bool> write() async => (await manager.checkAndPrompt(
            context: null,
            actionType: 'client.writeFile',
            params: const {'path': '/workspace/a.txt', 'content': 'x'},
          ))
              .allowed;

      // A write waits for consent unless the declaration says otherwise,
      // and the status says the same.
      expect(manager.statusOf('file.write'), 'pending');
      expect(await write(), isFalse);
      expect(asked, 1);

      manager.grant('file.write');
      expect(manager.statusOf('file.write'), 'granted');
      expect(await write(), isTrue);
      expect(asked, 1);
    });
  });

  group('one policy for several servers', () {
    test('a request for one server is not weighed with another\'s decisions',
        () async {
      final http = _Http();
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.elevated;
      final parts = policy.over(RuntimeCapabilities(http: http));
      policy.manager.setServerId('server-a');
      await policy.manager.revokePermission('network.http');

      const exchange = HttpExchange(method: 'GET');
      final results = await Future.wait([
        _errorOf(parts.http!.send(
            _get('https://api.example.com/a', domains, server: 'server-a'),
            exchange)),
        _errorOf(parts.http!.send(
            _get('https://api.example.com/b', domains, server: 'server-b'),
            exchange)),
      ]);

      expect(results[0], isA<HostError>(),
          reason: "server-a's revocation stands for server-a's request");
      expect(results[1], isNull);
      expect(http.sent, ['https://api.example.com/b']);
    });

    test('an answer is kept under the server it was given for', () async {
      final http = _Http();
      final ask = Completer<PermissionDecision?>();
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.elevated
        ..manager.requestPromptHandler = (request) => ask.future;
      final parts = policy.over(RuntimeCapabilities(http: http));
      policy.manager.setServerId('server-a');
      await policy.manager.revokePermission('network.http');

      const exchange = HttpExchange(method: 'GET');
      final first = parts.http!.send(
          _get('https://api.example.com/a', domains, server: 'server-a'),
          exchange);
      final second = parts.http!.send(
          _get('https://api.example.com/b', domains, server: 'server-b'),
          exchange);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      ask.complete(PermissionDecision.grant(remember: true));
      await first;
      await second;

      policy.manager.setServerId('server-a');
      await policy.manager.ready;
      expect(policy.manager.isRevoked('network.http'), isFalse);
      policy.manager.setServerId('server-b');
      await policy.manager.ready;
      expect(await policy.manager.getAllDecisions(), isEmpty);
    });

    test('a status is read for the server the page belongs to', () async {
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.elevated;
      policy.manager.setServerId('server-a');
      await policy.manager.revokePermission('network.http');
      policy.manager.setServerId('server-b');
      await policy.manager.ready;

      expect(
          policy.statusOf('network.http',
              PermissionScope(serverId: 'server-a', declaration: domains)),
          'revoked');
      expect(
          policy.statusOf('network.http',
              PermissionScope(serverId: 'server-b', declaration: domains)),
          'granted');
      expect(policy.manager.serverId, 'server-b');
    });

    test('what a session holds for a server is there when it is named again',
        () async {
      final manager = PermissionManager(domains)
        ..trustLevel = TrustLevel.elevated
        ..setServerId('server-a');
      await manager.recordDecision(
          'network.http', PermissionDecision.deny(remember: false),
          scope: 'api.example.com');
      await manager.revokePermission('network.http');

      manager.setServerId('server-b');
      expect(manager.statusOf('network.http'), 'granted');
      manager.setServerId('server-a');
      expect(manager.statusOf('network.http'), 'revoked');
    });
  });

  group('a channel', () {
    final socket = ChannelConfig(
        type: 'client.websocket',
        params: const {'url': 'wss://api.example.com/live'});
    final declared = PermissionsConfig.fromJson({
      'network.websocket': {
        'allowedDomains': ['api.example.com'],
      },
    });

    test('does not start under a refusal the person left, declared or not',
        () async {
      final manager = PermissionManager(null)..trustLevel = TrustLevel.elevated;
      await manager.recordDecision(
          'network.websocket', PermissionDecision.deny(remember: true));

      expect(await manager.admitChannel(socket), isNotNull);
      expect(await manager.admitChannel(socket, page: declared), isNotNull);

      manager.grant('network.websocket');
      expect(await manager.admitChannel(socket, page: declared), isNotNull,
          reason: "the host's grant does not outrank the person's refusal");
    });

    test('with no category declared and nothing refused runs as it always has',
        () async {
      final manager = PermissionManager(null)..trustLevel = TrustLevel.elevated;
      expect(await manager.admitChannel(socket), isNull);
    });
  });

  group('an embedded view', () {
    test('starts a channel only under what its embedder holds', () async {
      final declared = PermissionsConfig.fromJson({
        'network.websocket': {
          'allowedDomains': ['api.example.com'],
        },
      });
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.elevated;
      HostRequest start() => HostRequest(
            action: 'client.websocket',
            permission: 'network.websocket',
            params: const {'url': 'wss://api.example.com/live'},
            scope: PermissionScope(
              declaration: declared,
              // The application around it declares nothing of the category.
              embedder: PermissionScope.none,
              origin: const {'server': 'device-1'},
            ),
          );

      expect(await _errorOf(policy.admit(start())), isA<HostError>());

      policy.manager.grant('network.websocket');
      expect(await _errorOf(policy.admit(start())), isNull);
    });
  });

  group('asking for a category as a whole', () {
    final declared = PermissionsConfig.fromJson({
      'file.read': {
        'allowedPaths': ['/workspace'],
        'requireConfirmation': true,
      },
    });

    test('a refusal for one target leaves the category to be asked for',
        () async {
      var asked = 0;
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.full
        ..requestPromptHandler = (request) async {
          asked++;
          return PermissionDecision.grant();
        };
      await manager.recordDecision(
          'file.read', PermissionDecision.deny(remember: true),
          scope: '/workspace/a.txt');

      expect(manager.statusOf('file.read'), 'pending');
      final answers = await manager.requestAll(['file.read']);

      expect(asked, 1);
      expect(answers['file.read']!.granted, isTrue);
      expect(manager.statusOf('file.read'), 'granted');
      expect(
          await manager
              .holdsRefusal('client.readFile', {'path': '/workspace/a.txt'}),
          isTrue,
          reason: 'the refused file stays refused');
    });

    test('a grant for one target is not the category\'s', () async {
      final manager = PermissionManager(declared)..trustLevel = TrustLevel.full;
      await manager.recordDecision(
          'file.read', PermissionDecision.grant(remember: true),
          scope: '/workspace/a.txt');
      expect(manager.statusOf('file.read'), 'pending');
    });

    test('a host is one host in any spelling of case', () async {
      final manager = PermissionManager(PermissionsConfig.fromJson({
        'network.http': {
          'domains': ['Api.Example.com'],
        },
      }))
        ..trustLevel = TrustLevel.full;
      const call = {'url': 'https://api.example.com/x'};
      await manager.recordDecision(
          'network.http', PermissionDecision.deny(remember: true),
          scope: 'Api.Example.com');
      expect(manager.statusOf('network.http'), 'denied');
      expect(await manager.holdsRefusal('client.httpRequest', call), isTrue);
      final announced = manager.revocations.first;
      await manager.revokePermission('network.http', scope: 'API.example.com');
      expect((await announced).scope, 'api.example.com');
      expect(manager.revokes('client.httpRequest', call), isTrue);
    });

    test('an answer for every declared host is the category\'s', () async {
      final manager = PermissionManager(PermissionsConfig.fromJson({
        'network.websocket': {
          'domains': ['127.0.0.1', 'Live.example.com'],
        },
      }))
        ..trustLevel = TrustLevel.full;
      Future<void> grant(String host) => manager.recordDecision(
          'network.websocket', PermissionDecision.grant(remember: true),
          scope: host);
      await manager.revokePermission('network.websocket');
      await grant('127.0.0.1');
      expect(manager.statusOf('network.websocket'), 'revoked');
      await grant('live.example.com');
      expect(manager.statusOf('network.websocket'), 'granted');
      await manager.revokePermission('network.websocket');
      expect(manager.statusOf('network.websocket'), 'revoked');
    });

    test('a grant not to be remembered holds for the session, and the next '
        'action is not asked', () async {
      var asked = 0;
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.full
        ..requestPromptHandler = (request) async {
          asked++;
          return PermissionDecision.grant();
        };

      final answers = await manager.requestAll(['file.read']);

      expect(answers['file.read']!.granted, isTrue);
      expect(manager.statusOf('file.read'), 'granted');
      final read = await manager.checkAndPrompt(
        context: null,
        actionType: 'client.readFile',
        params: const {'path': '/workspace/a.txt'},
      );
      expect(read.allowed, isTrue);
      expect(asked, 1);
      expect(await PermissionStorage().getDecision('file.read', null), isNull,
          reason: 'held for the session, not stored');
    });

    test('a refusal not to be remembered is kept nowhere', () async {
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.full
        ..requestPromptHandler =
            (request) async => PermissionDecision.deny();

      await manager.requestAll(['file.read']);

      expect(manager.statusOf('file.read'), 'pending');
    });
  });

  group('two requests under one category', () {
    test('take turns: the second meets the answer the first was given',
        () async {
      final declared = PermissionsConfig.fromJson({
        'file.read': {
          'allowedPaths': ['/workspace'],
          'requireConfirmation': true,
        },
      });
      var open = 0;
      var most = 0;
      var asked = 0;
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.full
        ..requestPromptHandler = (request) async {
          asked++;
          open++;
          if (open > most) most = open;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          open--;
          return PermissionDecision.grant(remember: true);
        };
      Future<PermissionCheckResult> read() => manager.checkAndPrompt(
            context: null,
            actionType: 'client.readFile',
            params: const {'path': '/workspace/a.txt'},
          );

      final results = await Future.wait([read(), read(), read()]);

      expect(results.every((result) => result.allowed), isTrue);
      expect(most, 1, reason: 'one question at a time');
      expect(asked, 1, reason: 'the remembered answer answers the rest');
    });
  });

  group('two runtimes of one server', () {
    test('a revocation made through one stands in the other at once',
        () async {
      final one = PermissionManager(domains)..trustLevel = TrustLevel.elevated;
      final other = PermissionManager(domains)
        ..trustLevel = TrustLevel.elevated;
      await one.ready;
      await other.ready;
      var redrawn = 0;
      other.statusRevision.addListener(() => redrawn++);
      final announced = <String>[];
      final listening = other.revocations
          .listen((revoked) => announced.add(revoked.permission));

      await one.revokePermission('network.http');
      await listening.cancel();

      expect(other.statusOf('network.http'), 'revoked');
      expect(redrawn, greaterThan(0));
      expect(announced, ['network.http']);
      final get = await other.checkAndPrompt(
        context: null,
        actionType: 'client.httpRequest',
        params: const {'url': 'https://api.example.com/v1'},
      );
      expect(get.allowed, isFalse);
    });

    test('a manager of another server does not hear of it', () async {
      final one = PermissionManager(domains)
        ..trustLevel = TrustLevel.elevated
        ..setServerId('server-a');
      final other = PermissionManager(domains)
        ..trustLevel = TrustLevel.elevated
        ..setServerId('server-b');
      await other.ready;

      await one.revokePermission('network.http');

      expect(other.statusOf('network.http'), 'granted');
    });
  });

  group('revoking everything', () {
    test("withdraws the host's grants and announces them", () async {
      final manager = PermissionManager(domains)
        ..trustLevel = TrustLevel.elevated
        ..grant('network.http');
      final announced = <String>[];
      final listening = manager.revocations
          .listen((revoked) => announced.add(revoked.permission));

      await manager.revokeAllPermissions();
      await listening.cancel();

      expect(announced, contains('network.http'));
      expect(manager.isGranted('network.http'), isFalse);
    });
  });

  group('stored decisions', () {
    test('two written at once are both kept', () async {
      final storage = PermissionStorage();
      await Future.wait([
        storage.storeDecision(
            'file.read', '/a', PermissionDecision.grant(remember: true)),
        storage.storeDecision(
            'file.read', '/b', PermissionDecision.grant(remember: true)),
      ]);

      expect((await storage.getAllDecisions()).keys,
          containsAll(['file.read:/a', 'file.read:/b']));
    });
  });
}
