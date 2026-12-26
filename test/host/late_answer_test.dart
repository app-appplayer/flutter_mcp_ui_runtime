import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/prefs_decision_store.dart';

/// The person answers after what asked has ended (04 §4.15): the answer is
/// kept as a decision, the host's part is not reached, and no callback runs.
final done = <String>[];

class _Clip implements ClipboardPort {
  @override
  Future<String?> read(HostRequest r) async {
    done.add('clipRead');
    return 'secret';
  }

  @override
  Future<void> write(HostRequest r, String t) async => done.add('clipWrite');
}

class _Http implements HttpPort {
  @override
  Future<HttpAnswer> send(HostRequest r, HttpExchange e) async {
    done.add('http');
    return HttpAnswer(status: 200, body: Uint8List(0));
  }
}

class _Exec implements ProcessPort {
  @override
  Future<ProcessAnswer> run(HostRequest r,
      {String? workingDirectory,
      Map<String, String>? environment,
      Duration? timeout}) async {
    done.add('exec');
    return const ProcessAnswer(exitCode: 0);
  }
}

class _Files implements FilePort {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);

  @override
  Future<FileStat> stat(HostRequest r) async =>
      FileStat(exists: true, size: 2, resolvedPath: r.target.path);

  @override
  Future<Uint8List> read(HostRequest r, {int offset = 0, int? length}) async {
    done.add('fileRead');
    return Uint8List(2);
  }

  @override
  Future<void> write(HostRequest r, Uint8List b,
          {bool append = false, bool createDirectory = true}) async =>
      done.add('fileWrite');

  @override
  Future<HostStream<FileChange>> watch(HostRequest r,
      {bool recursive = false}) async {
    done.add('watch');
    final changes = StreamController<FileChange>();
    return HostStream(changes.stream, () async => unawaited(changes.close()));
  }
}

class _Storage implements StoragePort {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);

  @override
  Future<void> set(HostRequest r, Object? value) async => done.add('set');
}

class _Speech implements SpeechPort {
  _Speech(this.opened);
  final Completer<void>? opened;

  @override
  Future<HostStream<SpeechUpdate>> listen(
      HostRequest r, SpeechOptions o) async {
    done.add('listen');
    await opened?.future;
    return HostStream(StreamController<SpeechUpdate>().stream,
        () async => done.add('closed'));
  }
}

class _Confirm implements ConfirmPort {
  final answer = Completer<bool>();

  @override
  Future<bool> confirm(HostRequest r, {String? message}) => answer.future;
}

const _permissions = {
  'clipboard': {'requireConfirmation': true},
  'network.http': {
    'allowedDomains': ['a.com'],
    'requireConfirmation': true,
  },
  'file.read': {
    'allowedPaths': ['/n'],
    'requireConfirmation': true,
  },
  'file.write': {
    'allowedPaths': ['/n'],
    'requireConfirmation': true,
  },
  'system.exec': {
    'allowedCommands': ['ls'],
    'requireConfirmation': true,
  },
  'system.microphone': {'requireConfirmation': true},
};

const _exec = {
  'type': 'client.exec',
  'params': {'command': 'ls', 'args': <String>[]},
};
const _write = {
  'type': 'client.writeFile',
  'params': {'path': '/n/a.txt', 'content': 'x'},
};

const _actions = <String, Map<String, dynamic>>{
  'clipRead': {
    'type': 'client.clipboard',
    'params': {'action': 'read'},
  },
  'fileRead': {
    'type': 'client.readFile',
    'params': {'path': '/n/a.txt'},
  },
  'resource': {
    'type': 'resource',
    'action': 'read',
    'uri': 'client://file//n/a.txt',
    'binding': 'got',
  },
  'fileWrite': _write,
  'exec': _exec,
  'watch': {
    'type': 'channel.start',
    'channel': 'w',
  },
};

Map<String, dynamic> _tool(String name) => {'type': 'tool', 'tool': name};

class _Bench {
  _Bench(this.tester);

  final WidgetTester tester;
  final asked = <String>[];
  final answers = <Completer<PermissionDecision>>[];
  final confirm = _Confirm();
  final policy = BuiltInPolicy();
  late MCPUIRuntime runtime;

