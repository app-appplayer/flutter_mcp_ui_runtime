// What bounds a request besides its own declaration: the category of a
// microphone capture (02 §2.6.29, 01 §1.7.5.1), the declarations around a
// `view` of the same origin (08 §8.8.2), and the origin around a source that
// names none (01 §1.9.1).

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show PermissionCategories, PermissionsConfig;
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Http implements HttpPort {
  final List<Uri?> sent = [];

  @override
  Future<HttpAnswer> send(HostRequest request, HttpExchange exchange) async {
    sent.add(request.target.uri);
    return HttpAnswer(status: 200, body: Uint8List(0));
  }
}

class _Speech implements SpeechPort {
  final List<String?> under = [];
  final List<StreamController<SpeechUpdate>> captures = [];

  @override
  Future<HostStream<SpeechUpdate>> listen(
      HostRequest request, SpeechOptions options) async {
    under.add(request.permission);
    final capture = StreamController<SpeechUpdate>();
    captures.add(capture);
    return HostStream(capture.stream, () async {
      unawaited(capture.close());
    });
  }
}

Map<String, dynamic> _set(String binding, String value) => {
      'type': 'state',
      'action': 'set',
      'binding': binding,
      'value': value,
    };

void main() {
  late BuiltInPolicy policy;
  late _Speech speech;
  late _Http http;
  late int asked;
  late bool answer;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    speech = _Speech();
    http = _Http();
    asked = 0;
    answer = true;
    policy = BuiltInPolicy()
      ..manager.trustLevel = TrustLevel.elevated
      ..manager.requestPromptHandler =
          (request) async {
        asked++;
        return answer ? PermissionDecision.grant() : PermissionDecision.deny();
      };
  });

  Future<MCPUIRuntime> open(WidgetTester tester, Map<String, dynamic> page,
      {Future<Map<String, dynamic>> Function(
              String uri, Map<String, dynamic> origin)?
          serve}) async {
    final runtime = MCPUIRuntime();
    runtime.engine.capabilities =
        policy.over(RuntimeCapabilities(speech: speech, http: http));
    runtime.engine.actionHandler.serverId = 'app';
    await runtime.initialize({
      'type': 'page',
      'state': {
        'initial': {'said': '', 'code': '-'},
      },
      ...page,
    }, useCache: false);
    if (serve != null) runtime.registerDefinitionResolver(serve);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: runtime.buildUI())));
    await tester.pumpAndSettle();
    addTearDown(runtime.dispose);
    return runtime;
  }

  group('voiceInput', () {
    final mic = {
      'type': 'voiceInput',
      'binding': 'said',
      'showWaveform': false,
      'onError': _set('code', '{{event.code}}'),
    };
    const declared = {
      'system.microphone': {'reason': 'Dictation'},
    };

    Future<Object?> press(WidgetTester tester, String version,
        {Map<String, dynamic>? permissions = declared}) async {
      final runtime = await open(tester, {
        'version': version,
        if (permissions != null) 'permissions': permissions,
        'content': mic,
      });
      await tester.tap(find.byIcon(Icons.mic));
      await tester.pump();
      await tester.pump();
      return runtime.stateManager.get<Object?>('code');
    }

    testWidgets('1.5: declared, the person is asked and it listens',
        (tester) async {
      expect(await press(tester, '1.5'), '-');
      expect(asked, 1);
      expect(speech.under, ['system.microphone']);
    });

    testWidgets('1.5: a declaration that waives the question is not asked',
        (tester) async {
      expect(
          await press(tester, '1.5', permissions: {
            'system.microphone': {'requireConfirmation': false},
          }),
          '-');
      expect((asked, speech.under.length), (0, 1));
    });

    testWidgets('1.5: refused by the person, nothing listens', (tester) async {
      answer = false;
      expect(await press(tester, '1.5'), 'PERMISSION_DENIED');
      expect((asked, speech.under.length), (1, 0));
    });

    testWidgets('1.5: undeclared, nobody is asked', (tester) async {
      expect(await press(tester, '1.5', permissions: null),
          'PERMISSION_DENIED');
      expect((asked, speech.under.length), (0, 0));
    });

    testWidgets('1.5: the basic level does not open it', (tester) async {
      policy.manager.trustLevel = TrustLevel.basic;
      expect(await press(tester, '1.5'), 'PERMISSION_DENIED');
      expect((asked, speech.under.length), (0, 0));
    });

    testWidgets('1.4: the person is asked whatever is declared',
        (tester) async {
      policy.manager.trustLevel = TrustLevel.basic;
      expect(await press(tester, '1.4', permissions: null), '-');
      expect(asked, 1);
      expect(speech.under, [null]);
    });

    testWidgets('1.4: refused by the person, nothing listens', (tester) async {
      answer = false;
      expect(await press(tester, '1.4', permissions: null),
          'PERMISSION_DENIED');
      expect((asked, speech.under.length), (1, 0));
    });

    testWidgets('an untrusted document has none', (tester) async {
      policy.manager.trustLevel = TrustLevel.untrusted;
      expect(await press(tester, '1.4', permissions: null),
          'PERMISSION_DENIED');
      expect((asked, speech.under.length), (0, 0));
    });

    for (final version in ['1.4', '1.5']) {
      testWidgets('$version: revoked, the microphone goes off', (tester) async {
        await press(tester, version);
        expect(find.byIcon(Icons.stop), findsOneWidget);
        // Not awaited: what is waited for is the store.
        unawaited(policy.manager.revokePermission('system.microphone'));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.mic), findsOneWidget);
        expect(speech.captures.single.isClosed, isTrue);
      });
    }

    test('a host with no speech part lacks the microphone', () {
      policy.over(const RuntimeCapabilities());
      expect(policy.statusOf('system.microphone', PermissionScope.none),
          'unavailable');
    });
  });

  test('every operation part is weighed, or named here as one that is not',
      () {
    const unweighed = {
      // The policy itself.
      'permissions',
      // Under no category of 08 §8.4.1.
      'sound', 'media', 'payment', 'location', 'links', 'fetch',
      'connectivity', 'confirm', 'words', 'orientationLock',
      // The document's own server, as a tool call is.
      'resources',
      // The person's own drop, and a step over a file they just chose.
      'fileDrop', 'imageCrop',
    };
    final source =
        File('lib/src/capabilities/runtime_capabilities.dart')
            .readAsStringSync();
    final parts = RegExp(r'final \w+Port\? (\w+);')
        .allMatches(source)
        .map((match) => match.group(1)!)
        .toSet();
    final over = File('lib/src/host/built_in/built_in_policy.dart')
        .readAsStringSync();
    expect(parts, contains('speech'));
    expect(
        [
          for (final part in parts.difference(unweighed))
            if (!RegExp('_Guarded\\w+\\(this, operations\\.$part!').hasMatch(over))
              part,
        ],
        isEmpty);
  });

  test('a host with no parts lacks every category', () {
    policy.over(const RuntimeCapabilities());
    expect(policy.manager.hostLacks, PermissionCategories.all.toSet());
  });

  group('a view of the same origin', () {
    Map<String, dynamic> hosts(List<String> names) => {
          'network.http': {'domains': names},
        };

    Map<String, dynamic> view(Map<String, dynamic>? permissions) => {
          'type': 'view',
          'source': {
            'type': 'page',
            if (permissions != null) 'permissions': permissions,
            'state': {
              'initial': {'r': '-'},
            },
            'content': {
              'type': 'linear',
              'direction': 'vertical',
              'children': [
                {
                  'type': 'button',
                  'label': 'fetch',
                  'click': {
                    'type': 'client.httpRequest',
                    'url': 'https://b.example/x',
                    'onSuccess': _set('r', 'ok'),
                    'onError': _set('r', '{{event.code}}'),
                  },
                },
                {'type': 'text', 'content': 'got {{r}}'},
              ],
            },
          },
        };

    Future<void> fetch(WidgetTester tester, String version,
        Map<String, dynamic>? outer, Map<String, dynamic>? inner) async {
      await open(tester, {
        'version': version,
        if (outer != null) 'permissions': outer,
        'content': view(inner),
      });
      await tester.tap(find.text('fetch'));
      await tester.pumpAndSettle();
    }

    for (final version in ['1.4', '1.5']) {
      testWidgets('$version: does not reach past the page', (tester) async {
        await fetch(
            tester, version, hosts(['a.example']), hosts(['b.example']));
        expect(find.text('got PERMISSION_DENIED'), findsOneWidget);
        expect(http.sent, isEmpty);
      });
    }

    testWidgets('has no category the page leaves out', (tester) async {
      await fetch(tester, '1.5', null, hosts(['b.example']));
      expect(find.text('got PERMISSION_DENIED'), findsOneWidget);
      expect(http.sent, isEmpty);
    });

    testWidgets('has what both declare', (tester) async {
      await fetch(tester, '1.5', hosts(['a.example', 'b.example']),
          hosts(['b.example']));
      expect(find.text('got ok'), findsOneWidget);
    });

    testWidgets('declaring nothing, it has what the page declares',
        (tester) async {
      await fetch(tester, '1.5', hosts(['b.example']), null);
      expect(find.text('got ok'), findsOneWidget);
    });

    testWidgets('does not waive the consent the page asks for',
        (tester) async {
      await open(tester, {
        'version': '1.5',
        'permissions': {
          'system.microphone': {'requireConfirmation': true},
        },
        'content': {
          'type': 'view',
          'source': {
            'type': 'page',
            'permissions': {
              'system.microphone': {'requireConfirmation': false},
            },
            'content': {'type': 'voiceInput', 'binding': 'x'},
          },
        },
      });
      await tester.tap(find.byIcon(Icons.mic));
      await tester.pump();
      await tester.pump();
      expect((asked, speech.under.length), (1, 1));
    });

    testWidgets('inside another origin, it is held to that one',
        (tester) async {
      await open(
        tester,
        {
          'version': '1.5',
          'permissions': hosts(['a.example', 'b.example']),
          'content': {
            'type': 'view',
            'source': {
              r'$ref': 'ui://app',
              'from': {'connection': 'device'},
            },
          },
        },
        serve: (uri, origin) async => {
          'type': 'page',
          'version': '1.5',
          'permissions': hosts(['a.example']),
          'content': view(hosts(['b.example'])),
        },
      );
      await tester.tap(find.text('fetch'));
      await tester.pumpAndSettle();
      expect(find.text('got PERMISSION_DENIED'), findsOneWidget);
      expect(http.sent, isEmpty);
    });
  });

  group('a view of another origin', () {
    const path = '/data/a.txt';
    PermissionsConfig reads({required bool asks}) => PermissionsConfig.fromJson({
          'file.read': {
            'paths': ['/data'],
            'requireConfirmation': asks,
          },
        });
    late PermissionScope outer;
    late PermissionScope inner;

    setUp(() {
      outer = PermissionScope(
          serverId: 'app', declaration: reads(asks: true), dslVersion: '1.5');
      inner = PermissionScope(
          serverId: 'app',
          declaration: reads(asks: false),
          enclosing: [outer.declaration],
          embedder: outer,
          origin: const {'connection': 'device'},
          dslVersion: '1.5');
      policy.manager.requestPromptHandler = (request) async {
        asked++;
        return answer
            ? PermissionDecision.grant(remember: true, scope: path)
            : PermissionDecision.deny(remember: true, scope: path);
      };
    });

    Future<String> read(PermissionScope scope, [String at = path]) => policy
        .admit(HostRequest(
            action: 'client.readFile',
            permission: 'file.read',
            target: HostTarget(path: at),
            params: {'path': at},
            scope: scope))
        .then((_) => 'ok', onError: (Object e) => (e as HostError).code);

    test('has the file the person granted the application, and no other',
        () async {
      expect(await read(outer), 'ok');
      expect(asked, 1);
      expect(await read(inner), 'ok');
      expect(await read(inner, '/data/b.txt'), 'PERMISSION_DENIED');
      expect(asked, 1);
    });

    test('while the application waits for consent, nobody is asked',
        () async {
      expect(await read(inner), 'PERMISSION_DENIED');
      expect(asked, 0);
    });

    test('a file the application was refused stays refused', () async {
      answer = false;
      expect(await read(outer), 'PERMISSION_DENIED');
      expect(await read(inner), 'PERMISSION_DENIED');
      expect(asked, 1);
    });

    test('a view of the same origin inside it has that file too', () async {
      final nested = PermissionScope(
          serverId: 'app',
          declaration: inner.declaration,
          enclosing: [...inner.enclosing, inner.declaration],
          embedder: inner,
          origin: inner.origin,
          dslVersion: '1.5');
      expect(await read(outer), 'ok');
      expect(await read(nested), 'ok');
      expect(await read(nested, '/data/b.txt'), 'PERMISSION_DENIED');
    });
  });

  testWidgets('a source that names no origin is read from the one around it',
      (tester) async {
    final read = <String>[];
    await open(
      tester,
      {
        'version': '1.5',
        'content': {
          'type': 'view',
          'source': {
            r'$ref': 'ui://outer',
            'from': {'connection': 'device'},
          },
        },
      },
      serve: (uri, origin) async {
        read.add('$uri from ${origin['connection']}');
        return {
          'type': 'page',
          'content': switch (uri) {
            'ui://outer' => {'type': 'view', 'source': 'ui://inner'},
            // It embeds itself: the cycle is seen however it is written.
            _ => {
                'type': 'view',
                'source': {
                  r'$ref': 'ui://outer',
                  'from': {'connection': 'device'},
                },
              },
          },
        };
      },
    );
    expect(read, ['ui://outer from device', 'ui://inner from device']);
  });
}
