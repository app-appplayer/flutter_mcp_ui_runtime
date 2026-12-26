import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// A host's resource part that records what the runtime asks of it.
class _Port implements ResourcePort {
  final Map<String, Object?> content = {};
  final List<String> log = [];
  final Set<String> refuseSubscribe = {};
  final Map<String, Completer<Object?>> held = {};
  final _changes = StreamController<ResourceChange>.broadcast();
  final _restored = StreamController<ResourceServer>.broadcast();

  @override
  Future<Object?> read(ResourceAddress resource) {
    log.add('read ${resource.uri}');
    final wait = held[resource.uri];
    if (wait != null) return wait.future;
    if (!content.containsKey(resource.uri)) {
      throw HostError(HostErrorCodes.notFound, 'no ${resource.uri}');
    }
    return Future.value(content[resource.uri]);
  }

  @override
  Future<void> subscribe(ResourceAddress resource) async {
    log.add('subscribe ${resource.uri}');
    if (refuseSubscribe.contains(resource.uri)) {
      throw const HostError.unsupported('cannot subscribe');
    }
  }

  @override
  Future<void> unsubscribe(ResourceAddress resource) async =>
      log.add('unsubscribe ${resource.uri}');

  @override
  Stream<ResourceChange> get changes => _changes.stream;

  @override
  Stream<ResourceServer> get restored => _restored.stream;

  final _lost = StreamController<ResourceAddress>.broadcast();
  @override
  Stream<ResourceAddress> get lost => _lost.stream;
  void lose(String uri) => _lost.add(ResourceAddress(uri));

  void changed(String uri) => _changes.add(ResourceChange(ResourceAddress(uri)));
  void pushed(String uri, Object? value) => _changes
      .add(ResourceChange.withContent(ResourceAddress(uri), value));
  void reconnect([ResourceServer server = const ResourceServer()]) =>
      _restored.add(server);

  int count(String entry) => log.where((e) => e == entry).length;
}

/// Answers with the connection of the origin it was asked for.
class _OriginPort implements ResourcePort {
  _OriginPort(this.asked);
  final List<ResourceAddress> asked;

  @override
  Future<Object?> read(ResourceAddress resource) async {
    asked.add(resource);
    return resource.origin?['connection'];
  }

  @override
  Future<void> subscribe(ResourceAddress resource) async {}

  @override
  Future<void> unsubscribe(ResourceAddress resource) async {}

  @override
  Stream<ResourceChange> get changes => const Stream.empty();

  @override
  Stream<ResourceServer> get restored => const Stream.empty();

  @override
  Stream<ResourceAddress> get lost => const Stream.empty();
}

