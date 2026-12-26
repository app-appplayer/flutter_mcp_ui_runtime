import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// What a document says about the network (15), from the button to the call.
void main() {
  late MCPUIRuntime runtime;
  HttpPort? http;
  late _Network network;
  late List<(String, Map<String, dynamic>)> calls;
  late FutureOr<Object?> Function(String tool, Map<String, dynamic> params)
      answer;

  setUp(() {
    network = _Network();
    http = null;
    calls = [];
    answer = (_, __) => {'ok': true};
  });

  Map<String, dynamic> log(String text) => {
        'type': 'state',
        'action': 'append',
        'binding': 'log',
        'value': text,
      };

  Map<String, dynamic> button(String label, Map<String, dynamic> onTap) =>
      {'type': 'button', 'label': label, 'onTap': onTap};

  Map<String, dynamic> save(Object? id,
          {Map<String, dynamic>? offline, Map<String, dynamic>? more}) =>
      {
        'type': 'tool',
        'tool': 'save',
        'params': {'id': id},
        'offline': {'queue': true, ...?offline},
        'onSuccess': log('saved $id'),
        'onError': log('$id {{event.code}}'),
        ...?more,
      };

  Future<void> show(WidgetTester tester, List<Map<String, dynamic>> children,
      {Map<String, dynamic>? sync,
      Map<String, dynamic> state = const {},
      Map<String, dynamic> page = const {}}) async {
    runtime = MCPUIRuntime();
    runtime.engine.capabilities = RuntimeCapabilities(connectivity: network, http: http);
    final definition = <String, dynamic>{
      'type': 'page',
      'state': {
        'initial': {'log': <dynamic>[], ...state}
      },
      'content': {
        'type': 'linear',
        'direction': 'vertical',
        'children': children,
      },
      ...page,
    };
    Future<Object?> call(String tool, Map<String, dynamic> params) async {
      calls.add((tool, params));
      return answer(tool, params);
    }

    if (sync == null) {
      await runtime.initialize({...definition, 'version': '1.5'});
    } else {
      await runtime.initialize({
        'type': 'application',
        'title': 'a',
        'version': '1.5',
        'initialRoute': '/',
        'sync': sync,
        'state': definition.remove('state'),
        'routes': {'/': 'ui://home'},
      }, pageLoader: (_) async => definition);
    }
    addTearDown(runtime.destroy);
    await tester
        .pumpWidget(MaterialApp(home: runtime.buildUI(onToolCall: call)));
    await tester.pumpAndSettle();
  }

  Object? read(String path) => runtime.stateManager.get<Object?>(path);
  List<Object?> logged() => (read('log')! as List).cast<Object?>();
  List<Object?> sent() => [for (final call in calls) call.$2['id']];

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  Future<void> goes(WidgetTester tester, String to) async {
    network.state.value =
        ConnectivityState(online: to != 'offline', networkType: 'wifi');
    await tester.pumpAndSettle();
  }

  group('the queue', () {
    testWidgets('holds an action until the network is back', (tester) async {
      await show(tester, [
        button('go', save('{{doc}}')),
        button('edit',
            {'type': 'state', 'action': 'set', 'binding': 'doc', 'value': 'b'}),
        {'type': 'text', 'text': '{{sync.status}} {{sync.pendingCount}}'},
      ], state: {
        'doc': 'a {{doc}}'
      });
      expect(find.text('online 0'), findsOneWidget);
      await goes(tester, 'offline');
      await tap(tester, 'go');
      await tap(tester, 'edit');
      expect(calls, isEmpty);
      expect(find.text('offline 1'), findsOneWidget);
      await goes(tester, 'online');
      // The value at the tap, and text that reads like an expression as text.
      expect(sent(), ['a {{doc}}']);
      expect(logged(), ['saved b']);
      expect(find.text('online 0'), findsOneWidget);
    });

    testWidgets('an action without `offline` goes at once', (tester) async {
      await show(tester, [
        button('go', save('x')..remove('offline')),
      ]);
      await goes(tester, 'offline');
      await tap(tester, 'go');
      expect(sent(), ['x']);
    });

    testWidgets('sends by priority, then in order', (tester) async {
      await show(tester, [
        button('low', save('low', offline: {'priority': 'low'})),
        button('one', save('one')),
        button('two', save('two')),
        button('high', save('high', offline: {'priority': 'high'})),
      ]);
      await goes(tester, 'offline');
      for (final label in ['low', 'one', 'two', 'high']) {
        await tap(tester, label);
      }
      await goes(tester, 'online');
      expect(sent(), ['high', 'one', 'two', 'low']);
    });

    testWidgets('tries maxRetries times, then fails', (tester) async {
      answer = (_, __) => throw Exception('down');
      await show(tester, [
        button('go', save('x', offline: {'maxRetries': 2})),
        button('next', save('y', offline: {'maxRetries': 1})),
        {'type': 'text', 'text': '{{sync.status}}'},
      ]);
      await goes(tester, 'offline');
      await tap(tester, 'go');
      await tap(tester, 'next');
      network.state.value = const ConnectivityState(online: true);
      await tester.pump();
      await tester.pump();
      expect(sent(), ['x']);
      expect(find.text('syncing'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(sent(), ['x', 'x', 'y']);
      expect(logged(), hasLength(2));
      expect(find.text('error'), findsOneWidget);
    });

    testWidgets('a refusal is not tried again', (tester) async {
      answer = (_, __) =>
          throw const HostError(HostErrorCodes.permissionDenied, 'no');
      await show(tester, [button('go', save('x'))]);
      await goes(tester, 'offline');
      await tap(tester, 'go');
      await goes(tester, 'online');
      expect(sent(), ['x']);
      expect(logged(), ['x PERMISSION_DENIED']);
    });

    testWidgets('waits again when the network goes under it', (tester) async {
      answer = (_, __) {
        if (calls.length == 1) {
          network.state.value = const ConnectivityState(online: false);
          throw Exception('lost');
        }
        return {'ok': true};
      };
      await show(tester, [
        button('go', save('x', offline: {'maxRetries': 1})),
      ]);
      await tap(tester, 'go');
      expect(logged(), isEmpty);
      await goes(tester, 'online');
      expect(sent(), ['x', 'x']);
      expect(logged(), ['saved x']);
    });

    testWidgets('an action past its ttl is let go', (tester) async {
      await show(tester, [
        button('go', save('x', offline: {'ttl': 5})),
      ]);
      await goes(tester, 'offline');
      await tap(tester, 'go');
      await tester.pump(const Duration(seconds: 6));
      expect(logged(), ['x QUEUE_EXPIRED']);
      await goes(tester, 'online');
      expect(calls, isEmpty);
    });

    for (final (overflow, sentIds, failed) in [
      ('dropOldest', ['b'], 'a QUEUE_EVICTED'),
      ('rejectNewest', ['a'], 'b QUEUE_FULL'),
      ('error', ['a'], 'b QUEUE_FULL'),
    ]) {
      testWidgets('full: $overflow', (tester) async {
        await show(tester, [
          button('one', save('a')),
          button('two', save('b')),
        ], sync: {
          'queue': {'maxSize': 1, 'overflow': overflow}
        });
        await goes(tester, 'offline');
        await tap(tester, 'one');
        await tap(tester, 'two');
        expect(logged(), [failed]);
        await goes(tester, 'online');
        expect(sent(), sentIds);
      });
    }

    for (final (strategy, atOnce) in [
      ('sequential', ['a1']),
      ('parallel', ['a1', 'a2', 'b1']),
      ('smart', ['a1', 'b1']),
    ]) {
      testWidgets('sends $strategy', (tester) async {
        final open = Completer<Object?>();
        answer = (_, __) => open.future;
        await show(tester, [
          button('a1', save('a1')),
          button('a2', save('a2')),
          button('b1', save('b1', more: {'tool': 'other'})),
        ], sync: {
          'queue': {'strategy': strategy}
        });
        await goes(tester, 'offline');
        for (final label in ['a1', 'a2', 'b1']) {
          await tap(tester, label);
        }
        await goes(tester, 'online');
        expect(sent(), atOnce);
        open.complete({'ok': true});
        await tester.pumpAndSettle();
        expect(sent(), hasLength(3));
      });
    }

    testWidgets('`cancel` takes an action out of it', (tester) async {
      await show(tester, [
        button('go', save('x', more: {'id': 'job', 'cancellable': true})),
        button('stop', {'type': 'cancel', 'target': 'job'}),
      ]);
      await goes(tester, 'offline');
      await tap(tester, 'go');
      await tap(tester, 'stop');
      await goes(tester, 'online');
      expect(calls, isEmpty);
      expect(logged(), isEmpty);
    });

    testWidgets('the runtime ends with something waiting', (tester) async {
      await show(tester, [button('go', save('x'))]);
      await goes(tester, 'offline');
      await tap(tester, 'go');
      await runtime.destroy();
      network.state.value = const ConnectivityState(online: true);
      await tester.pump();
      expect(calls, isEmpty);
    });
  });

  group('a conflict', () {
    /// Refuses a write over a version that is not 2.
    Object? guard(String tool, Map<String, dynamic> params) =>
        params['version'] == 2
            ? {'ok': true}
            : throw const HostError('CONFLICT', 'changed', details: {
                'server': {'title': 'theirs', 'tag': 'kept'},
                'version': {'version': 2},
                'path': 'doc',
                'lastModified': '2020-01-01T00:00:00Z',
              });

    Map<String, dynamic> write(String? policy, [Map<String, dynamic>? more]) =>
        {
          'type': 'tool',
          'tool': 'write',
          'params': {
            'doc': {'title': 'mine', 'note': 'n'},
            'version': 1,
          },
          'offline': {
            'queue': true,
            if (policy != null) 'conflictPolicy': policy,
          },
          'onSuccess': log('saved'),
          'onError': log('{{event.code}} {{event.details.server.title}}'),
          ...?more,
        };

    for (final (policy, doc, end) in [
      ('clientWins', {'title': 'mine', 'note': 'n'}, 'saved'),
      ('lastWriteWins', {'title': 'mine', 'note': 'n'}, 'saved'),
      (
        'merge',
        {'title': 'mine', 'tag': 'kept', 'note': 'n'},
        'saved',
      ),
      ('serverWins', null, 'CONFLICT theirs'),
      (null, {'title': 'mine', 'note': 'n'}, 'saved'),
    ]) {
      testWidgets('$policy', (tester) async {
        answer = guard;
        await show(tester, [button('go', write(policy))]);
        await tap(tester, 'go');
        expect(logged(), [end]);
        expect(calls, hasLength(doc == null ? 1 : 2));
        if (doc != null) {
          expect(calls.last.$2, {'doc': doc, 'version': 2});
        }
      });
    }

    for (final (status, policy, sentTimes) in [
      (409, 'clientWins', 2),
      (412, 'clientWins', 2),
      (412, 'merge', 2),
      (412, 'serverWins', 1),
    ]) {
      testWidgets('an HTTP answer $status under $policy', (tester) async {
        final server = _Versioned(status);
        http = server;
        await show(tester, [
          button('go', {
            'type': 'client.httpRequest',
            'method': 'PUT',
            'url': 'https://example.com/doc',
            'headers': {'If-Match': 'old'},
            'body': {'title': 'mine'},
            'offline': {'queue': true, 'conflictPolicy': policy},
            'onSuccess': log('saved'),
            'onError': log('{{event.code}} {{event.details.server.tag}}'),
          }),
        ]);
        await tap(tester, 'go');
        expect(server.sent, hasLength(sentTimes));
        if (sentTimes == 1) {
          expect(logged(), ['CONFLICT kept']);
          return;
        }
        expect(logged(), ['saved']);
        expect(server.sent.last.headers['If-Match'], 'new');
        expect(jsonDecode(utf8.decode(server.sent.last.body!)), {
          'title': 'mine',
          if (policy == 'merge') 'tag': 'kept',
        });
      });
    }

    testWidgets('the application says how, an action may say otherwise',
        (tester) async {
      answer = guard;
      await show(tester, [
        button('default', write(null)),
        button('own', write('clientWins')),
      ], sync: {
        'onConflict': 'serverWins'
      });
      await tap(tester, 'default');
      await tap(tester, 'own');
      expect(logged(), ['CONFLICT theirs', 'saved']);
    });

    testWidgets('manual is the document’s to settle', (tester) async {
      answer = guard;
      const said = '{{event.conflict.path}} {{event.conflict.client.title}} '
          '{{event.conflict.server.title}}';
      await show(tester, [
        {
          ...button('go', write('manual', {'onConflict': log(said)})),
          'on': {'conflict': log('widget $said')},
        },
        button('unheard', write('manual')),
      ]);
      await tap(tester, 'go');
      expect(logged(), ['widget doc mine theirs', 'doc mine theirs']);
      await tap(tester, 'unheard');
      expect(logged().last, 'CONFLICT theirs');
    });
  });

  group('an optimistic change', () {
    Map<String, dynamic> like(Map<String, dynamic> optimistic) => {
          'type': 'tool',
          'tool': 'like',
          'optimistic': optimistic,
          'onError': log('{{likes}}'),
        };
    const up = {
      'type': 'state', 'action': 'increment', 'binding': 'likes', //
    };

    testWidgets('is there before the answer, and stays with it',
        (tester) async {
      final open = Completer<Object?>();
      answer = (_, __) => open.future;
      await show(tester, [
        button('go', like({'apply': up})),
      ], state: {
        'likes': 1
      });
      await tap(tester, 'go');
      expect(read('likes'), 2);
      open.complete({'ok': true});
      await tester.pumpAndSettle();
      expect(read('likes'), 2);
    });

    testWidgets('goes back before `onError`, leaving what came since',
        (tester) async {
      final open = Completer<Object?>();
      answer = (_, __) => open.future;
      await show(tester, [
        button(
            'go',
            like({
              'apply': [
                up,
                {
                  'type': 'state',
                  'action': 'append',
                  'binding': 'names',
                  'value': 'me',
                },
                {
                  'type': 'state',
                  'action': 'set',
                  'binding': 'mark',
                  'value': 'on',
                },
              ]
            })),
        button('more', up),
        button('name', {
          'type': 'state',
          'action': 'append',
          'binding': 'names',
          'value': 'you',
        }),
      ], state: {
        'likes': 1,
        'names': ['a'],
        'mark': 'off',
      });
      await tap(tester, 'go');
      await tap(tester, 'more');
      await tap(tester, 'name');
      expect(read('likes'), 3);
      expect(read('mark'), 'on');
      open.completeError(Exception('down'));
      await tester.pumpAndSettle();
      expect(read('likes'), 2);
      expect(read('names'), ['a', 'you']);
      expect(read('mark'), 'off');
      expect(logged(), [2]);
    });

    testWidgets('`rollback` is the document’s own way back', (tester) async {
      answer = (_, __) => throw Exception('down');
      await show(tester, [
        button(
            'go',
            like({
              'apply': up,
              'rollback': {
                'type': 'state',
                'action': 'set',
                'binding': 'likes',
                'value': 0,
              },
            })),
      ], state: {
        'likes': 5
      });
      await tap(tester, 'go');
      expect(read('likes'), 0);
    });

    for (final (moment, code, after) in [
      ('error', null, 1),
      ('error', 'CONFLICT', 2),
      ('conflict', null, 2),
      ('conflict', 'CONFLICT', 1),
      ('both', 'CONFLICT', 1),
    ]) {
      testWidgets('rollbackOn $moment, $code', (tester) async {
        answer = (_, __) => throw HostError(code ?? 'FAILED', 'x');
        await show(tester, [
          button('go', like({'apply': up, 'rollbackOn': moment})),
        ], state: {
          'likes': 1
        });
        await tap(tester, 'go');
        expect(read('likes'), after);
      });
    }
  });

  group('a widget', () {
    testWidgets('says what it is without a network', (tester) async {
      Map<String, dynamic> aware(String name, String behavior,
              [Map<String, dynamic>? more]) =>
          {
            ...button(name, log(name)),
            'offlineBehavior': behavior,
            ...?more,
          };
      await show(tester, [
        aware('hides', 'hide'),
        aware('greys', 'disable', {'offlineTooltip': 'No network'}),
        aware('stays', 'cached'),
        aware('swaps', 'fallback', {
          'offlineFallback': {'type': 'text', 'text': 'instead'}
        }),
        {
          'type': 'textInput',
          'offlineBehavior': 'disable',
        },
        {
          'type': 'offlineWrapper',
          'online': {'type': 'text', 'text': 'up'},
          'offline': {'type': 'text', 'text': 'down'},
        },
        {
          'type': 'OfflineWidgetWrapper',
          'mode': 'offlineOnly',
          'online': {'type': 'text', 'text': 'never'},
          'offline': {'type': 'text', 'text': 'only down'},
        },
        {
          'type': 'offlineFallback',
          'online': {'type': 'text', 'text': 'live'},
          'offline': {'type': 'text', 'text': 'dead'},
        },
        {
          'type': 'text',
          'text': '{{runtime.networkStatus}} {{runtime.networkType}}',
        },
      ]);
      await tester.enterText(find.byType(TextField), 'half');
      for (final label in ['hides', 'greys', 'stays', 'swaps']) {
        await tap(tester, label);
      }
      expect(logged(), ['hides', 'greys', 'stays', 'swaps']);
      for (final text in ['up', 'live', 'online wifi']) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      expect(find.text('only down'), findsNothing);
      expect(find.byTooltip('No network'), findsOneWidget);

      network.state.value =
          const ConnectivityState(online: false, networkType: 'none');
      await tester.pumpAndSettle();
      expect(find.text('hides'), findsNothing);
      expect(find.text('swaps'), findsNothing);
      for (final text in ['instead', 'down', 'only down', 'dead', 'half']) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      expect(find.text('offline none'), findsOneWidget);
      await tester.tap(find.text('greys'), warnIfMissed: false);
      await tap(tester, 'stays');
      expect(logged().skip(4), ['stays']);

      await goes(tester, 'online');
      expect(find.text('hides'), findsOneWidget);
      expect(find.text('half'), findsOneWidget);
    });

    testWidgets('and the page hears the network change', (tester) async {
      await show(tester, [
        {'type': 'text', 'text': 'x'}
      ], page: {
        'on': {
          'connectivityChange': {
            'when': "{{event.data.status === 'offline'}}",
            'action': log('{{event.data.status}} {{event.data.type}}'),
          }
        }
      });
      await goes(tester, 'offline');
      await goes(tester, 'online');
      expect(logged(), ['offline wifi']);
    });
  });
}

class _Network implements ConnectivityPort {
  @override
  final ValueNotifier<ConnectivityState> state = ValueNotifier(
      const ConnectivityState(online: true, networkType: 'wifi'));
}

/// Takes a write only over the version `new`.
class _Versioned implements HttpPort {
  _Versioned(this.status);

  final int status;
  final List<HttpExchange> sent = [];

  @override
  Future<HttpAnswer> send(HostRequest request, HttpExchange exchange) async {
    sent.add(exchange);
    final current = exchange.headers['If-Match'] == 'new';
    return HttpAnswer(
      status: current ? 200 : status,
      headers: const {
        'content-type': 'application/json',
        'etag': 'new',
        'last-modified': 'Wed, 01 Jan 2020 00:00:00 GMT',
      },
      body: utf8.encode(current ? '{}' : '{"title":"theirs","tag":"kept"}'),
    );
  }
}
