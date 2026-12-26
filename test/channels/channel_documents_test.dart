// What a document's channels deliver, when they start and stop, and where
// their callbacks run (08 §8.6), each through a whole document.
import 'support/channel_document.dart';

void main() {
  group('payloads', () {
    documentTest('of a watch and of a monitor are JSON maps', (t, h) async {
      await h.open(
          t,
          page({
            'f': fw('./c', more: {'onMessage': ev('m', '{{event.payload}}')}),
            'sm': {
              'type': 'client.systemMonitor',
              'params': {'metrics': ['cpu'], 'interval': 1000},
              'lifecycle': auto,
            },
          }, [
            txt('p={{channels.f.path}}'),
            txt('t={{channels.f.lastMessage.payload.type}}'),
            txt('CPU {{channels.sm.cpu}}%'),
          ], state: {'m': []}));
      h.files.streams['./c']!
          .add(const FileChange(type: 'modify', path: './c'));
      h.facts.c!.add({'cpu': 42});
      await h.settle();
      expect((h.st('m') as List).single, isA<Map>());
      expect(h.texts(), ['p=./c', 't=modified', 'CPU 42%']);
    });

    documentTest('of a socket are the parsed frame from 1.5', (t, h) async {
      await h.open(
          t,
          page({
            'c': ws('w', more: {
              'onMessage':
                  ev('m', '{{event.payload}}|{{event.message.price}}'),
            }),
          }, [txt('{{channels.c.price}}')], state: {'m': []}));
      expect(h.st('m'), isEmpty, reason: 'a notice is no message');
      h.sockets.socks.first.c.add('{"price":7}');
      await h.settle();
      expect(h.texts(), ['7']);
      expect(h.st('m'), hasLength(1));
      expect((h.st('m') as List).single, endsWith('|7'));
      h.sockets.socks.first.c.add('{"type":"channel.message","id":"x",'
          '"channel":"c","direction":"server-to-client",'
          '"payload":{"price":9},"sequence":5}');
      await h.settle();
      expect(h.texts(), ['9'], reason: 'an envelope is unwrapped');
    });

    documentTest('of a socket keep their shape before 1.5', (t, h) async {
      await h.open(
          t,
          page({'c': ws('w')}, [txt('{{channels.c.data.price}}')], v: '1.4'));
      h.sockets.socks.first.c.add('{"price":7}');
      await h.settle();
      expect(h.texts(), ['7']);
    });

    documentTest('are written to `binding`', (t, h) async {
      await h.open(
          t, page({'f': fw('./c', more: {'binding': 'b'})}, [txt('{{b.path}}')]));
      h.files.streams['./c']!
          .add(const FileChange(type: 'modify', path: './c'));
      await h.settle();
      expect(h.texts(), ['./c']);
    });

    documentTest('sent as the stream opens are delivered', (t, h) async {
      await h.open(
          t,
          page({
            'c': stream('q://', more: {'onMessage': ev('m', '{{data}}')}),
            'd': stream('e://', more: {'onError': ev('e', '{{event.message}}')}),
          }, [txt('x')], state: {'m': [], 'e': []}));
      h.rt.registerStreamSource('q', (u, p) => Stream.fromIterable([1, 2, 3]));
      h.rt.registerStreamSource('e', (u, p) => Stream.error('bad'));
      await h.act(chan('start', 'c'));
      await h.act(chan('start', 'd'));
      expect(h.st('m'), [1, 2, 3]);
      expect(h.st('e'), ['bad']);
      expect(stateOf(h, 'c'), 'disconnected');
    });

    for (final v in ['1.5', '1.4']) {
      documentTest('follow `events` and `pattern` in $v', (t, h) async {
        await h.open(
            t,
            page({
              'f': {
                'type': 'client.watchFile',
                'params': {'path': './c', 'events': ['delete', 'rename']},
                'lifecycle': auto,
                'onMessage': ev('m', '{{event.payload.type}}'),
              },
              'd': {
                'type': 'client.watchDirectory',
                'params': {'path': './d', 'pattern': '*.json'},
                'lifecycle': auto,
                'onMessage': ev('n', '{{event.payload.path}}'),
              },
            }, [txt('x')], v: v, state: {'m': [], 'n': []}));
        for (final type in ['modify', 'move', 'delete']) {
          h.files.streams['./c']!.add(FileChange(type: type, path: './c'));
        }
        for (final path in ['./d/a.txt', './d/a.json']) {
          h.files.streams['./d']!.add(FileChange(type: 'modify', path: path));
        }
        await h.settle();
        if (v == '1.5') {
          expect(h.st('m'), ['renamed', 'deleted']);
          expect(h.st('n'), ['./d/a.json']);
        } else {
          expect(h.st('m'), ['modified', 'modified', 'deleted']);
          expect(h.st('n'), ['./d/a.txt', './d/a.json']);
        }
      });
    }
  });

  group('a transport that never closes', () {
    // Past the time a close is waited for.
    Future<void> wait(WidgetTester t, H h) async {
      await h.settle();
      await t.pump(const Duration(seconds: 6));
      await h.settle();
    }

    for (final action in ['stop', 'restart', 'toggle']) {
      documentTest('keeps no start waiting after $action', (t, h) async {
        await h.open(
            t,
            page({'c': ws('w')}, [
              txt('{{channels.c.state}}'),
              {
                'type': 'button',
                'label': 'go',
                'click': {
                  'type': 'channel',
                  'action': action,
                  'channel': 'c',
                  'onSuccess': append('done', 1),
                },
              },
              {
                'type': 'button',
                'label': 'start',
                'click': {'type': 'channel', 'action': 'start', 'channel': 'c'},
              },
            ], state: {'done': []}));
        h.sockets.socks.single.silent = true;
        await t.tap(find.text('go'));
        await t.pump();
        if (action != 'restart') {
          await t.tap(find.text('start'));
          await t.pump();
        }
        expect(h.sockets.socks, hasLength(1));
        await wait(t, h);
        expect(h.sockets.socks, hasLength(2));
        expect(h.texts(), contains('connected'));
        expect(h.st('done'), [1]);
      });
    }

    documentTest('is a watch as well', (t, h) async {
      await h.open(
          t,
          page({
            'c': {'type': 'client.watchFile', 'path': '/a', 'lifecycle': auto},
          }, [
            txt('{{channels.c.state}}'),
            {
              'type': 'button',
              'label': 'go',
              'click': {'type': 'channel', 'action': 'restart', 'channel': 'c'},
            },
          ]));
      expect(h.files.opens, 1);
      h.files.closeHangs = true;
      await t.tap(find.text('go'));
      await t.pump();
      await wait(t, h);
      expect(h.files.opens, 2);
      expect(h.texts(), contains('connected'));
      h.files.closeHangs = false;
    });
  });

  group('a socket that cannot be opened', () {
    Future<void> fail(WidgetTester t, H h, String version,
        {Map<String, dynamic> life = auto, Map<String, dynamic>? params}) async {
      h.sockets.fail = const HostError('NETWORK_ERROR', 'down');
      await h.open(
          t,
          page({
            'c': ws('w', life: life, more: {
              if (params != null) 'params': params,
              'onError': append('e', '{{event.code}}'),
            }),
          }, [txt('{{channels.c.state}}')], v: version, state: {'e': []}));
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(seconds: 1));
      }
    }

    for (final (name, life, params) in [
      ('says nothing of a restart', auto, null),
      ('declines it', {...auto, 'restartOnError': false}, null),
      ('writes autoReconnect', auto, {'autoReconnect': true}),
    ]) {
      documentTest('is not tried again in 1.5 where the document $name',
          (t, h) async {
        await fail(t, h, '1.5', life: life, params: params);
        expect(h.sockets.reqs, hasLength(1));
        expect(h.st('e'), hasLength(1));
        expect(h.texts(), contains('failed'));
      });
    }

    documentTest('is tried again as restartOnError says in 1.5', (t, h) async {
      await fail(t, h, '1.5',
          life: {...auto, 'restartOnError': true, 'maxRestarts': 2});
      expect(h.sockets.reqs, hasLength(3));
      expect(h.texts(), contains('failed'));
    });

    documentTest('is tried again by itself in 1.4', (t, h) async {
      await fail(t, h, '1.4');
      expect(h.sockets.reqs, hasLength(6));
    });

    documentTest('is not in 1.4 where autoReconnect is false', (t, h) async {
      await fail(t, h, '1.4', params: {'autoReconnect': false});
      expect(h.sockets.reqs, hasLength(1));
    });
  });

  group('the state of a channel nobody started is drawn', () {
    final idle = {
      'live': ws('a', life: const {'autoStart': false}),
    };
    final shown = [
      txt('{{channels.live.state}}'),
      txt('s={{channels.live.state}}'),
      txt("{{channels.live.state == 'disconnected' ? 'idle' : 'other'}}"),
    ];
    // Without the title of the page.
    Iterable<String?> body(H h) => h.texts().where((text) => text != 'P');
    const drawn = ['disconnected', 's=disconnected', 'idle'];

    for (final v in ['1.5', '1.4']) {
      documentTest('on a page of an application in $v', (t, h) async {
        await h.open(t, app(['/a'], v: v),
            pages: {'ui://a': page(idle, shown, v: v)});
        expect(body(h), drawn);
      });

      documentTest('in an embedded view in $v', (t, h) async {
        await h.open(
            t,
            page({}, [
              {'type': 'view', 'source': page(idle, shown, v: v)},
            ], v: v));
        expect(body(h), drawn);
      });
    }

    documentTest('after another page released it, and declared it anew',
        (t, h) async {
      final own = {
        'live': ws('a', life: const {'autoDispose': true}),
      };
      final other = {
        'live': ws('b', life: const {'autoStart': false}),
      };
      await h.open(t, app(['/a', '/b', '/c']), pages: {
        'ui://a': page(own, shown),
        'ui://b': page({}, shown),
        'ui://c': page(other, shown),
      });
      expect(body(h), drawn);
      await h.go('replace', '/b');
      expect(body(h), ['stopped', 's=stopped', 'other']);
      await h.go('replace', '/c');
      expect(body(h), drawn);
    });
  });

  for (final v in ['1.5', '1.4']) {
    documentTest('a tick and a reading hold what their type has in $v',
        (t, h) async {
      await h.open(
          t,
          page({
            'p': {
              'type': 'client.poll',
              'params': {'action': append('ticks', 1), 'interval': 1000},
              'lifecycle': auto,
              'onMessage': ev('polled', '{{event.payload}}'),
            },
            'sm': {
              'type': 'client.systemMonitor',
              'params': {'metrics': ['cpu'], 'interval': 1000},
              'lifecycle': auto,
              'onMessage': ev('read', '{{event.payload}}'),
            },
          }, [txt('x')], v: v, state: {'ticks': [], 'polled': [], 'read': []}));
      h.facts.c!.add({'cpu': 42, 'timestamp': 't', 'battery': 7});
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)));
      await h.settle();
      Set<Object?> keys(String list) =>
          ((h.st(list) as List).first as Map).keys.toSet();
      final is15 = v == '1.5';
      expect(keys('polled'),
          {'count', 'timestamp', if (!is15) 'action'});
      expect(keys('read'),
          is15 ? {'cpu'} : {'cpu', 'timestamp', 'battery'});
    });

    documentTest('a poll runs its action and its tool in $v', (t, h) async {
      Object? sent;
      h.rt.registerStreamSource('unused', (u, p) => const Stream.empty());
      await h.open(
          t,
          page({
            'p': {
              'type': 'client.poll',
              'params': {'action': append('ticks', 1), 'interval': 1000},
              'lifecycle': auto,
            },
            'q': {
              'type': 'client.poll',
              'tool': 'refresh',
              'params': {'interval': 1000, 'params': {'a': '{{x}}'}},
              'lifecycle': auto,
            },
          }, [txt('x')], v: v, state: {'ticks': [], 'x': 5}));
      h.rt.registerToolExecutor('refresh', (args) async {
        sent = args;
        return {};
      });
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 1500)));
      await h.settle();
      expect(h.st('ticks'), v == '1.5' ? isNotEmpty : isEmpty);
      expect(sent, v == '1.5' ? {'a': 5} : isNull);
    });
  }

  group('bindings', () {
    documentTest('index into a payload', (t, h) async {
      final c = StreamController<dynamic>.broadcast();
      await h.open(
          t,
          page({
            's': stream('x://y', more: {
              'onMessage': set_('first', '{{event.payload.items[0].n}}'),
            }),
          }, [
            txt('{{channels.s.items[0].n}}'),
            txt('n={{channels.s.items.1.n}}'),
            txt('{{first}}'),
          ]));
      h.rt.registerStreamSource('x', (u, p) => c.stream);
      await h.act(chan('start', 's'));
      c.add({'items': [{'n': 1}, {'n': 2}]});
      await h.settle();
      expect(h.texts(), ['1', 'n=2', '1']);
    });

    documentTest('read a channel whose name has dots', (t, h) async {
      await h.open(
          t,
          page({'device.7.status': ws('d', life: {})},
              [txt('{{channels.device.7.status.state}}')],
              state: {'deviceId': 7}));
      final r = await h.act(chan('start', 'device.{{deviceId}}.status'));
      expect(r.success, isTrue);
      expect(h.texts(), ['connected']);
    });

    documentTest('in what is sent and in params are resolved', (t, h) async {
      await h.open(
          t,
          page({
            'a': ws('d', life: {}, more: {'url': 'wss://{{host}}/x'}),
          }, [
            button('go', chan('send', 'a', {'payload': {'op': '{{x}}'}})),
          ], state: {'host': 'one.example', 'x': 'X'}));
      await h.act(chan('start', 'a'));
      await t.tap(find.text('go'));
      await h.settle();
      expect(h.sockets.socks.first.sent.single.toString(), contains('X'));
      await h.act(chan('stop', 'a'));
      await h.act(set_('host', 'two.example'));
      await h.act(chan('start', 'a'));
      expect(h.sockets.reqs.map((r) => r.target.uri!.host),
          ['one.example', 'two.example']);
    });
  });

  documentTest('a cancel names a run by its id', (t, h) async {
    await h.open(t, page({'c': ws('w', life: {})}, [txt('')]));
    await h.act(chan('start', 'c', {'id': 'k'}));
    expect(stateOf(h, 'c'), 'connected');
    expect((await h.act({'type': 'cancel', 'target': 'k'})).success, isTrue);
    expect(stateOf(h, 'c'), 'disconnected');
  });

  group('a page', () {
    const once = {'autoStart': true, 'autoDispose': true};

    documentTest('releases only its own channels, which read stopped',
        (t, h) async {
      await h.open(
          t, app(['/a', '/b'], channels: {'appc': fw('app', life: once)}),
          pages: {
            'ui://a': page({'ca': fw('a', life: once)}, [txt('A')]),
            'ui://b': page({'cb': fw('b', life: once)}, [
              txt('B {{channels.cb.state}} {{channels.ca.state}}'),
            ]),
          });
      await h.go('push', '/b');
      await h.go('pop');
      expect([stateOf(h, 'appc'), stateOf(h, 'ca'), stateOf(h, 'cb')],
          ['connected', 'connected', 'stopped']);
      await h.go('replace', '/b');
      expect(h.texts(), contains('B connected stopped'));
      expect(stateOf(h, 'appc'), 'connected');
    });

    documentTest('releases after its hooks', (t, h) async {
      await h.open(t, app(['/a', '/b']), pages: {
        'ui://a': page({'c': ws('w', life: once)}, [txt('A')], more: {
          'lifecycle': {
            'onDestroy': [chan('send', 'c', {'payload': 'bye'})],
          },
        }),
        'ui://b': page({}, [txt('B')]),
      });
      await h.go('replace', '/b');
      expect(h.sockets.socks.first.sent, hasLength(1));
      expect(stateOf(h, 'c'), 'stopped');
      expect(t.takeException(), isNull);
    });

    documentTest('that opens again starts what has no run', (t, h) async {
      await h.open(t, app(['/a', '/b']), pages: {
        'ui://a': page({'ca': fw('a'), 'cw': ws('w')}, [txt('A')]),
        'ui://b': page({}, [txt('B')]),
      });
      await h.act(chan('stop', 'ca'));
      await h.go('replace', '/b');
      await h.go('replace', '/a');
      expect(stateOf(h, 'ca'), 'connected');
      expect(h.sockets.reqs, hasLength(1), reason: 'a running one is kept');
    });

    documentTest('governs a name it shares with another', (t, h) async {
      await h.open(t, app(['/a', '/b']), pages: {
        'ui://a': page({'feed': fw('a')}, [txt('A')]),
        'ui://b': page({'feed': fw('b')}, [txt('B')]),
      });
      await h.go('push', '/b');
      await h.go('pop');
      expect(h.files.reqs.map((r) => r.target.path), ['a', 'b', 'a']);
    });
  });

  for (final v in ['1.5', '1.4']) {
    documentTest('$v: a page\'s channel binds to the state of its page',
        (t, h) async {
      await h.open(t, app(['/a', '/b'], v: v), pages: {
        'ui://a': page({
          'f': fw('./c', more: {'binding': 'b'}),
        }, [
          txt('A {{b.path}}')
        ], v: v, state: {
          'b': {'path': '-'}
        }),
        'ui://b': page({}, [txt('B')], v: v),
      });
      expect(h.texts(), contains('A -'));
      h.files.streams['./c']!
          .add(const FileChange(type: 'modify', path: './c'));
      await h.settle();
      expect(h.texts(), contains('A ./c'));
      // From 1.5 on the value is the page's, and goes with it (03 §3.4).
      final held = h.st('b');
      expect(held == null, v == '1.5');
      await h.go('replace', '/b');
      expect(h.st('b') == null, v == '1.5');
      expect(t.takeException(), isNull);
    });
  }

  group('a start', () {
    documentTest('that hangs or has no taker holds no other', (t, h) async {
      h.files.hang = true;
      await h.open(
          t,
          app(['/a'], channels: {'app': fw('app')}),
          pages: {
            'ui://a': page({
              'h': fw('a'),
              'x': {
                'type': 'client.future',
                'lifecycle': auto,
                'onError': ev('e', '{{event.code}}'),
              },
              'ok': ws('w'),
            }, [txt('A'), txt('e={{e[0]}}')], state: {'e': []}),
          });
      expect(h.texts(), contains('A'));
      expect(stateOf(h, 'ok'), 'connected');
      // The page declared the channel: its handler writes the page's state.
      expect(h.texts(), contains('e=UNSUPPORTED'));
      expect(h.st('e'), isNull);
    });

    documentTest('comes after the initial state and the page-opened notice',
        (t, h) async {
      await h.open(
          t,
          app(['/a'], channels: {
            'c': ws('w', more: {'onConnect': set_('status', 'live')}),
          }, more: {'state': {'initial': {'status': 'offline'}}}),
          pages: {
            'ui://a': page({
              'p': ws('p', more: {'onConnect': set_('own', 'live')}),
            }, [txt('{{status}} {{own}}')], state: {'own': 'offline'}),
          });
      expect(h.texts(), contains('live live'));
      expect(log.indexOf('pageOpened'), isNot(-1));
      expect(log.indexOf('pageOpened'),
          lessThan(log.indexWhere((l) => l.contains('p.example'))));
    });

    documentTest('of a stream finds a source registered before the document',
        (t, h) async {
      h.rt.registerStreamSource('ble', (u, p) => Stream.value({'n': 1}));
      await h.open(
          t,
          page({'s': stream('ble://x', life: auto)}, [txt('{{channels.s.n}}')]));
      expect(h.texts(), ['1']);
    });

    documentTest('that fails is tried again under restartOnError',
        (t, h) async {
      h.files.fail = const HostError('NOT_FOUND', 'nf');
      await h.open(
          t,
          page({
            'a': fw('d', life: const {
              'autoStart': true,
              'restartOnError': true,
              'maxRestarts': 2,
              'restartDelay': 5,
            }),
          }, [txt('{{channels.a.state}} {{channels.a.error.code}}')]));
      await h.settle(200);
      expect(h.files.opens, 3);
      expect(h.texts(), ['failed NOT_FOUND']);
    });
  });

  group('the end of a run', () {
    documentTest('that is graceful disconnects', (t, h) async {
      final c = StreamController<dynamic>.broadcast();
      var opens = 0;
      h.rt.registerStreamSource('x', (u, p) {
        opens++;
        return c.stream;
      });
      await h.open(
          t,
          page({
            's': stream('x://', life: const {
              'autoStart': true,
              'restartOnError': true,
              'restartDelay': 5,
            }, more: {'onDisconnect': ev('d'), 'onError': ev('e')}),
          }, [txt('{{channels.s.state}}')], state: {'d': [], 'e': []}));
      await t.runAsync(c.close);
      await h.settle();
      expect(h.texts(), ['disconnected']);
      expect(h.st('d'), hasLength(1));
      expect(h.st('e'), isEmpty);
      expect(opens, 1);
    });

    documentTest('that is abnormal is an error', (t, h) async {
      await h.open(
          t,
          page({
            'c': ws('w', more: {
              'params': {'autoReconnect': false},
              'onError': ev('e', '{{event.message}}'),
            }),
            'd': ws('d', more: {
              'params': {'autoReconnect': false},
              'onError': ev('e', '{{event.code}}'),
            }),
          }, [txt('x')], state: {'e': []}));
      h.sockets.socks.first.code = 1006;
      await t.runAsync(() => h.sockets.socks.first.close());
      await h.settle();
      expect((h.st('e') as List).single, contains('1006'));
      h.sockets.socks.last.c.addError(const HostError('NETWORK_ERROR', 'r'));
      await h.settle();
      expect((h.st('e') as List).last, 'NETWORK_ERROR');
      expect(t.takeException(), isNull);
    });
  });

  group('a callback', () {
    documentTest('of an action keeps the item it was started from',
        (t, h) async {
      await h.open(
          t,
          page({'c': ws('w', life: {})}, [
            {
              'type': 'list',
              'shrinkWrap': true,
              'items': [{'id': 7}],
              'itemTemplate': button('li',
                  chan('start', 'c', {'onConnect': set_('who', 'w{{item.id}}')})),
            },
          ]));
      await t.tap(find.text('li'));
      await h.settle();
      expect(h.st('who'), 'w7');
    });

    documentTest('of a definition is weighed on the page that declared it',
        (t, h) async {
      await h.open(t, app(['/a']), pages: {
        'ui://a': page({
          'c': ws('w', life: {}, more: {
            'onConnect': {
              'type': 'client.readFile',
              'params': {'path': './x'},
            },
          }),
        }, [txt('A')], more: {
          'route': '/a',
          'permissions': {
            'file': {'read': {'paths': ['.']}},
            'network': {'websocket': {'domains': ['w.example']}},
          },
        }),
      });
      await h.act(chan('start', 'c'));
      expect(log.where((l) => l.startsWith('read')).single,
          allOf(contains('decl=true'), contains('page=/a')));
    });

    documentTest('reads the text of the error from 1.5', (t, h) async {
      h.files.fail = const HostError('NOT_FOUND', 'gone');
      await h.open(
          t,
          page({
            'c': fw('w', more: {'onError': ev('e', '{{event.message}}')}),
          }, [txt('x')], state: {'e': []}));
      expect(h.st('e'), ['gone']);
    });
  });

  group('the host', () {
    documentTest('is told the page a channel starts on', (t, h) async {
      await h.open(t, app(['/a']), pages: {
        'ui://a': page({'c': ws('w')}, [txt('A')], more: {'route': '/a'}),
      });
      expect(h.sockets.reqs.single.scope.page, '/a');
      expect(h.sockets.reqs.single.userInitiated, isFalse);
    });

    documentTest('may take a channel type whole', (t, h) async {
      final c = StreamController<Object?>.broadcast();
      final asked = <String>[];
      await h.open(
          t,
          page({
            'mine': {
              'type': 'client.telemetry',
              'params': {'rate': 5},
              'lifecycle': auto,
            },
            'f': fw('./c'),
          }, [txt('{{channels.mine.v}}')]),
          c: h.caps().copyWith(clientChannels: {
            'client.telemetry': (request) async {
              asked.add('${request.action} ${request.params['rate']}');
              return HostStream(c.stream, () async {});
            },
            'client.watchFile': (request) async => null,
          }));
      c.add({'v': 3});
      await h.settle();
      expect(asked, ['client.telemetry 5']);
      expect(h.texts(), ['3']);
      expect(h.files.opens, 1, reason: 'null leaves the type to the part');
    });
  });

  group('an embedded definition', () {
    Map<String, dynamic> view(Map<String, dynamic> source) =>
        {'type': 'view', 'source': source};
    Map<String, dynamic> inner() => page({
          'v': ws('v', more: {'onConnect': set_('s', 'live')}),
        }, [txt('V {{s}} {{channels.v.state}} {{channels.v.n}}')]);

    documentTest('runs channels of its own', (t, h) async {
      await h.open(
          t,
          page({'v': fw('outer')},
              [txt('O {{s}}'), view(inner()), view(inner())]));
      expect(h.sockets.reqs, hasLength(2));
      h.sockets.socks.first.c.add('{"n":1}');
      await h.settle();
      expect(h.texts().map((s) => s!.trim()),
          ['O', 'V live connected 1', 'V live connected']);
    });

    documentTest('releases them with the view', (t, h) async {
      await h.open(
          t,
          page({}, [
            {
              'type': 'conditional',
              'condition': '{{on}}',
              'then': view(inner()),
            },
          ], state: {'on': true}));
      expect(h.sockets.socks.single.c.isClosed, isFalse);
      await h.act(set_('on', false));
      await h.settle();
      expect(h.sockets.socks.single.c.isClosed, isTrue);
    });

    documentTest('starts a channel of the document around it', (t, h) async {
      await h.open(
          t,
          page({'c': ws('w', life: {})}, [
            txt('outer {{s}}'),
            view(page({}, [
              txt('inner {{s}}'),
              button('go', chan('start', 'c', {'onConnect': set_('s', 'live')})),
            ])),
          ]));
      await t.tap(find.text('go'));
      await h.settle();
      expect(h.texts(), containsAll(['outer ', 'inner live']));
    });
  });
}
