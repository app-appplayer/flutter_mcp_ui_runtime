// What a document receives from a client action: the code of every failure,
// the callback of every ending, and the data as the spec shapes it
// (04 §4.12, §4.15, §4.16, 08 §8.2.5).

import 'dart:async';
import 'dart:convert';

import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/action_bench.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MemoryFiles files;
  late ScriptedHttp http;
  late ScriptedProcess processes;

  ActionBench bench({String version = '1.5'}) => ActionBench(version: version)
    ..parts = RuntimeCapabilities(
        files: files,
        http: http,
        processes: processes,
        storage: MemoryStorage());

  setUp(() {
    files = MemoryFiles()..held['/a.txt'] = utf8.encode('hello');
    http = ScriptedHttp();
    processes = ScriptedProcess();
  });

  group('a parameter that cannot be performed', () {
    const missing = <Map<String, dynamic>>[
      {'type': 'client.readFile'},
      {'type': 'client.listFiles'},
      {'type': 'client.writeFile', 'content': 'x'},
      {'type': 'client.writeFile', 'path': '/x'},
      {'type': 'client.saveFile'},
      {'type': 'client.httpRequest'},
      {'type': 'client.httpRequest', 'url': 'https://a.b', 'method': 'TRACE'},
      {'type': 'client.exec'},
      {'type': 'client.storage.get'},
    ];

    test('is INVALID_PARAMS from 1.5', () async {
      for (final action in missing) {
        final b = bench();
        final result = await b.run(action);
        expect(result.errorCode, 'INVALID_PARAMS', reason: '$action');
        expect(b.seen('error.code'), 'INVALID_PARAMS', reason: '$action');
      }
    });

    test('keeps the code it had below 1.5', () async {
      for (final action in missing) {
        final result = await bench(version: '1.4').run(action);
        expect(result.success, isFalse);
        expect(result.errorCode,
            action['type'] == 'client.storage.get' ? 'MISSING_PARAM' : isNull,
            reason: '$action');
      }
    });

    test('of the wrong type reaches onError', () async {
      const wrong = <Map<String, dynamic>>[
        {'type': 'client.readFile', 'path': 5},
        {'type': 'client.readFile', 'path': '/a.txt', 'encoding': 1},
        {'type': 'client.writeFile', 'path': '/x', 'content': '', 'append': 1},
        {'type': 'client.httpRequest', 'url': 5},
        {'type': 'client.exec', 'command': <String>['ls']},
        {'type': 'client.storage.get', 'key': 5},
        {'type': 'client.readFile', 'path': '/a.txt', 'confirmMessage': 5},
      ];
      for (final action in wrong) {
        final b = bench();
        await b.run(action);
        expect(b.seen('error.code'), 'INVALID_PARAMS', reason: '$action');
      }
    });

    test('a number written as text is a number', () async {
      final result = await bench().run({
        'type': 'client.httpRequest',
        'url': 'https://a.b',
        'timeout': '500',
      });
      expect(result.success, isTrue);
      expect(http.sent!.timeout, const Duration(milliseconds: 500));
    });
  });

  group('timeout', () {
    test('a command that ran out of time is TIMEOUT from 1.5', () async {
      processes.timedOut = true;
      const action = {'type': 'client.exec', 'command': 'ls'};
      final b = bench();
      await b.run({
        ...action,
        'onTimeout': {
          'type': 'state',
          'action': 'set',
          'binding': 'late',
          'value': true,
        },
      });
      expect(b.seen('error.code'), 'TIMEOUT');
      expect(b.state.get<dynamic>('late'), isTrue);
      expect((await bench(version: '1.4').run(action)).errorCode, isNull);
    });

    test('0 is no limit from 1.5', () async {
      const request = {
        'type': 'client.httpRequest',
        'url': 'https://a.b',
        'timeout': 0,
      };
      const command = {'type': 'client.exec', 'command': 'ls', 'timeout': 0};
      await bench().run(request);
      await bench().run(command);
      expect(http.sent!.timeout, isNull);
      expect(processes.timeoutGiven, isNull);

      await bench(version: '1.4').run(request);
      await bench(version: '1.4').run(command);
      expect(http.sent!.timeout, Duration.zero);
      expect(processes.timeoutGiven, Duration.zero);
    });
  });

  group('cancel', () {
    for (final action in const <Map<String, dynamic>>[
      {'type': 'client.httpRequest', 'url': 'https://a.b'},
      {'type': 'client.exec', 'command': 'ls'},
    ]) {
      test('ends ${action['type']} and runs onCancel', () async {
        final hold = Completer<void>();
        http.hold = hold;
        processes.hold = hold;
        final b = bench();
        final running = b.run({
          ...action,
          'id': 'job',
          'cancellable': true,
          'bindResult': 'answer',
          'onCancel': {
            'type': 'state',
            'action': 'set',
            'binding': 'stopped',
            'value': true,
          },
        });
        await Future<void>.delayed(Duration.zero);
        await b.handler.execute({'type': 'cancel', 'target': 'job'}, b.context);

        final result = await running;
        expect(result.errorCode, 'CANCELLED');
        expect(b.state.get<dynamic>('stopped'), isTrue);
        expect(b.seen('error'), isNull);

        hold.complete();
        await Future<void>.delayed(Duration.zero);
        expect(b.state.get<dynamic>('answer'), isNull,
            reason: 'a result that arrives after the cancel is dropped');
      });
    }

    test('leaves one that is not cancellable running', () async {
      http.hold = Completer<void>();
      final b = bench();
      final running = b.run({
        'type': 'client.httpRequest',
        'url': 'https://a.b',
        'id': 'job',
      });
      await Future<void>.delayed(Duration.zero);
      await b.handler.execute({'type': 'cancel', 'target': 'job'}, b.context);
      http.hold!.complete();
      expect((await running).success, isTrue);
    });
  });

  group('confirmation', () {
    const read = {
      'type': 'client.readFile',
      'path': '/a.txt',
      'confirmMessage': 'Sure?',
    };

    test('comes before a host that takes the action whole', () async {
      var taken = 0;
      final confirm = ScriptedConfirm(false);
      final b = bench()
        ..parts = RuntimeCapabilities(confirm: confirm, clientActions: {
          'client.readFile': (_) async {
            taken++;
            return {'content': 'x'};
          },
        });
      final result = await b.run(read);
      expect(confirm.asked, 1);
      expect(taken, 0);
      expect(result.errorCode, 'CANCELED');
    });

    test('a refusal keeps its details', () async {
      final b = bench()
        ..parts = RuntimeCapabilities(
            files: files,
            confirm: ScriptedConfirm(const HostError('PERMISSION_DENIED', 'no',
                details: {'permission': 'file.read'})));
      await b.run(read);
      expect(b.seen('error.details'), {'permission': 'file.read'});
    });

    test('and so does one of an action another executor performs', () async {
      final b = bench()
        ..parts = RuntimeCapabilities(
            confirm: ScriptedConfirm(const HostError('PERMISSION_DENIED', 'no',
                details: {'why': 'policy'})));
      b.handler.registerExecutor('client.custom', _Done());
      final result = await b
          .run({'type': 'client.custom', 'requireConfirmation': true});
      expect(result.errorDetails, {'why': 'policy'});
    });
  });

  group('a host that takes the action whole', () {
    Future<(ActionResult, ActionBench)> taken(Map<String, Object?> answer) async {
      final b = bench()
        ..parts = RuntimeCapabilities(
            clientActions: {'client.exec': (_) async => answer});
      return (await b.run({'type': 'client.exec', 'command': 'ls'}), b);
    }

    test('may answer with the envelope', () async {
      final (ok, _) = await taken({
        'success': true,
        'data': {'content': 'C'},
        'timestamp': '2026-01-01T00:00:00Z',
      });
      expect(ok.data, {'content': 'C'});

      final (failed, b) = await taken({
        'success': false,
        'error': {
          'code': 'NOT_FOUND',
          'message': 'gone',
          'details': {'path': '/x'},
        },
      });
      expect(failed.success, isFalse);
      expect(b.seen('error'),
          {'code': 'NOT_FOUND', 'message': 'gone', 'details': {'path': '/x'}});
    });

    test('or with the data, a `success` of its own included', () async {
      final data = {'code': 1, 'stdout': '', 'stderr': 'e', 'success': false};
      final (result, _) = await taken(data);
      expect(result.success, isTrue);
      expect(result.data, data);
    });
  });

  test('every JSON content type is decoded from 1.5', () async {
    Future<Object?> data(String version, String type) async {
      http.contentType = type;
      final result = await bench(version: version)
          .run({'type': 'client.httpRequest', 'url': 'https://a.b'});
      return (result.data as Map)['data'];
    }

    for (final type in const [
      'application/json; charset=utf-8',
      'Application/JSON',
      'text/json',
      'application/problem+json; charset=utf-8',
    ]) {
      expect(await data('1.5', type), {'a': 1}, reason: type);
    }
    expect(await data('1.5', 'text/plain'), '{"a":1}');
    expect(await data('1.4', 'application/json'), {'a': 1});
    expect(await data('1.4', 'application/problem+json'), '{"a":1}');
  });

  test('a range inside a character gives the next whole one', () async {
    files.held['/k.txt'] = utf8.encode('a한글b');
    final result = await bench().run({
      'type': 'client.readFile',
      'path': '/k.txt',
      'offset': 2,
      'length': 1,
    });
    expect((result.data as Map)['content'], '글');
    expect((result.data as Map)['offset'], 4);

    // Read in parts of any size, the file comes back whole.
    for (var step = 1; step <= 5; step++) {
      final whole = StringBuffer();
      for (var at = 0; at < 8;) {
        final part = (await bench().run({
          'type': 'client.readFile',
          'path': '/k.txt',
          'offset': at,
          'length': step,
        }))
            .data as Map;
        whole.write(part['content']);
        at = (part['offset'] as int) + (part['length'] as int);
      }
      expect('$whole', 'a한글b', reason: 'parts of $step');
    }
  });

  test('the envelope is stamped in UTC', () {
    final stamp = ActionResult.success().toEnvelope()['timestamp'] as String;
    expect(stamp, endsWith('Z'));
    expect(DateTime.parse(stamp).difference(DateTime.now()).inMinutes, 0);
  });

  group('what an action leaves for bindings (08 §8.5)', () {
    test('client.file.* is the metadata of the last file', () async {
      final b = bench();
      dynamic read(String path) =>
          b.context.resolve<dynamic>('{{client.file.$path}}');

      expect(read('lastRead.path'), isNull);
      await b.run({'type': 'client.readFile', 'path': '/a.txt'});
      expect(read('lastRead.path'), '/a.txt');
      expect(read('lastRead.name'), 'a.txt');
      expect(read('lastRead.size'), 5);
      expect(read('lastRead.content'), isNull);

      await b.run({
        'type': 'client.writeFile',
        'path': '/dir/b.txt',
        'content': 'xy',
      });
      expect(read('lastWritten.name'), 'b.txt');
      expect(read('lastWritten.size'), 2);

      files.chosen = const [PickedFile(name: 'c.txt', path: '/c.txt', size: 9)];
      await b.run({'type': 'client.selectFile'});
      expect(
          b.context.resolve<dynamic>(
              '{{client.file.lastSelected.name}} ({{client.file.lastSelected.size}})'),
          'c.txt (9)');
    });

    test('client.system.* is what getSystemInfo returned', () async {
      final b = bench()
        ..parts = RuntimeCapabilities(clientActions: {
          'client.getSystemInfo': (_) async => {'model': 'M1', 'locale': 'en'},
        });
      await b.run({'type': 'client.getSystemInfo'});
      expect(b.context.resolve<dynamic>('{{client.system.model}}'), 'M1');
    });
  });
}

class _Done extends ActionExecutor {
  @override
  Future<ActionResult> execute(
          Map<String, dynamic> action, RenderContext context) async =>
      ActionResult.success();
}