  Future<void> open(
    Map<String, dynamic> buttons, {
    String version = '1.5',
    bool inView = false,
    Map<String, dynamic> page = const {},
    Map<String, dynamic> permissions = _permissions,
    Map<String, dynamic>? widget,
    Completer<void>? speech,
  }) async {
    SharedPreferences.setMockInitialValues({});
    PermissionStorage.store = const PrefsDecisionStore();
    await PermissionStorage.clearEveryServer();
    done.clear();
    policy
      ..manager.trustLevel = TrustLevel.full
      ..manager.requestPromptHandler = (request) {
        asked.add(request.permission ?? request.action);
        final answer = Completer<PermissionDecision>();
        answers.add(answer);
        return answer.future;
      };
    Future<Map<String, dynamic>> call(String name, Map<String, dynamic> _) async {
      done.add(name);
      return {'ok': true};
    }

    Map<String, dynamic> column(List<Object?> children) => {
          'type': 'linear',
          'direction': 'vertical',
          'children': children,
        };
    Map<String, dynamic> button(String label, Object? action) =>
        {'type': 'button', 'label': label, 'onTap': action};
    final inner = [
      for (final entry in buttons.entries) button(entry.key, entry.value),
      if (widget != null) widget,
    ];
    runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'application',
      'title': 'T',
      'version': version,
      'permissions': permissions,
      'channels': {
        'w': {
          'type': 'client.watchFile',
          'params': {'path': '/n/a.txt'},
          'autoStart': false,
        },
      },
      'state': {
        'initial': {'shown': true},
      },
      'initialRoute': '/',
      'routes': {'/': 'a', '/b': 'b', '/c': 'c'},
    },
        pageLoader: (uri) async => {
              'type': 'page',
              if (uri != 'b') ...page,
              'content': uri == 'b'
                  ? {'type': 'text', 'content': 'other'}
                  : column([
                      if (inView)
                        {
                          'type': 'conditional',
                          'condition': '{{shown}}',
                          'then': {
                            'type': 'view',
                            'source': {
                              'type': 'page',
                              'content': column(inner),
                            },
                          },
                        }
                      else
                        ...inner,
                      button('leave', {
                        'type': 'navigation',
                        'action': 'replace',
                        'route': '/b',
                      }),
                      button('hide', {
                        'type': 'state',
                        'action': 'set',
                        'binding': 'shown',
                        'value': false,
                      }),
                      button('cancel', {'type': 'cancel', 'target': 'x'}),
                    ]),
            },
        useCache: false,
        validateSchema: false,
        onToolCall: call);
    runtime.engine.capabilities = policy.over(RuntimeCapabilities(
      clipboard: _Clip(),
      http: _Http(),
      processes: _Exec(),
      files: _Files(),
      storage: _Storage(),
      speech: _Speech(speech),
      confirm: confirm,
    ));
    await tester.pumpWidget(
        MaterialApp(home: runtime.buildUI(onToolCall: call)));
    await tester.pumpAndSettle();
  }

  Future<void> settle() async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> tap(String label) async {
    await tester.tap(find.text(label));
    await settle();
  }

  /// Ends what asked, the way [how] names.
  Future<void> end(String how) async {
    switch (how) {
      case 'now':
        return;
      case 'destroy':
        final ending = runtime.destroy();
        await tester.pump(const Duration(seconds: 6));
        await ending;
      default:
        await tap(how);
        await tester.pumpAndSettle();
    }
  }

  Future<void> answer(int at,
      [PermissionDecision? decision]) async {
    answers[at].complete(decision ?? PermissionDecision.grant());
    await settle();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    expect(tester.takeException(), isNull);
  }
}

