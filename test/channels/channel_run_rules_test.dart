// The rules of a channel's run (08 §8.6.4, §8.6.5, §8.6.7): whose callbacks
// a run is called with, that a transport is opened and listened to once,
// that a stopped channel stays stopped, and what a callback reads as
// `event`.

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/host/document_scope.dart';
import 'package:flutter_mcp_ui_runtime/src/capabilities/runtime_capabilities.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_types/websocket_channel.dart';
import 'package:flutter_mcp_ui_runtime/src/core/constants/client_action_types.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_parts.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/runtime_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';


/// A socket whose peer closes it when the test says so.
class _Socket implements HostSocket {
  final StreamController<Object?> incoming = StreamController<Object?>();

  @override
  Stream<Object?> get messages => incoming.stream;

  @override
  void add(Object? message) {}

  @override
  Future<void> close([int? code, String? reason]) async {
    if (!incoming.isClosed) await incoming.close();
  }

  @override
  int? get closeCode => 1006;

  @override
  String? get closeReason => null;
}

/// Waits until [test] holds, or gives up. Bounded by iterations rather than
/// by the wall clock so a busy machine cannot decide the outcome.
Future<void> waitUntil(bool Function() test) async {
  for (var i = 0; i < 200 && !test(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  group('the manager', () {
    late ChannelManager manager;
    late List<StreamController<dynamic>> sources;
    late int opens;
    late List<dynamic> delivered;
    late List<String> connects;
    late List<String> disconnects;
    late List<Object> errors;

    setUp(() {
      sources = [];
      opens = 0;
      delivered = [];
      connects = [];
      disconnects = [];
      errors = [];
      manager = ChannelManager()
        ..streamSourceResolver = (uri, params) {
          opens++;
          final controller = StreamController<dynamic>.broadcast();
          sources.add(controller);
          return controller.stream;
        }
        ..onData = ((id, data) => delivered.add(data))
        ..onConnect = connects.add
        ..onDisconnect = disconnects.add
        ..onError = (id, error) => errors.add(error as Object);
    });

    tearDown(() async {
      await manager.dispose();
      for (final source in sources) {
        if (!source.isClosed) await source.close();
      }
    });

    ChannelConfig stream({
      bool autoStart = true,
      Map<String, dynamic> params = const {},
    }) =>
        ChannelConfig(
          type: 'client.mcpStream',
          autoStart: autoStart,
          params: <String, dynamic>{'uri': 'mcp://server/feed', ...params},
        );

    void pushToAll(dynamic data) {
      for (final source in sources) {
        if (!source.isClosed) source.add(data);
      }
    }

    test('starting a running channel opens and announces nothing more',
        () async {
      await manager.initChannel('feed', stream());
      manager.startsWith('feed', {
        'onMessage': {'type': 'state', 'binding': 'by', 'value': 'first'},
      });

      expect(manager.isRunning('feed'), isTrue);
      expect(await manager.startChannel('feed'), isNull);
      expect(await manager.startChannel('feed'), isNull);

      pushToAll({'n': 1});
      await settle();

      expect(opens, 1);
      expect(connects, ['feed']);
      expect(delivered, [
        {'n': 1}
      ], reason: 'one transport, listened to once, delivers once');
      expect(manager.callbacksOf('feed', 'onMessage').single['value'], 'first');
    });

    test('two starts asked for at once open the transport once', () async {
      await manager.initChannel('feed', stream(autoStart: false));

      final answers = await Future.wait(
          [manager.startChannel('feed'), manager.startChannel('feed')]);
      pushToAll({'n': 1});
      await settle();

      expect(answers, [null, null]);
      expect(opens, 1);
      expect(connects, ['feed']);
      expect(delivered, hasLength(1));
    });

    test('a restart after an error delivers each message once', () async {
      await manager.initChannel(
          'feed', stream(params: {'restartOnError': true, 'restartDelay': 5}));

      sources.first.addError(StateError('dropped'));
      await waitUntil(() => opens == 2);
      await settle();
      expect(manager.getChannelState('feed'), ChannelState.connected);

      pushToAll({'n': 1});
      await settle();

      expect(delivered, [
        {'n': 1}
      ], reason: 'the errored run is let go before the next one listens');
    });

    test('restarts that bring nothing stop at maxRestarts', () async {
      await manager.initChannel(
        'feed',
        stream(params: {
          'restartOnError': true,
          'maxRestarts': 2,
          'restartDelay': 1,
        }),
      );

      var errored = 0;
      for (var i = 0;
          i < 200 && manager.getChannelState('feed') != ChannelState.failed;
          i++) {
        if (manager.getChannelState('feed') == ChannelState.connected &&
            errored < sources.length) {
          errored = sources.length;
          sources.last.addError(StateError('down again'));
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      expect(manager.getChannelState('feed'), ChannelState.failed);
      expect(opens, 3, reason: 'the first start and two restarts');
      expect(manager.isRunning('feed'), isFalse);
    });

    test('a stopped channel is not started again by a pending restart',
        () async {
      await manager.initChannel(
          'feed', stream(params: {'restartOnError': true, 'restartDelay': 30}));

      sources.first.addError(StateError('dropped'));
      await Future<void>.delayed(Duration.zero);
      expect(manager.getChannelState('feed'), ChannelState.reconnecting);
      expect(manager.isRunning('feed'), isTrue);

      await manager.stopChannel('feed');
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(opens, 1);
      expect(manager.getChannelState('feed'), ChannelState.disconnected);
      expect(manager.isRunning('feed'), isFalse);
    });

    test('a revocation stops a channel that waits for its restart', () async {
      var dials = 0;
      manager.capabilitiesSource = () => RuntimeCapabilities.none.copyWith(
            sockets: _Sockets(() async {
              dials++;
              throw const SocketException('nobody there');
            }),
          );
      await manager.initChannel(
        'socket',
        ChannelConfig(type: 'client.websocket', autoStart: true, params: {
          'url': 'wss://example.com/feed',
          'maxReconnectAttempts': 0,
          'restartOnError': true,
          'restartDelay': 30,
        }),
      );
      // The dial fails and the channel waits for its restart.
      await waitUntil(() => errors.isNotEmpty);
      expect(manager.getChannelState('socket'), ChannelState.reconnecting);

      manager.runs.endRevoked(PermissionRevoked(
          ClientPermissions.getChannelPermission('client.websocket')!));
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(dials, 1);
      expect(manager.getChannelState('socket'), ChannelState.disconnected);
      expect(manager.isRunning('socket'), isFalse);
    });

    test('a restart whose start fails is reported, not left unhandled',
        () async {
      manager.streamSourceResolver = (uri, params) {
        opens++;
        if (opens > 1) return null;
        final controller = StreamController<dynamic>.broadcast();
        sources.add(controller);
        return controller.stream;
      };
      await manager.initChannel(
        'feed',
        stream(params: {
          'restartOnError': true,
          'maxRestarts': 2,
          'restartDelay': 1,
        }),
      );

      sources.first.addError(StateError('dropped'));
      await waitUntil(
          () => manager.getChannelState('feed') == ChannelState.failed);
      await settle();

      expect(manager.getChannelState('feed'), ChannelState.failed);
      expect(opens, 3, reason: 'each failed restart counts against the cap');
      expect(errors.map((e) => '$e'),
          contains(contains('No stream source registered')));
    });

    test('an error-driven end reports the disconnect, once', () async {
      await manager.initChannel('feed', stream());

      sources.first.addError(StateError('dropped'));
      await Future<void>.delayed(Duration.zero);

      expect(manager.getChannelState('feed'), ChannelState.disconnected);
      expect(disconnects, ['feed']);

      await manager.stopChannel('feed');
      await manager.disposeChannel('feed');
      expect(disconnects, ['feed'],
          reason: 'a channel that has ended has no second disconnect');
    });

    test('a channel that never started has no disconnect to report',
        () async {
      await manager.initChannel('feed', stream(autoStart: false));

      await manager.stopChannel('feed');
      await manager.disposeChannel('feed');

      expect(disconnects, isEmpty);
    });

    test('a start on a channel an error ended opens it afresh', () async {
      await manager.initChannel('feed', stream());
      sources.first.addError(StateError('dropped'));
      await Future<void>.delayed(Duration.zero);
      expect(manager.isRunning('feed'), isFalse);

      expect(await manager.startChannel('feed'), isNull);
      pushToAll({'n': 1});
      await settle();

      expect(opens, 2);
      expect(delivered, hasLength(1));
      expect(connects, ['feed', 'feed']);
    });

    test('a start asked for during a stop waits for it', () async {
      await manager.initChannel('feed', stream());
      manager.startsWith('feed', {
        'onDisconnect': {'type': 'state', 'binding': 'by', 'value': 'first'},
      });

      Object? atDisconnect;
      manager.onDisconnect = (id) => atDisconnect =
          manager.callbacksOf(id, 'onDisconnect').single['value'];

      final stopping = manager.stopChannel('feed');
      manager.startsWith('feed', {
        'onDisconnect': {'type': 'state', 'binding': 'by', 'value': 'second'},
      });
      final starting = manager.startChannel('feed');
      await stopping;
      await starting;

      expect(atDisconnect, 'first',
          reason: 'the run that ends is called with its own callbacks');
      expect(manager.getChannelState('feed'), ChannelState.connected);
      expect(manager.callbacksOf('feed', 'onDisconnect').single['value'],
          'second');
    });

    test('a callback written as a list of actions is a sequence', () async {
      await manager.initChannel('feed', stream(autoStart: false));
      final action = {
        'onConnect': [
          {'type': 'state', 'binding': 'a', 'value': 1},
          {'type': 'state', 'binding': 'b', 'value': 2},
        ],
        'onMessage': [
          {'type': 'state', 'binding': 'c', 'value': 3},
        ],
        'onError': [
          {'type': 'state', 'binding': 'd', 'value': 4},
          {'type': 'state', 'binding': 'e', 'value': 5},
        ],
      };
      manager.startsWith('feed', action);
      manager.startedWith('feed', action);

      final onConnect = manager.callbacksOf('feed', 'onConnect').single;
      expect(onConnect['type'], 'sequence');
      expect((onConnect['actions'] as List).map((a) => a['binding']),
          ['a', 'b']);
      expect(manager.callbacksOf('feed', 'onMessage').single['binding'], 'c');
      expect(manager.callbacksOf('feed', 'onError').single['type'], 'sequence');
    });

    test('a disposed channel leaves no declared version behind', () async {
      manager.declareChannels({'feed': stream(autoStart: false)},
          scope: DocumentScope.none.page(dslVersion: '1.4'));
      expect(manager.scopeOf('feed').dslVersion, '1.4');

      await manager.disposeChannel('feed');

      expect(manager.scopeOf('feed').dslVersion, isNull);
    });

    testWidgets('the surface of a start that failed is not that of the next',
        (tester) async {
      await tester.pumpWidget(const SizedBox(key: Key('button')));
      final surface = tester.element(find.byKey(const Key('button')));

      var parts = RuntimeCapabilities.none;
      final surfaces = <Object?>[];
      final manager = ChannelManager()..capabilitiesSource = (() => parts);
      await tester.runAsync(() async {
        await manager.initChannel(
          'socket',
          ChannelConfig(type: 'client.websocket', autoStart: false, params: {
            'url': 'wss://example.com/feed',
          }),
        );

        manager.startsFrom('socket', surface: surface);
        expect((await manager.startChannel('socket'))?.code, 'UNSUPPORTED');

        parts = RuntimeCapabilities.none.copyWith(
          sockets: _Sockets(() async => _Socket(),
              onRequest: (request) => surfaces.add(request.context)),
        );
        expect(await manager.startChannel('socket'), isNull);
        await manager.stopChannel('socket');

        manager.startsFrom('socket', surface: surface);
        expect(await manager.startChannel('socket'), isNull);
        await manager.dispose();
      });
      expect(surfaces, [null, surface],
          reason: 'a start nobody acted on is not put to the person who '
              'acted on an earlier one');
    });

    test('a message is kept as the envelope of §8.6.7', () async {
      await manager.initChannel('feed', stream());
      final payload = {'n': 1};
      sources.first.add(payload);
      await settle();

      final envelope = manager.envelopeOf('feed', delivered.single);
      expect(envelope.keys, [
        'type',
        'id',
        'channel',
        'direction',
        'payload',
        'timestamp',
        'sequence',
      ]);
      expect(envelope['type'], 'channel.message');
      expect(envelope['id'], isA<String>());
      expect(envelope['channel'], 'feed');
      expect(envelope['direction'], 'server-to-client');
      expect(envelope['payload'], payload);
      expect(DateTime.parse(envelope['timestamp'] as String).isUtc, isTrue);
      expect(envelope['sequence'], 0);
      expect(identical(manager.envelopeOf('feed', delivered.single), envelope),
          isTrue,
          reason: 'one message is one envelope for every callback');

      expect(manager.controlEnvelope('feed')['type'], 'channel.control');
      expect(manager.controlEnvelope('feed')['payload'],
          {'state': 'connected'});
      final error = manager.errorEnvelope('feed', message: 'm', code: 'FAILED');
      expect(error['type'], 'channel.error');
      expect(error['payload'], {'message': 'm', 'code': 'FAILED'});
      expect(error['sequence'], greaterThan(envelope['sequence'] as int));
    });
  });

  group('a socket whose reconnection the host declines', () {
    test('reports it on the stream and stops retrying', () async {
      final sockets = <_Socket>[];
      var opens = 0;
      final channel = WebSocketChannel(
        url: 'wss://example.com/feed',
        reconnectDelay: 1,
        open: () async {
          opens++;
          if (opens > 1) throw const HostError.denied('revoked');
          final socket = _Socket();
          sockets.add(socket);
          return socket;
        },
      );
      addTearDown(channel.stop);

      await channel.start();
      final errors = <Object>[];
      channel.stream.listen((_) {}, onError: errors.add);

      await sockets.single.incoming.close();
      await waitUntil(() => errors.isNotEmpty);
      await settle();

      expect(errors.single, isA<HostError>());
      expect(opens, 2, reason: 'what the host declined is not retried');
      expect(channel.isActive, isFalse);
    });

    test('a start asked for from a page carries that page, for its run',
        () async {
      final scopes = <PermissionScope>[];
      final manager = ChannelManager()
        ..capabilitiesSource = (() => RuntimeCapabilities.none.copyWith(
              sockets: _Sockets(() async => _Socket(), onRequest: (request) {
                scopes.add(request.scope);
              }),
            ));
      addTearDown(manager.dispose);
      await manager.initChannel(
        'socket',
        ChannelConfig(type: 'client.websocket', autoStart: false, params: {
          'url': 'wss://example.com/feed',
          'autoReconnect': false,
        }),
      );

      manager.startsFrom('socket',
          scope: DocumentScope.none.page(route: '/live'));
      await manager.startChannel('socket');
      await manager.stopChannel('socket');
      await manager.startChannel('socket');

      expect(scopes, hasLength(2));
      expect(scopes.first.page, '/live');
      expect(scopes.last.page, isNull,
          reason: 'the page is that of the start it was noted for');
    });

    test('a socket that closes is no longer connected, and connects again',
        () async {
      final sockets = <_Socket>[];
      final manager = ChannelManager()
        ..capabilitiesSource = (() => RuntimeCapabilities.none.copyWith(
              sockets: _Sockets(() async {
                final socket = _Socket();
                sockets.add(socket);
                return socket;
              }),
            ));
      addTearDown(manager.dispose);
      final events = <String>[];
      manager
        ..onConnect = ((id) => events.add('connect'))
        ..onDisconnect = ((id) => events.add('disconnect'));

      await manager.initChannel(
        'socket',
        ChannelConfig(type: 'client.websocket', autoStart: true, params: {
          'url': 'wss://example.com/feed',
          'reconnectDelay': 40,
        }),
      );
      await waitUntil(() => events.contains('connect'));

      await sockets.single.incoming.close();
      await waitUntil(() => events.contains('disconnect'));
      expect(manager.getChannelState('socket'), ChannelState.reconnecting);

      await waitUntil(() => sockets.length == 2 && events.length == 3);
      expect(manager.getChannelState('socket'), ChannelState.connected);
      expect(events, ['connect', 'disconnect', 'connect']);
    });

    test('a socket that closes and is not reopened is disconnected', () async {
      final sockets = <_Socket>[];
      final manager = ChannelManager()
        ..capabilitiesSource = (() => RuntimeCapabilities.none.copyWith(
              sockets: _Sockets(() async {
                final socket = _Socket();
                sockets.add(socket);
                return socket;
              }),
            ));
      addTearDown(manager.dispose);
      final disconnects = <String>[];
      manager.onDisconnect = disconnects.add;

      await manager.initChannel(
        'socket',
        ChannelConfig(type: 'client.websocket', autoStart: true, params: {
          'url': 'wss://example.com/feed',
          'autoReconnect': false,
        }),
      );
      await sockets.single.incoming.close();
      await waitUntil(() => disconnects.isNotEmpty);
      await settle();

      expect(manager.getChannelState('socket'), ChannelState.disconnected);
      expect(disconnects, ['socket']);
      expect(sockets, hasLength(1));
    });

    test('reaches onError as the refusal and leaves the channel disconnected',
        () async {
      final sockets = <_Socket>[];
      var opens = 0;
      final manager = ChannelManager()
        ..capabilitiesSource = (() => RuntimeCapabilities.none.copyWith(
              sockets: _Sockets(() async {
                opens++;
                if (opens > 1) throw const HostError.denied('revoked');
                final socket = _Socket();
                sockets.add(socket);
                return socket;
              }),
            ));
      addTearDown(manager.dispose);
      final errors = <Object>[];
      final disconnects = <String>[];
      manager
        ..onError = ((id, error) => errors.add(error as Object))
        ..onDisconnect = disconnects.add;

      await manager.initChannel(
        'socket',
        ChannelConfig(type: 'client.websocket', autoStart: true, params: {
          'url': 'wss://example.com/feed',
          'reconnectDelay': 1,
        }),
      );
      expect(manager.getChannelState('socket'), ChannelState.connected);

      await sockets.single.incoming.close();
      await waitUntil(() => errors.isNotEmpty);
      await settle();

      expect(errors.single, isA<ChannelRefused>());
      expect((errors.single as ChannelRefused).code, 'PERMISSION_DENIED');
      expect(manager.getChannelState('socket'), ChannelState.disconnected);
      expect(disconnects, ['socket']);
    });
  });

  group('a channel action', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    late RuntimeEngine engine;
    late List<StreamController<dynamic>> sources;
    late bool sourceAvailable;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      engine = RuntimeEngine(enableDebugMode: false);
      sources = [];
      sourceAvailable = true;
    });

    tearDown(() async {
      await engine.destroy();
      for (final source in sources) {
        if (!source.isClosed) await source.close();
      }
    });

    Future<void> initialize([Map<String, dynamic> feed = const {}]) async {
      await engine.initialize(definition: {
        'type': 'page',
        'content': {'type': 'text', 'content': 'x'},
        'channels': {
          'feed': {
            'type': 'client.mcpStream',
            'params': {'uri': 'mcp://feed'},
            ...feed,
          },
        },
      });
      engine.actionHandler.dslVersion = '1.5';
      engine.channelManager.streamSourceResolver = (uri, params) {
        if (!sourceAvailable) return null;
        final controller = StreamController<dynamic>.broadcast();
        sources.add(controller);
        return controller.stream;
      };
    }

    Map<String, dynamic> set(String binding, Object value) => {
          'type': 'state',
          'action': 'set',
          'binding': binding,
          'value': value,
        };

    Future<dynamic> run(String op, [Map<String, dynamic> more = const {}]) =>
        engine.actionHandler.execute(
          {
            'type': 'channel',
            'action': 'channel.$op',
            'channel': 'feed',
            ...more,
          },
          engine.renderer.createRootContext(null),
        );

    test('toggle that stops ends the run under the callbacks that started it',
        () async {
      await initialize();
      await run('start', {'onDisconnect': set('endedBy', 'start')});

      final result = await run('toggle', {
        'onDisconnect': set('endedBy', 'toggle'),
        'onError': set('failedBy', 'toggle'),
      });
      await settle();

      expect(result.success, isTrue);
      expect(engine.channelManager.getChannelState('feed'),
          ChannelState.disconnected);
      expect(engine.stateManager.get('endedBy'), 'start');
      expect(engine.channelManager.callbacksOf('feed', 'onError'), isEmpty,
          reason: 'a toggle that stops starts no run to attach to');
      expect(
          engine.channelManager.callbacksOf('feed', 'onDisconnect'), isEmpty);
    });

    test('toggle that starts is called with its own callbacks', () async {
      await initialize();

      await run('toggle', {
        'onConnect': set('startedBy', 'toggle'),
        'onError': set('failedBy', 'toggle'),
      });
      await settle();

      expect(engine.channelManager.getChannelState('feed'),
          ChannelState.connected);
      expect(engine.stateManager.get('startedBy'), 'toggle');
      expect(engine.channelManager.callbacksOf('feed', 'onError'),
          hasLength(1));
    });

    test('start on a running channel keeps the run and its callbacks',
        () async {
      await initialize();
      await run('start', {'onMessage': set('heardBy', 'first')});

      final again = await run('start', {
        'onMessage': set('heardBy', 'second'),
        'onConnect': set('connectedBy', 'second'),
      });
      var heard = 0;
      engine.channelManager.subscribe('feed', (_) => heard++);
      sources.last.add({'n': 1});
      await settle();

      expect(again.success, isTrue);
      expect(sources, hasLength(1));
      expect(heard, 1);
      expect(engine.stateManager.get('heardBy'), 'first');
      expect(engine.stateManager.get('connectedBy'), isNull);
    });

    test('a start that fails carries FAILED for a 1.5 document', () async {
      await initialize();
      sourceAvailable = false;

      final result = await run('start', {
        'onError': set('code', '{{event.code}}'),
      });
      await settle();

      expect(result.success, isFalse);
      expect(result.errorCode, 'FAILED');
      expect(result.error, contains('No stream source registered'));
      expect(engine.stateManager.get('code'), 'FAILED');
    });

    test('a start that fails carries no code for an earlier document',
        () async {
      await initialize();
      engine.actionHandler.dslVersion = '1.4';
      sourceAvailable = false;

      final result = await run('start');

      expect(result.success, isFalse);
      expect(result.errorCode, isNull);
    });

    test('every callback reads the envelope as event', () async {
      await initialize({
        'onConnect': set('connect', '{{event.type}}/{{event.payload.state}}'),
        'onMessage': {
          'type': 'batch',
          'actions': [
            set('type', '{{event.type}}'),
            set('channel', '{{event.channel}}'),
            set('direction', '{{event.direction}}'),
            set('payload', '{{event.payload.n}}'),
            set('sequence', '{{event.sequence}}'),
            set('id', '{{event.id}}'),
            set('timestamp', '{{event.timestamp}}'),
            set('data', '{{data.n}}'),
            set('channelId', '{{channelId}}'),
          ],
        },
        'onError': {
          'type': 'batch',
          'actions': [
            set('errorType', '{{event.type}}'),
            set('errorChannel', '{{event.channel}}'),
            set('errorMessage', '{{event.message}}'),
            set('errorCode', '{{event.code}}'),
            set('error', '{{error}}'),
          ],
        },
        'onDisconnect':
            set('disconnect', '{{event.type}}/{{event.payload.state}}'),
      });

      await run('start');
      sources.single.add({'n': 7});
      await settle();
      final state = engine.stateManager;
      expect(state.get('connect'), 'channel.control/connected');
      expect(state.get('type'), 'channel.message');
      expect(state.get('channel'), 'feed');
      expect(state.get('direction'), 'server-to-client');
      expect(state.get('payload'), 7);
      expect(state.get('sequence'), isA<int>());
      expect(state.get('id'), isA<String>());
      expect(DateTime.tryParse('${state.get('timestamp')}'), isNotNull);
      expect(state.get('data'), 7);
      expect(state.get('channelId'), 'feed');

      sources.single.addError(StateError('wire broke'));
      await settle();
      expect(state.get('errorType'), 'channel.error');
      expect(state.get('errorChannel'), 'feed');
      expect(state.get('errorMessage'), contains('wire broke'));
      expect(state.get('errorCode'), 'FAILED');
      expect(state.get('error'), contains('wire broke'));
      expect(state.get('disconnect'), 'channel.control/disconnected');
    });
  });
}

class _Sockets implements SocketPort {
  _Sockets(this._open, {this.onRequest});

  final Future<HostSocket> Function() _open;
  final void Function(HostRequest request)? onRequest;

  @override
  Future<HostSocket> open(HostRequest request,
      {List<String>? protocols, Map<String, String>? headers}) {
    onRequest?.call(request);
    return _open();
  }
}
