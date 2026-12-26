// `{type: resource, action: read, uri: client://…}` (04 §4.5, 08 §8.3).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/action_bench.dart';

class _Roots implements DeviceFactsPort {
  @override
  Object? fact(String name, PermissionScope scope) => switch (name) {
        'workingDirectory' => '/work',
        'tempDirectory' => '/tmp',
        _ => null,
      };

  @override
  Listenable? get changes => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MemoryFiles files;
  late ActionBench bench;

  Map<String, dynamic> read(String uri) =>
      {'type': 'resource', 'action': 'read', 'uri': uri, 'binding': 'got'};
  Object? got() => bench.state.get<dynamic>('got');

  setUp(() {
    files = MemoryFiles();
    bench = ActionBench()
      ..parts = RuntimeCapabilities(
          files: files, storage: MemoryStorage(), deviceFacts: _Roots());
  });

  test('a file is read through the files part and lands at the binding',
      () async {
    files.held['/work/notes/a.txt'] = utf8.encode('note');
    final result = await bench.run(read('client://workspace/notes/a.txt'));
    expect(result.success, isTrue, reason: '${result.error}');
    expect(got(), 'note');
    expect(files.asked.first.permission, 'file.read');
    expect(files.asked.first.scope.dslVersion, '1.5');
  });

  test('JSON lands as its value and binary as blob and type', () async {
    files.held['/work/a.json'] = utf8.encode('{"n":1}');
    files.held['/work/p.png'] = [1, 2, 3];
    await bench.run(read('client://workspace/a.json'));
    expect(got(), {'n': 1});
    await bench.run(read('client://workspace/p.png'));
    expect(got(), {'blob': base64Encode([1, 2, 3]), 'mimeType': 'image/png'});
  });

  test('the query is not part of the path', () async {
    files.held['/work/a.txt'] = utf8.encode('v');
    await bench.run(read('client://workspace/a.txt?v=2/../3'));
    expect(got(), 'v');
  });

  test('a traversal is refused before anyone is asked', () async {
    var asked = 0;
    bench.parts = RuntimeCapabilities(files: files, clientActions: {
      'client://workspace': (_) async {
        asked++;
        return {'success': true, 'data': 'x'};
      },
    });
    for (final action in ['read', 'subscribe', 'list']) {
      final result = await bench.run(
          {...read('client://workspace/../secret'), 'action': action});
      expect(result.errorCode, 'INVALID_PATH', reason: action);
    }
    expect(asked, 0);
    expect(files.asked, isEmpty);
  });

  test('a host may take a root whole', () async {
    HostRequest? seen;
    bench.parts = RuntimeCapabilities(files: files, clientActions: {
      'client://file': (request) async {
        seen = request;
        return {'success': true, 'data': 'from the host'};
      },
    });
    await bench.run(read('client://file//etc/motd'));
    expect(got(), 'from the host');
    expect(seen!.permission, 'file.read');
    expect(seen!.target.path, '/etc/motd');
    expect(files.asked, isEmpty);
  });

  test('a missing file and a missing part each have their code', () async {
    await bench.run(read('client://workspace/none.txt'));
    expect(bench.seen('error.code'), 'NOT_FOUND');
    bench.parts = RuntimeCapabilities.none;
    await bench.run(read('client://workspace/none.txt'));
    expect(bench.seen('error.code'), 'UNSUPPORTED');
  });

  testWidgets('with no part the resource handler takes it', (tester) async {
    final asked = <String>[];
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'title': 'P',
      'content': {
        'type': 'button',
        'label': 'go',
        'click': read('client://file//a.txt'),
      },
    }, useCache: false);
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(
        home: runtime.buildUI(
            onResourceRead: (uri, binding) async => asked.add(uri))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(asked, ['client://file//a.txt']);
  });

  group('temp and asset content', () {
    ClientResourceResolver resolver() =>
        ClientResourceResolver(files: files)..tempDirectory = '/tmp';

    test('two names with one last segment are two files', () async {
      final r = resolver();
      await r.write('client://temp/a.txt', 'flat');
      await r.write('client://temp/sub/a.txt', 'one');
      await r.write('client://temp/other/a.txt', 'two');
      expect((await r.resolve('client://temp/a.txt')).content, 'flat');
      expect((await r.resolve('client://temp/sub/a.txt')).content, 'one');
      expect((await r.resolve('client://temp/other/a.txt')).content, 'two');
    });

    test('binary comes as base64', () async {
      files.held['/tmp/mcp_p.png'] = [0xFF, 0xD8, 0x00];
      files.held['/tmp/mcp_x.bin'] = [0xFF, 0xFE];
      files.held['/tmp/mcp_x.log'] = utf8.encode('line');
      final image = await resolver().resolve('client://temp/p.png');
      expect(image.encoding, 'base64');
      expect(image.mimeType, 'image/png');
      expect(base64Decode(image.content!), [0xFF, 0xD8, 0x00]);
      expect((await resolver().resolve('client://temp/x.bin')).isBinary, isTrue);
      expect((await resolver().resolve('client://temp/x.log')).content, 'line');
    });

    test('an asset too', () async {
      final messenger = TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler(
          'flutter/assets',
          (_) async =>
              ByteData.sublistView(Uint8List.fromList([0xFF, 0xD8, 0x01])));
      addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
      rootBundle.clear();
      final image = await resolver().resolve('client://asset/logo.jpg');
      expect(image.success, isTrue, reason: '${image.error}');
      expect(base64Decode(image.content!), [0xFF, 0xD8, 0x01]);
    });
  });
}