void main() {
  for (final version in ['1.4', '1.5']) {
    for (final how in ['now', 'destroy', 'leave', 'hide', 'cancel']) {
      for (final MapEntry(key: name, value: action) in _actions.entries) {
        // The channel is the application's: a page or view that goes leaves
        // it under way.
        final lives = how == 'now' ||
            name == 'watch' && (how == 'leave' || how == 'hide');
        testWidgets('$version $how $name', (tester) async {
          final bench = _Bench(tester);
          await bench.open({
            'go': {
              ...action,
              'id': 'x',
              'cancellable': true,
              if (name != 'watch') ...{
                'onSuccess': _tool('success'),
                'onError': _tool('error'),
                'onCancel': _tool('cancelled'),
              },
            },
          }, version: version, inView: how == 'hide');
          await bench.tap('go');
          if (name == 'watch' && bench.asked.isEmpty) fail('not asked');
          expect(bench.asked, hasLength(1), reason: '$done');
          expect(done, isEmpty);
          await bench.end(how);
          done.remove('cancelled');
          await bench.answer(0);
          if (how == 'cancel' && name != 'watch') done.insert(0, 'cancelled');
          final what = name == 'resource' ? 'fileRead' : name;
          expect(done.contains(what), lives, reason: '$done');
          if (!lives) {
            expect(done,
                how == 'cancel' && name != 'watch' ? ['cancelled'] : isEmpty);
          }
          await bench.close();
        });
      }
    }

    testWidgets('$version: the late answer is kept', (tester) async {
      final bench = _Bench(tester);
      await bench.open({'go': _write}, version: version);
      await bench.tap('go');
      await bench.end('leave');
      await bench.answer(0, PermissionDecision.grant(remember: true));
      expect(done, isEmpty);
      expect((await bench.policy.manager.getAllDecisions()).values.single
          .granted, isTrue);
      await bench.close();
    });

    testWidgets('$version: a late refusal tells nobody', (tester) async {
      final bench = _Bench(tester);
      await bench.open({
        'go': {..._write, 'onError': _tool('error')},
      }, version: version);
      await bench.tap('go');
      await bench.end('leave');
      await bench.answer(0, PermissionDecision.deny());
      expect(done, isEmpty);
      await bench.close();
    });

    for (final how in ['now', 'destroy', 'leave']) {
      testWidgets('$version $how: a confirmation', (tester) async {
        final bench = _Bench(tester);
        await bench.open({
          'go': {
            'type': 'client.storage.set',
            'params': {'key': 'k', 'value': 1},
            'confirmMessage': 'Sure?',
            'onError': _tool('error'),
          },
        }, version: version);
        await bench.tap('go');
        expect(done, isEmpty);
        await bench.end(how);
        bench.confirm.answer.complete(true);
        await bench.settle();
        expect(done, how == 'now' ? ['set'] : isEmpty);
        await bench.close();
      });

      testWidgets('$version $how: a question waiting its turn',
          (tester) async {
        final bench = _Bench(tester);
        await bench.open({'go': _write, 'again': _write}, version: version);
        await bench.tap('go');
        await bench.tap('again');
        expect(bench.asked, hasLength(1));
        await bench.end(how);
        await bench.answer(0);
        expect(bench.asked, hasLength(how == 'now' ? 2 : 1));
        if (how == 'now') await bench.answer(1);
        expect(done, how == 'now' ? ['fileWrite', 'fileWrite'] : isEmpty);
        await bench.close();
      });

      testWidgets('$version $how: what follows in the group', (tester) async {
        final bench = _Bench(tester);
        await bench.open({
          'go': {
            'type': 'batch',
            'actions': [_exec, _tool('next')],
          },
        }, version: version);
        await bench.tap('go');
        await bench.end(how);
        await bench.answer(0);
        expect(done, how == 'now' ? ['exec', 'next'] : isEmpty);
        await bench.close();
      });
    }

    for (final hook in ['onUnmount', 'onDestroy']) {
      for (final how in ['leave', 'destroy']) {
        testWidgets('$version $how: what $hook asks for is performed',
            (tester) async {
          final bench = _Bench(tester);
          await bench.open({}, version: version, page: {
            hook: [_write],
          });
          Future<void>? ending;
          if (how == 'destroy') {
            ending = bench.runtime.destroy();
            await bench.settle();
          } else {
            await bench.end(how);
          }
          expect(bench.asked, ['file.write']);
          await bench.answer(0);
          expect(done, ['fileWrite']);
          await tester.pump(const Duration(seconds: 6));
          await ending;
          await bench.close();
        });
      }
    }

    testWidgets('$version: a hook of a page left just before the end',
        (tester) async {
      final bench = _Bench(tester);
      await bench.open({}, version: version, page: {
        'onUnmount': [_write],
      });
      await bench.end('leave');
      expect(bench.asked, hasLength(1));
      final ending = bench.runtime.destroy();
      await bench.settle();
      await bench.answer(0);
      expect(done, ['fileWrite']);
      await tester.pump(const Duration(seconds: 6));
      await ending;
      await bench.close();
    });

    for (final type in ['sequence', 'parallel', 'batch']) {
      testWidgets('$version: cancelling a $type', (tester) async {
        final bench = _Bench(tester);
        await bench.open({
          'go': {
            'type': type,
            'id': 'x',
            'cancellable': true,
            'actions': [
              {..._write, 'onError': _tool('error')},
              if (type != 'parallel') _tool('next'),
            ],
            'onComplete': _tool('complete'),
            'onAllComplete': _tool('complete'),
            'onAnyError': _tool('error'),
            'onCancel': _tool('cancelled'),
          },
        }, version: version);
        await bench.tap('go');
        await bench.end('cancel');
        expect(done, ['cancelled']);
        await bench.answer(0);
        expect(done, ['cancelled']);
        await bench.close();
      });
    }
  }

  testWidgets('a group is cancelled only where it says it can be',
      (tester) async {
    final bench = _Bench(tester);
    await bench.open({
      'go': {
        'type': 'sequence',
        'id': 'x',
        'actions': [_write, _tool('next')],
      },
    });
    await bench.tap('go');
    await bench.end('cancel');
    await bench.answer(0);
    expect(done, ['fileWrite', 'next']);
    await bench.close();
  });

  testWidgets('cancelling a group cancels the groups and waits in it',
      (tester) async {
    final bench = _Bench(tester);
    await bench.open({
      'go': {
        'type': 'sequence',
        'id': 'x',
        'cancellable': true,
        'actions': [
          {
            'type': 'parallel',
            'actions': [
              {..._exec, 'onCancel': _tool('execCancelled')},
            ],
          },
          _tool('next'),
        ],
      },
    });
    await bench.tap('go');
    await bench.end('cancel');
    await bench.answer(0);
    expect(done, ['execCancelled']);
    await bench.close();
  });

  testWidgets('a group whose page is gone goes on where nothing waited',
      (tester) async {
    final bench = _Bench(tester);
    await bench.open({
      'go': {
        'type': 'sequence',
        'actions': [
          {'type': 'navigation', 'action': 'pop'},
          _tool('refresh'),
          _tool('again'),
        ],
      },
      'open': {'type': 'navigation', 'action': 'push', 'route': '/c'},
    });
    await bench.tap('open');
    await tester.pumpAndSettle();
    await bench.tap('go');
    await tester.pumpAndSettle();
    expect(done, ['refresh', 'again']);
    await bench.close();
  });

  testWidgets('what the page left unasked at its opening the next one asks',
      (tester) async {
    final bench = _Bench(tester);
    await bench.open({}, permissions: {
      for (final name in ['file.read', 'file.write'])
        name: {
          'allowedPaths': ['/n'],
          'requireConfirmation': true,
          'requestTiming': 'upfront',
        },
    });
    expect(bench.asked, ['file.read']);
    await bench.end('leave');
    await bench.answer(0);
    expect(bench.asked, ['file.read', 'file.write']);
    await bench.answer(1);
    expect(bench.asked, hasLength(2));
    await bench.close();
  });

  for (final late in ['asked', 'opened']) {
    testWidgets('voiceInput: the page goes before the capture is $late',
        (tester) async {
      final bench = _Bench(tester);
      final opened = Completer<void>();
      await bench.open({}, widget: {
        'type': 'voiceInput',
        'onError': _tool('error'),
      }, speech: opened);
      await tester.tap(find.byType(IconButton));
      await bench.settle();
      expect(bench.asked, hasLength(1));
      if (late == 'opened') {
        await bench.answer(0);
        expect(done, ['listen']);
        await bench.end('leave');
        opened.complete();
      } else {
        await bench.end('leave');
        await bench.answer(0);
      }
      await bench.settle();
      expect(done, late == 'opened' ? ['listen', 'closed'] : isEmpty);
      await bench.close();
    });
  }
}