/// Declared resources (03 §3.5.6; 04 §4.5 `refresh`; 06 §6.4).
void main() {
  Map<String, dynamic> text(String content) =>
      {'type': 'text', 'content': content};

  Map<String, dynamic> button(String label, Object click) =>
      {'type': 'button', 'label': label, 'click': click};

  Map<String, dynamic> column(List<Object> children) =>
      {'type': 'linear', 'direction': 'vertical', 'children': children};

  Future<MCPUIRuntime> open(WidgetTester tester, Map<String, dynamic> definition,
      {_Port? port}) async {
    final runtime = MCPUIRuntime();
    if (port != null) {
      runtime.engine.capabilities = RuntimeCapabilities(resources: port);
    }
    await runtime.initialize(definition,
        validateSchema: false, pageLoader: (uri) async => <String, dynamic>{});
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    return runtime;
  }

  Future<void> close(WidgetTester tester, MCPUIRuntime runtime) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await runtime.destroy();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  const shown = 'v={{resources.temp.value}} s={{resources.temp.status}} '
      'sub={{resources.temp.subscribed}} e={{resources.temp.error.code}}';

  Map<String, dynamic> single(Map<String, dynamic> declaration,
          {List<Object> more = const [], String version = '1.5'}) =>
      {
        'type': 'page',
        'version': version,
        'state': {
          'initial': {'id': 'a', 'copy': '-'},
        },
        'resources': {'temp': declaration},
        'content': column([text(shown), ...more]),
      };

  testWidgets('a declared resource is read once and nothing is subscribed',
      (tester) async {
    final port = _Port()..content['data://t'] = 21;
    final runtime =
        await open(tester, single({'uri': 'data://t'}), port: port);
    expect(find.text('v=21 s=ready sub=false e='), findsOneWidget);
    expect(port.log, ['read data://t']);
    // Nothing of it is in the document's state.
    expect(runtime.stateManager.get<dynamic>('temp'), isNull);
    expect(runtime.stateManager.get<dynamic>('resources'), isNull);
    await close(tester, runtime);
    expect(port.log, ['read data://t']);
  });

  testWidgets('`subscribe` follows the changes and ends with the scope',
      (tester) async {
    final port = _Port()..content['data://t'] = 21;
    final runtime = await open(
        tester, single({'uri': 'data://t', 'subscribe': true}),
        port: port);
    expect(find.text('v=21 s=ready sub=true e='), findsOneWidget);
    expect(port.log, ['subscribe data://t', 'read data://t']);

    // A change with no content is read again.
    port.content['data://t'] = 22;
    port.changed('data://t');
    await tester.pumpAndSettle();
    expect(find.text('v=22 s=ready sub=true e='), findsOneWidget);
    // A change that carries its content is applied as it is.
    port.pushed('data://t', 23);
    await tester.pumpAndSettle();
    expect(find.text('v=23 s=ready sub=true e='), findsOneWidget);
    expect(port.count('read data://t'), 2);

    await close(tester, runtime);
    expect(port.count('unsubscribe data://t'), 1);
  });

  testWidgets('a host with no resource part: failed with UNSUPPORTED',
      (tester) async {
    final runtime = await open(
        tester,
        single({
          'uri': 'data://t',
          'onError': {
            'type': 'state',
            'action': 'set',
            'binding': 'copy',
            'value': '{{event.code}}',
          },
        }, more: [text('copy={{copy}}')]));
    expect(find.text('v= s=failed sub=false e=UNSUPPORTED'), findsOneWidget);
    expect(find.text('copy=UNSUPPORTED'), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a read that fails keeps the last value and names the code',
      (tester) async {
    final port = _Port()..content['data://t'] = 21;
    final runtime = await open(
        tester,
        single({'uri': 'data://t'}, more: [
          button('again',
              {'type': 'resource', 'action': 'refresh', 'name': 'temp',
               'onError': {'type': 'state', 'action': 'set',
                           'binding': 'copy', 'value': '{{event.code}}'}}),
          text('copy={{copy}}'),
        ]),
        port: port);
    port.content.remove('data://t');
    await tap(tester, 'again');
    expect(find.text('v=21 s=failed sub=false e=NOT_FOUND'), findsOneWidget);
    expect(find.text('copy=NOT_FOUND'), findsOneWidget);
    // A read that succeeds clears the error.
    port.content['data://t'] = 30;
    await tap(tester, 'again');
    expect(find.text('v=30 s=ready sub=false e='), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a subscription that cannot be made leaves the read value',
      (tester) async {
    final port = _Port()
      ..content['data://t'] = 21
      ..refuseSubscribe.add('data://t');
    final runtime = await open(
        tester, single({'uri': 'data://t', 'subscribe': true}),
        port: port);
    expect(find.text('v=21 s=ready sub=false e='), findsOneWidget);
    await close(tester, runtime);
    expect(port.count('unsubscribe data://t'), 0);
  });

  testWidgets('`onUpdate` copies the value into state to edit', (tester) async {
    final port = _Port()..content['data://t'] = {'name': 'n'};
    final runtime = await open(
        tester,
        single({
          'uri': 'data://t',
          'onUpdate': {
            'type': 'state',
            'action': 'set',
            'binding': 'copy',
            'value': '{{event.value.name}}',
          },
        }, more: [text('copy={{copy}} name={{resources.temp.value.name}}')]),
        port: port);
    expect(find.text('copy=n name=n'), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a `uri` that holds a binding follows it', (tester) async {
    final port = _Port()
      ..content['data://item/a'] = 'A'
      ..content['data://item/b'] = 'B';
    final runtime = await open(
        tester,
        single({'uri': 'data://item/{{id}}', 'subscribe': true}, more: [
          button('next',
              {'type': 'state', 'action': 'set', 'binding': 'id', 'value': 'b'}),
        ]),
        port: port);
    expect(find.text('v=A s=ready sub=true e='), findsOneWidget);
    await tap(tester, 'next');
    expect(find.text('v=B s=ready sub=true e='), findsOneWidget);
    expect(port.count('unsubscribe data://item/a'), 1);
    expect(port.count('subscribe data://item/b'), 1);
    // A change of the earlier resource is not applied.
    port.pushed('data://item/a', 'late');
    await tester.pumpAndSettle();
    expect(find.text('v=B s=ready sub=true e='), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a connection restored to another server reads nothing again',
      (tester) async {
    final port = _Port()..content['data://t'] = 1;
    final runtime = await open(
        tester, single({'uri': 'data://t', 'subscribe': true}),
        port: port);
    port.content['data://t'] = 2;
    port.reconnect(const ResourceServer(serverId: 'another'));
    port.reconnect(const ResourceServer(origin: {'connection': 'another'}));
    await tester.pumpAndSettle();
    expect(find.text('v=1 s=ready sub=true e='), findsOneWidget,
        reason: 'the server this resource is on was not interrupted');
    expect(port.count('read data://t'), 1);
    expect(port.count('subscribe data://t'), 1);
    await close(tester, runtime);
  });

  testWidgets('a restored connection reads again and subscribes again',
      (tester) async {
    final port = _Port()..content['data://t'] = 1;
    final runtime = await open(
        tester, single({'uri': 'data://t', 'subscribe': true}),
        port: port);
    port.content['data://t'] = 2;
    port.reconnect();
    await tester.pumpAndSettle();
    expect(find.text('v=2 s=ready sub=true e='), findsOneWidget);
    expect(port.count('subscribe data://t'), 2);
    await close(tester, runtime);
  });

  testWidgets(
      'a lost subscription reads as not subscribed and keeps the value',
      (tester) async {
    final port = _Port()..content['data://t'] = 1;
    final runtime = await open(
        tester, single({'uri': 'data://t', 'subscribe': true}),
        port: port);
    expect(find.text('v=1 s=ready sub=true e='), findsOneWidget);

    port.lose('data://t');
    await tester.pumpAndSettle();
    expect(find.text('v=1 s=ready sub=false e='), findsOneWidget);
    // Nothing is asked of the host for it.
    expect(port.count('subscribe data://t'), 1);
    expect(port.count('read data://t'), 1);

    // A change that arrives proves the subscription is carried again.
    port.pushed('data://t', 2);
    await tester.pumpAndSettle();
    expect(find.text('v=2 s=ready sub=true e='), findsOneWidget);

    // A restored connection ends the loss too.
    port.lose('data://t');
    await tester.pumpAndSettle();
    expect(find.text('v=2 s=ready sub=false e='), findsOneWidget);
    port.content['data://t'] = 3;
    port.reconnect();
    await tester.pumpAndSettle();
    expect(find.text('v=3 s=ready sub=true e='), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a loss touches only the resource it names', (tester) async {
    final port = _Port()..content['data://t'] = 1;
    final runtime = await open(
        tester, single({'uri': 'data://t', 'subscribe': true}),
        port: port);
    port.lose('data://other');
    await tester.pumpAndSettle();
    expect(find.text('v=1 s=ready sub=true e='), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a resource read once is not marked by a loss', (tester) async {
    final port = _Port()..content['data://t'] = 1;
    final runtime =
        await open(tester, single({'uri': 'data://t'}), port: port);
    port.lose('data://t');
    await tester.pumpAndSettle();
    expect(find.text('v=1 s=ready sub=false e='), findsOneWidget);
    port.pushed('data://t', 9);
    await tester.pumpAndSettle();
    expect(find.text('v=1 s=ready sub=false e='), findsOneWidget);
    await close(tester, runtime);
  });

  for (final version in ['1.5', '1.4']) {
    testWidgets(
        '$version: a page holds its resource while it is mounted, and reads '
        'its application\'s', (tester) async {
      final port = _Port()
        ..content['data://app'] = 'APP'
        ..content['data://live'] = 'L0';
      Map<String, dynamic> go(String action, [String? route]) => {
            'type': 'navigation',
            'action': action,
            if (route != null) 'route': route,
          };
      final runtime = await open(
          tester,
          {
            'type': 'application',
            'title': 't',
            'version': version,
            'initialRoute': '/a',
            'resources': {
              'shared': {'uri': 'data://app'},
              'live': {'uri': 'data://live', 'subscribe': true},
            },
            'routes': {
              '/a': {
                'type': 'page',
                'content': column([
                  text('A {{resources.shared.value}} {{resources.live.value}} '
                      '[{{resources.own.value}}]'),
                  button('push', go('push', '/b')),
                ]),
              },
              '/b': {
                'type': 'page',
                'resources': {
                  'own': {'uri': 'data://live', 'subscribe': true},
                },
                'content': column([
                  text('B {{resources.shared.value}} {{resources.own.value}}'),
                  button('pop', go('pop')),
                ]),
              },
            },
          },
          port: port);
      expect(find.text('A APP L0 []'), findsOneWidget);
      await tap(tester, 'push');
      expect(find.text('B APP L0'), findsOneWidget);
      // One URI two declarations subscribe to is subscribed once.
      expect(port.count('subscribe data://live'), 1);
      port.pushed('data://live', 'L1');
      await tester.pumpAndSettle();
      expect(find.text('B APP L1'), findsOneWidget);

      await tap(tester, 'pop');
      expect(find.text('A APP L1 []'), findsOneWidget);
      // The application still holds it.
      expect(port.count('unsubscribe data://live'), 0);
      await close(tester, runtime);
      expect(port.count('unsubscribe data://live'), 1);
    });
  }

  testWidgets('an answer that arrives after the page left is dropped',
      (tester) async {
    final port = _Port()..held['data://slow'] = Completer<Object?>();
    final runtime = await open(
        tester,
        {
          'type': 'application',
          'title': 't',
          'version': '1.5',
          'initialRoute': '/a',
          'state': {
            'initial': {'seen': '-'},
          },
          'routes': {
            '/a': {
              'type': 'page',
              'content': column([
                text('A seen={{app.seen}}'),
                button('push',
                    {'type': 'navigation', 'action': 'push', 'route': '/b'}),
              ]),
            },
            '/b': {
              'type': 'page',
              'resources': {
                'slow': {
                  'uri': 'data://slow',
                  'onUpdate': {
                    'type': 'state',
                    'action': 'set',
                    'binding': 'app.seen',
                    'value': 'late',
                  },
                },
              },
              'content': column([
                text('B {{resources.slow.status}}'),
                button('pop', {'type': 'navigation', 'action': 'pop'}),
              ]),
            },
          },
        },
        port: port);
    await tap(tester, 'push');
    expect(find.text('B loading'), findsOneWidget);
    await tap(tester, 'pop');
    port.held['data://slow']!.complete('value');
    await tester.pumpAndSettle();
    expect(find.text('A seen=-'), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('an embedded application and its page read what they declare',
      (tester) async {
    final port = _Port()
      ..content['data://in'] = 'IN'
      ..content['data://page'] = 'PG'
      ..content['data://out'] = 'OUT';
    final runtime = await open(
        tester,
        {
          'type': 'page',
          'version': '1.5',
          'resources': {
            'outer': {'uri': 'data://out'},
          },
          'content': column([
            text('outer={{resources.outer.value}}'),
            {
              'type': 'conditional',
              'condition': '{{shown != false}}',
              'then': {
                'type': 'view',
                'source': {
                  'type': 'application',
                  'title': 'in',
                  'version': '1.5',
                  'initialRoute': '/a',
                  'resources': {
                    'inner': {'uri': 'data://in', 'subscribe': true},
                  },
                  'routes': {
                    '/a': {
                      'type': 'page',
                      'resources': {
                        'mine': {'uri': 'data://page', 'subscribe': true},
                      },
                      'content': text('in={{resources.inner.value}} '
                          'mine={{resources.mine.value}} '
                          'outer=[{{resources.outer.value}}]'),
                    },
                  },
                },
              },
            },
            button('hide', {
              'type': 'state',
              'action': 'set',
              'binding': 'shown',
              'value': false,
            }),
          ]),
        },
        port: port);
    expect(find.text('outer=OUT'), findsOneWidget);
    // What the document around declares is not the embedded definition's.
    expect(find.text('in=IN mine=PG outer=[]'), findsOneWidget);
    port.pushed('data://page', 'PG2');
    await tester.pumpAndSettle();
    expect(find.text('in=IN mine=PG2 outer=[]'), findsOneWidget);
    await tap(tester, 'hide');
    expect(port.count('unsubscribe data://in'), 1);
    expect(port.count('unsubscribe data://page'), 1);
    await close(tester, runtime);
  });

  testWidgets('a resource action that fails carries a code', (tester) async {
    Map<String, dynamic> act(String action, String label) => button(label, {
          'type': 'resource',
          'action': action,
          'uri': 'data://x',
          'binding': 'x',
          'onError': {
            'type': 'state',
            'action': 'set',
            'binding': 'copy',
            'value': '$label {{event.code}}',
          },
        });
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'version': '1.5',
      'state': {
        'initial': {'copy': '-'},
      },
      'content': column([
        text('copy={{copy}}'),
        act('read', 'r'),
        act('subscribe', 's'),
      ]),
    }, validateSchema: false, pageLoader: (uri) async => <String, dynamic>{});
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    // No handler at all.
    await tap(tester, 'r');
    expect(find.text('copy=r UNSUPPORTED'), findsOneWidget);
    await tap(tester, 's');
    expect(find.text('copy=s UNSUPPORTED'), findsOneWidget);
    await close(tester, runtime);

    final coded = MCPUIRuntime();
    await coded.initialize({
      'type': 'page',
      'version': '1.5',
      'state': {
        'initial': {'copy': '-'},
      },
      'content': column([text('copy={{copy}}'), act('read', 'r'), act('list', 'l')]),
    }, validateSchema: false, pageLoader: (uri) async => <String, dynamic>{});
    await tester.pumpWidget(MaterialApp(
        home: coded.buildUI(
      onResourceRead: (uri, binding) async =>
          throw const HostError(HostErrorCodes.notFound, 'no such resource'),
      onResourceList: (uri, binding) async => throw StateError('broken'),
    )));
    await tester.pumpAndSettle();
    await tap(tester, 'r');
    expect(find.text('copy=r NOT_FOUND'), findsOneWidget);
    await tap(tester, 'l');
    expect(find.text('copy=l FAILED'), findsOneWidget);
    await close(tester, coded);
  });

  for (final version in ['1.5', '1.4']) {
    testWidgets(
        '$version: with the resource part, `subscribe`, `read` and '
        '`unsubscribe` actions go through it and write where they ran',
        (tester) async {
      final port = _Port()
        ..content['data://live'] = 'L0'
        ..content['data://one'] = 'R';
      Map<String, dynamic> res(String action, String uri, [String? binding]) =>
          {
            'type': 'resource',
            'action': action,
            'uri': uri,
            if (binding != null) 'binding': binding,
          };
      final callbacks = <String>[];
      final runtime = MCPUIRuntime()
        ..engine.capabilities = RuntimeCapabilities(resources: port);
      await runtime.initialize({
        'type': 'application',
        'title': 't',
        'version': version,
        'initialRoute': '/a',
        'resources': {
          'same': {'uri': 'data://live', 'subscribe': true},
        },
        'routes': {
          '/a': {
            'type': 'page',
            'state': {
              'initial': {'live': '-', 'one': '-'},
            },
            'lifecycle': {
              'onReady': [res('subscribe', 'data://live', 'live')],
            },
            'content': column([
              text('live={{live}} one={{one}} same={{resources.same.value}}'),
              button('read', res('read', 'data://one', 'one')),
              button('stop', res('unsubscribe', 'data://live')),
            ]),
          },
        },
      }, validateSchema: false, pageLoader: (uri) async => <String, dynamic>{});
      await tester.pumpWidget(MaterialApp(
          home: runtime.buildUI(
        // The part answers; the callbacks are not asked.
        onResourceSubscribe: (uri, binding) async => callbacks.add(uri),
        onResourceRead: (uri, binding) async => callbacks.add(uri),
        onResourceUnsubscribe: (uri) async => callbacks.add(uri),
      )));
      await tester.pumpAndSettle();
      expect(find.text('live=L0 one=- same=L0'), findsOneWidget);
      // The declaration and the action share one subscription.
      expect(port.count('subscribe data://live'), 1);
      await tap(tester, 'read');
      port.pushed('data://live', 'L1');
      await tester.pumpAndSettle();
      expect(find.text('live=L1 one=R same=L1'), findsOneWidget);
      // The page's names are the page's from 1.5 on.
      expect(runtime.stateManager.get<dynamic>('live'),
          version == '1.5' ? isNull : 'L1');

      await tap(tester, 'stop');
      port.pushed('data://live', 'L2');
      await tester.pumpAndSettle();
      expect(find.text('live=L1 one=R same=L2'), findsOneWidget);
      // The declaration still holds the server's subscription.
      expect(port.count('unsubscribe data://live'), 0);
      expect(callbacks, isEmpty);
      await close(tester, runtime);
      expect(port.count('unsubscribe data://live'), 1);
    });
  }

  testWidgets('through the part, a subscribe that fails names its code',
      (tester) async {
    final port = _Port();
    final runtime = await open(
        tester,
        {
          'type': 'page',
          'version': '1.5',
          'state': {
            'initial': {'copy': '-'},
          },
          'content': column([
            text('copy={{copy}}'),
            button('sub', {
              'type': 'resource',
              'action': 'subscribe',
              'uri': 'data://none',
              'binding': 'x',
              'onSubscriptionError': {
                'type': 'state',
                'action': 'set',
                'binding': 'copy',
                'value': '{{event.code}}',
              },
            }),
          ]),
        },
        port: port);
    await tap(tester, 'sub');
    expect(find.text('copy=NOT_FOUND'), findsOneWidget);
    // Nothing stays subscribed after the failure.
    expect(port.count('unsubscribe data://none'), 1);
    await close(tester, runtime);
  });

  testWidgets('a `uri` that resolves to nothing is idle and reads nothing',
      (tester) async {
    final port = _Port()..content['data://item/a'] = 'A';
    final runtime = await open(
        tester,
        {
          'type': 'page',
          'version': '1.5',
          'resources': {
            'temp': {'uri': '{{where}}', 'subscribe': true},
          },
          'content': column([
            text(shown),
            button('set', {
              'type': 'state',
              'action': 'set',
              'binding': 'where',
              'value': 'data://item/a',
            }),
          ]),
        },
        port: port);
    expect(find.text('v= s=idle sub=false e='), findsOneWidget);
    expect(port.log, isEmpty);
    await tap(tester, 'set');
    expect(find.text('v=A s=ready sub=true e='), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('an answer for an earlier `uri` is not applied', (tester) async {
    final port = _Port()
      ..held['data://item/a'] = Completer<Object?>()
      ..content['data://item/b'] = 'B';
    final runtime = await open(
        tester,
        single({'uri': 'data://item/{{id}}'}, more: [
          button('next',
              {'type': 'state', 'action': 'set', 'binding': 'id', 'value': 'b'}),
        ]),
        port: port);
    expect(find.text('v= s=loading sub=false e='), findsOneWidget);
    await tap(tester, 'next');
    expect(find.text('v=B s=ready sub=false e='), findsOneWidget);
    port.held['data://item/a']!.complete('late');
    await tester.pumpAndSettle();
    expect(find.text('v=B s=ready sub=false e='), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a subscription that cannot be made runs `onError` with its code',
      (tester) async {
    final port = _Port()
      ..content['data://t'] = 21
      ..refuseSubscribe.add('data://t');
    final runtime = await open(
        tester,
        single({
          'uri': 'data://t',
          'subscribe': true,
          'onError': {
            'type': 'state',
            'action': 'set',
            'binding': 'copy',
            'value': '{{event.code}} {{event.uri}}',
          },
        }, more: [text('copy={{copy}}')]),
        port: port);
    expect(find.text('copy=UNSUPPORTED data://t'), findsOneWidget);
    expect(find.text('v=21 s=ready sub=false e='), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('`onUpdate` runs for each value, with `event.uri`',
      (tester) async {
    final port = _Port()..content['data://t'] = 1;
    final runtime = await open(
        tester,
        single({
          'uri': 'data://t',
          'subscribe': true,
          'onUpdate': {
            'type': 'state',
            'action': 'set',
            'binding': 'copy',
            'value': '{{event.value}}@{{event.uri}}',
          },
        }, more: [text('copy={{copy}}')]),
        port: port);
    expect(find.text('copy=1@data://t'), findsOneWidget);
    port.pushed('data://t', 2);
    await tester.pumpAndSettle();
    expect(find.text('copy=2@data://t'), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('`refresh`: a name nothing declares fails with NOT_FOUND, and '
      'a read that arrives runs `onSuccess`', (tester) async {
    final port = _Port()..content['data://t'] = 1;
    Map<String, dynamic> refresh(String name) => {
          'type': 'resource',
          'action': 'refresh',
          'name': name,
          'onSuccess': {
            'type': 'state',
            'action': 'set',
            'binding': 'copy',
            'value': 'ok',
          },
          'onError': {
            'type': 'state',
            'action': 'set',
            'binding': 'copy',
            'value': '{{event.code}}',
          },
        };
    final runtime = await open(
        tester,
        single({'uri': 'data://t'}, more: [
          text('copy={{copy}}'),
          button('none', refresh('nothing')),
          button('temp', refresh('temp')),
        ]),
        port: port);
    await tap(tester, 'none');
    expect(find.text('copy=NOT_FOUND'), findsOneWidget);
    port.content['data://t'] = 2;
    await tap(tester, 'temp');
    expect(find.text('copy=ok'), findsOneWidget);
    expect(find.text('v=2 s=ready sub=false e='), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a page\'s declaration is read where its application declares '
      'the same name', (tester) async {
    final port = _Port()
      ..content['data://app'] = 'APP'
      ..content['data://page'] = 'PAGE';
    final runtime = await open(
        tester,
        {
          'type': 'application',
          'title': 't',
          'version': '1.5',
          'initialRoute': '/a',
          'resources': {
            'x': {'uri': 'data://app'},
          },
          'routes': {
            '/a': {
              'type': 'page',
              'resources': {
                'x': {'uri': 'data://page'},
              },
              'content': text('x={{resources.x.value}}'),
            },
          },
        },
        port: port);
    expect(find.text('x=PAGE'), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a page\'s declaration with a URI is `loading` on the first '
      'frame, and one with none is `idle`', (tester) async {
    final port = _Port()..content['data://page'] = 'P';
    final runtime = MCPUIRuntime()
      ..engine.capabilities = RuntimeCapabilities(resources: port);
    await runtime.initialize({
      'type': 'application',
      'title': 't',
      'version': '1.5',
      'initialRoute': '/a',
      'routes': {
        '/a': {
          'type': 'page',
          'state': {
            'initial': {'none': ''},
          },
          'resources': {
            'x': {'uri': 'data://page'},
            'y': {'uri': '{{none}}'},
          },
          'content':
              text('x={{resources.x.status}} y={{resources.y.status}}'),
        },
      },
    }, validateSchema: false, pageLoader: (uri) async => <String, dynamic>{});
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    // The first frame the page is drawn on.
    for (var i = 0; i < 5 && find.textContaining('x=').evaluate().isEmpty; i++) {
      await tester.pump();
    }
    expect(find.text('x=loading y=idle'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('x=ready y=idle'), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a runtime that ends lets go of a page still drawn, and asks '
      'its host for nothing afterwards', (tester) async {
    final port = _Port()..content['data://page'] = 'P0';
    final runtime = await open(
        tester,
        {
          'type': 'application',
          'title': 't',
          'version': '1.5',
          'initialRoute': '/a',
          'routes': {
            '/a': {
              'type': 'page',
              'resources': {
                'x': {'uri': 'data://page', 'subscribe': true},
              },
              'content': text('x={{resources.x.value}}'),
            },
          },
        },
        port: port);
    expect(find.text('x=P0'), findsOneWidget);

    // The host ends the runtime while the page is still on screen.
    await runtime.destroy();
    final atEnd = List<String>.of(port.log);
    expect(atEnd.where((line) => line.startsWith('unsubscribe')), hasLength(1));

    port.pushed('data://page', 'P1');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(port.log, atEnd);
  });

  testWidgets('a part supplied after the application started is read then',
      (tester) async {
    final port = _Port()..content['data://t'] = 5;
    final runtime = await open(tester, single({'uri': 'data://t'}));
    expect(find.text('v= s=failed sub=false e=UNSUPPORTED'), findsOneWidget);
    runtime.engine.capabilities = RuntimeCapabilities(resources: port);
    await tester.pumpAndSettle();
    expect(find.text('v=5 s=ready sub=false e='), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('a definition with `resources` passes schema validation',
      (tester) async {
    final port = _Port()..content['data://t'] = 1;
    final runtime = MCPUIRuntime()
      ..engine.capabilities = RuntimeCapabilities(resources: port);
    await runtime.initialize({
      'type': 'page',
      'version': '1.5',
      'resources': {
        'temp': {'uri': 'data://t', 'subscribe': true},
      },
      'content': text('v={{resources.temp.value}}'),
    }, pageLoader: (uri) async => <String, dynamic>{});
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    expect(find.text('v=1'), findsOneWidget);
    await close(tester, runtime);
  });

  testWidgets('through the part: `autoUnsubscribe` ends with the page, a '
      'second subscribe takes the place of the first, a change with no '
      'content is read again, a read that fails names its code',
      (tester) async {
    final port = _Port()..content['data://live'] = 'L0';
    Map<String, dynamic> go(String action, [String? route]) => {
          'type': 'navigation',
          'action': action,
          if (route != null) 'route': route,
        };
    final sub = {
      'type': 'resource',
      'action': 'subscribe',
      'uri': 'data://live',
      'binding': 'live',
      'autoUnsubscribe': true,
    };
    final runtime = await open(
        tester,
        {
          'type': 'application',
          'title': 't',
          'version': '1.5',
          'initialRoute': '/a',
          'routes': {
            '/a': {
              'type': 'page',
              'state': {
                'initial': {'copy': '-'},
              },
              'content': column([
                text('A copy={{copy}}'),
                button('push', go('push', '/b')),
                button('bad', {
                  'type': 'resource',
                  'action': 'read',
                  'uri': 'data://none',
                  'binding': 'x',
                  'onError': {
                    'type': 'state',
                    'action': 'set',
                    'binding': 'copy',
                    'value': '{{event.code}}',
                  },
                }),
              ]),
            },
            '/b': {
              'type': 'page',
              'state': {
                'initial': {'live': '-'},
              },
              'lifecycle': {
                'onReady': [sub],
              },
              'content': column([
                text('B live={{live}}'),
                button('again', sub),
                button('pop', go('pop')),
              ]),
            },
          },
        },
        port: port);
    await tap(tester, 'bad');
    expect(find.text('A copy=NOT_FOUND'), findsOneWidget);
    await tap(tester, 'push');
    expect(find.text('B live=L0'), findsOneWidget);
    port.content['data://live'] = 'L1';
    port.changed('data://live');
    await tester.pumpAndSettle();
    expect(find.text('B live=L1'), findsOneWidget);
    // The second takes the first's place: the server is asked once more and
    // the earlier one is let go.
    await tap(tester, 'again');
    expect(port.count('subscribe data://live'), 2);
    expect(port.count('unsubscribe data://live'), 1);
    await tap(tester, 'pop');
    await tester.pump(const Duration(seconds: 1));
    expect(port.count('unsubscribe data://live'), 2);
    await close(tester, runtime);
  });

  testWidgets('a definition embedded from another origin is asked for with '
      'that origin', (tester) async {
    final asked = <ResourceAddress>[];
    final port = _OriginPort(asked);
    final runtime = MCPUIRuntime()
      ..engine.capabilities = RuntimeCapabilities(resources: port);
    await runtime.initialize({
      'type': 'page',
      'version': '1.5',
      'content': {
        'type': 'view',
        'source': {
          r'$ref': 'ui://app',
          'from': {'connection': 'dev-1'},
        },
      },
    }, validateSchema: false, pageLoader: (uri) async => <String, dynamic>{});
    runtime.registerDefinitionResolver((uri, origin) async => {
          'type': 'page',
          'version': '1.5',
          'resources': {
            'r': {'uri': 'data://dev'},
          },
          'lifecycle': {
            'onReady': [
              {
                'type': 'resource',
                'action': 'read',
                'uri': 'data://act',
                'binding': 'got',
              },
            ],
          },
          'content': text('in={{resources.r.value}} got={{got}}'),
        });
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    expect(find.text('in=dev-1 got=dev-1'), findsOneWidget);
    expect(asked.map((a) => a.uri).toSet(), {'data://dev', 'data://act'});
    expect(asked.every((a) => a.origin?['connection'] == 'dev-1'), isTrue);
    await close(tester, runtime);
  });

  testWidgets('an application with `resources` passes schema validation',
      (tester) async {
    final port = _Port()..content['data://t'] = 1;
    final runtime = MCPUIRuntime()
      ..engine.capabilities = RuntimeCapabilities(resources: port);
    await runtime.initialize({
      'type': 'application',
      'title': 't',
      'version': '1.5',
      'initialRoute': '/a',
      'resources': {
        'temp': {'uri': 'data://t'},
      },
      'routes': {
        '/a': {
          'type': 'page',
          'content': text('v={{resources.temp.value}}'),
        },
      },
    }, pageLoader: (uri) async => <String, dynamic>{});
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    expect(find.text('v=1'), findsOneWidget);
    await close(tester, runtime);
  });

  for (final version in ['1.5', '1.4']) {
    testWidgets(
        '$version: what a `read` answered through a subscription keeps of an '
        'array, and whether a change is counted', (tester) async {
      final port = _Port()..content['data://live'] = 'L0';
      Map<String, dynamic> page() => {
            'type': 'page',
            'version': version,
            'state': {
              'initial': {'notificationCount': 0, 'live': '-'},
            },
            'content': column([
              text('n={{notificationCount}} got={{got}} live={{live}}'),
              button('read', {
                'type': 'resource',
                'action': 'read',
                'uri': 'data://array',
                'binding': 'got',
              }),
              button('sub', {
                'type': 'resource',
                'action': 'subscribe',
                'uri': 'data://live',
                'binding': 'live',
              }),
            ]),
          };
      // A host that only subscribes: the read goes through its callback.
      final old = MCPUIRuntime();
      await old.initialize(page(),
          validateSchema: false,
          pageLoader: (uri) async => <String, dynamic>{});
      await tester.pumpWidget(MaterialApp(
          home: old.buildUI(
        onResourceSubscribe: (uri, binding) async =>
            old.writeResource(uri, binding, ['first', 'second']),
      )));
      await tester.pumpAndSettle();
      await tap(tester, 'read');
      expect(
          find.text(version == '1.5'
              ? 'n=0 got=[first, second] live=-'
              : 'n=0 got=first live=-'),
          findsOneWidget);
      await close(tester, old);

      // A host with the part: a change is counted below 1.5 only.
      final runtime = await open(tester, page(), port: port);
      await tap(tester, 'sub');
      expect(find.text('n=0 got= live=L0'), findsOneWidget);
      port.pushed('data://live', 'L1');
      await tester.pumpAndSettle();
      expect(
          find.text(version == '1.5'
              ? 'n=0 got= live=L1'
              : 'n=1 got= live=L1'),
          findsOneWidget);
      await close(tester, runtime);
    });
  }

  testWidgets('a path under `resources` that names no declaration is state',
      (tester) async {
    final runtime = await open(tester, {
      'type': 'page',
      'version': '1.4',
      'state': {
        'initial': {
          'resources': {'mine': 'own'},
        },
      },
      'content': text('r={{resources.mine}}'),
    });
    expect(find.text('r=own'), findsOneWidget);
    await close(tester, runtime);
  });
}
