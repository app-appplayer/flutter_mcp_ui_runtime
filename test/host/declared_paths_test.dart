import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_test/flutter_test.dart';

class _Files implements FilePort {
  _Files({this.links = const {}, this.entries = const []});

  /// Where a path leads, for the paths that lead elsewhere.
  Map<String, String> links;
  final List<FileEntry> entries;
  final performed = <String>[];
  final changes = StreamController<FileChange>();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);

  String _leads(String path) {
    for (final link in links.entries) {
      if (path == link.key) return link.value;
      if (path.startsWith('${link.key}/')) {
        return link.value + path.substring(link.key.length);
      }
    }
    return path;
  }

  @override
  Future<FileStat> stat(HostRequest request) async => FileStat(
      exists: true, size: 1, resolvedPath: _leads(request.target.path!));

  @override
  Future<Uint8List> read(HostRequest request,
      {int offset = 0, int? length}) async {
    performed.add('read');
    return Uint8List(0);
  }

  @override
  Future<List<FileEntry>> list(HostRequest request,
      {bool recursive = false}) async {
    performed.add('list');
    return entries;
  }

  @override
  Future<HostStream<FileChange>> watch(HostRequest request,
          {bool recursive = false}) async =>
      HostStream(changes.stream, () async {});
}

/// What a declaration admits and leaves out, where links lead and in what a
/// listing or a watch hands over (07 §7.3.1, 08 §8.4.2).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HostRequest request(String action, String path, Map<String, dynamic> read) =>
      HostRequest(
        action: action,
        params: {'path': path},
        target: HostTarget(path: path),
        scope: PermissionScope(
            declaration: PermissionsConfig.fromJson({'file.read': read})),
      );
  FilePort held(_Files files, {Future<PermissionDecision?> Function()? ask}) {
    final manager = PermissionManager(null)..trustLevel = TrustLevel.full;
    if (ask != null) manager.requestPromptHandler = (_) => ask();
    return BuiltInPolicy(manager: manager)
        .over(RuntimeCapabilities(files: files))
        .files!;
  }

  Future<String> outcome(Future<Object?> call) async {
    try {
      await call;
      return 'admitted';
    } on HostError catch (error) {
      return error.code;
    }
  }

  const data = {
    'paths': ['/data'],
    'excludePaths': ['/data/secrets'],
  };

  test('a link into an excluded path is refused', () async {
    final files = _Files(links: {'/data/open': '/data/secrets'});
    final port = held(files);
    expect(
        await outcome(
            port.read(request('client.readFile', '/data/open/k', data))),
        'PERMISSION_DENIED');
    expect(files.performed, isEmpty);
    expect(
        await outcome(port.read(request('client.readFile', '/data/k', data))),
        'admitted');
  });

  test('an exclusion that is itself a link covers where it leads', () async {
    final files = _Files(links: {'/data/secrets': '/data/vault'});
    expect(
        await outcome(held(files)
            .read(request('client.readFile', '/data/vault/k', data))),
        'PERMISSION_DENIED');
  });

  test('a glob is held where its links lead', () async {
    const globs = {
      'paths': ['/data/*.txt'],
    };
    final files = _Files(links: {'/data': '/mnt/data'});
    expect(
        await outcome(
            held(files).read(request('client.readFile', '/data/a.txt', globs))),
        'admitted');
    files.links = {'/data/a.txt': '/etc/passwd'};
    expect(
        await outcome(
            held(files).read(request('client.readFile', '/data/a.txt', globs))),
        'PERMISSION_DENIED');
  });

  test('a listing leaves out what the document may not read', () async {
    FileEntry entry(String name, {bool isDirectory = false}) => FileEntry(
        name: name, path: '/data/$name', isDirectory: isDirectory);
    final files = _Files(entries: [
      entry('a.txt'),
      entry('b.log'),
      entry('sub', isDirectory: true),
      entry('Secrets', isDirectory: true),
    ]);
    Future<List<String>> names(Map<String, dynamic> read) async => [
          for (final entry
              in await held(files).list(request('client.listFiles', '/data', read)))
            entry.name,
        ];
    expect(await names(data), ['a.txt', 'b.log', 'sub']);
    expect(
        await names({
          'paths': ['/dat*', '/data/*.txt'],
        }),
        ['a.txt', 'sub', 'Secrets']);
  });

  test('a watch says nothing of an excluded path', () async {
    final files = _Files();
    final watch = await held(files)
        .watch(request('client.watchDirectory', '/data', data), recursive: true);
    final seen = <String>[];
    watch.events.listen((change) => seen.add(change.path));
    for (final path in ['/data/a', '/data/secrets/k', '/data/b']) {
      files.changes.add(FileChange(type: 'modify', path: path));
    }
    await pumpEventQueue();
    expect(seen, ['/data/a', '/data/b']);
  });

  test('a watch of a directory a glob opens tells of what is admitted',
      () async {
    final files = _Files();
    final watch = await held(files).watch(
        request('client.watchDirectory', '/data', {
          'paths': ['/dat*', '/data/*.txt'],
        }),
        recursive: true);
    final seen = <String>[];
    watch.events.listen((change) => seen.add(change.path));
    for (final path in ['/data/a.txt', '/data/b.log']) {
      files.changes.add(FileChange(type: 'modify', path: path));
    }
    await pumpEventQueue();
    expect(seen, ['/data/a.txt']);
  });

  group('a question', () {
    const asks = {
      'paths': ['/data'],
      'requireConfirmation': true,
    };

    test('about a listing is answered for its directory', () async {
      var asked = 0;
      final port = held(_Files(), ask: () async {
        asked++;
        return PermissionDecision.grant(remember: true, scope: '/data');
      });
      Future<Object?> list(String path) =>
          port.list(request('client.listFiles', path, asks));
      await list('/data');
      await list('/data');
      expect(asked, 1);
      await list('/data/sub');
      expect(asked, 2, reason: 'another directory is another question');
    });

    test('is not put for what no answer would admit', () async {
      var asked = 0;
      final files = _Files(links: {'/data/l': '/etc'});
      final port = held(files, ask: () async {
        asked++;
        return PermissionDecision.grant();
      });
      for (final call in <Future<Object?> Function()>[
        () => port.read(request('client.readFile', '/data/l/x', asks)),
        () => port.list(request('client.listFiles', '/data/l', asks)),
        () => port.stat(request('client.readFile', '/data/l/x', asks)),
        () => port.watch(request('client.watchFile', '/data/l/x', asks)),
      ]) {
        expect(await outcome(call()), 'PERMISSION_DENIED');
      }
      expect(asked, 0);
    });

    test('leaves the link to be followed again under the answer', () async {
      final files = _Files();
      final port = held(files, ask: () async {
        files.links = {'/data/a': '/etc/passwd'};
        return PermissionDecision.grant();
      });
      expect(
          await outcome(port.read(request('client.readFile', '/data/a', asks))),
          'PERMISSION_DENIED');
      expect(files.performed, isEmpty);
    });
  });
}
