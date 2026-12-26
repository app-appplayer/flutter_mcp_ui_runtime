import 'dart:typed_data';

import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/host_action.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/param_reader.dart';
import 'package:flutter_mcp_ui_runtime/src/host/document_scope.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_gate.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/client_action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/executors/file_action_executor.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/built_in_calls.dart';

class _Files implements FilePort {
  String? suggestedName;
  FilePickOptions? options;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);

  @override
  Future<FileStat> stat(HostRequest request) async =>
      const FileStat(exists: true, isDirectory: true, size: 0);

  @override
  Future<List<FileEntry>> list(HostRequest request,
          {bool recursive = false}) async =>
      [
        for (final path in ['a.txt', 'b.log', 'sub/c.txt', 'sub/in/d.txt'])
          FileEntry(name: path.split('/').last, path: '/data/$path'),
      ];

  @override
  Future<List<PickedFile>> pick(
      HostRequest request, FilePickOptions options) async {
    this.options = options;
    return const [];
  }

  @override
  Future<SaveLocation?> pickSaveLocation(HostRequest request, Uint8List bytes,
      {String? suggestedName, List<String>? extensions, String? title}) async {
    this.suggestedName = suggestedName;
    this.extensions = extensions;
    offered = bytes;
    return chosen;
  }

  List<String>? extensions;
  Uint8List? offered;
  SaveLocation? chosen;
  final written = <String>[];

  @override
  Future<void> write(HostRequest request, Uint8List bytes,
      {bool append = false, bool createDirectory = true}) async {
    written.add(request.target.path!);
  }
}

/// The fields of the client actions (04 §4.12).
void main() {
  final executor = FileActionExecutor();
  final files = _Files();
  HostAction request(String type, {String? version, String? path}) =>
      hostActionOf(HostOperation(type,
          target: HostTarget(path: path),
          scope: DocumentScope.application(dslVersion: version)));

  Future<List<String>> listed(String pattern, String? version) async {
    final result = await executor.listFiles(
        {'path': '/data', 'pattern': pattern, 'recursive': true},
        files,
        request('client.listFiles', version: version, path: '/data'));
    return [
      for (final file in (result.data as Map)['files'] as List)
        ((file as Map)['path'] as String).substring('/data/'.length),
    ];
  }

  test('the pattern of a listing is a glob', () async {
    expect(await listed('*.txt', '1.5'),
        ['a.txt', 'sub/c.txt', 'sub/in/d.txt']);
    expect(await listed('?.{txt,log}', '1.5'), hasLength(4));
    expect(await listed('sub/*.txt', '1.5'), ['sub/c.txt']);
    expect(await listed('./**/d.txt', '1.5'), ['sub/in/d.txt']);
    expect(await listed(r'\.txt$', '1.5'), isEmpty);
  });

  test('an earlier version keeps its regular expression', () async {
    for (final version in ['1.4', '1.3', null]) {
      expect(await listed(r'\.log$', version), ['b.log'], reason: '$version');
      // Not a regular expression, and so the glob it is.
      expect(await listed('*.log', version), ['b.log'], reason: '$version');
    }
  });

  test('a save suggests the name the document wrote', () async {
    for (final field in ['fileName', 'defaultName', 'suggestedName']) {
      await executor.saveFile(
          ParamReader.named('client.saveFile',
              {'content': 'x', field: 'report-$field.csv'}),
          files,
          request('client.saveFile'));
      expect(files.suggestedName, 'report-$field.csv');
    }
  });

  test('a picker is told where the document asks to begin', () async {
    await executor.selectFile({'defaultPath': '/data/in'}, files,
        request('client.selectFile'));
    expect(files.options!.defaultPath, '/data/in');
  });

  test('a filter for every file offers every file', () async {
    Future<List<String>?> offered(Map<String, dynamic> action) async {
      await executor.selectFile(action, files, request('client.selectFile'));
      await executor.saveFile(
          {...action, 'content': 'x'}, files, request('client.saveFile'));
      expect(files.extensions, files.options!.extensions);
      return files.extensions;
    }

    Map<String, dynamic> filters(List<List<String>> each) => {
          'filters': [
            for (final extensions in each)
              {'name': 'n', 'extensions': extensions},
          ],
        };
    expect(await offered(filters([['json'], ['*']])), isNull);
    expect(await offered(filters([['*.*']])), isNull);
    expect(await offered(filters([['.json', '*.txt'], ['tar.gz']])),
        ['json', 'txt', 'tar.gz']);
    expect(await offered({'allowedExtensions': ['*']}), isNull);
  });

  test('a chooser that saves is not written after', () async {
    files.chosen = const SaveLocation.written(name: 'a.txt');
    final saved = await executor.saveFile(
        {'content': 'abc'}, files, request('client.saveFile'));
    expect(files.offered, 'abc'.codeUnits);
    expect(files.written, isEmpty);
    expect(saved.data, containsPair('name', 'a.txt'));
    expect(saved.data, containsPair('size', 3));

    files.chosen = const SaveLocation('/chosen/a.txt');
    await executor.saveFile(
        {'content': 'abc'}, files, request('client.saveFile'));
    expect(files.written, ['/chosen/a.txt']);
    files.chosen = null;
  });

  test('a chooser the person closed answers CANCELED from 1.5 on', () async {
    for (final version in ['1.4', '1.5']) {
      final results = [
        await executor.selectFile(
            {}, files, request('client.selectFile', version: version)),
        await executor.saveFile({'content': 'x'}, files,
            request('client.saveFile', version: version)),
      ];
      for (final result in results) {
        expect(result.success, version == '1.4');
        expect(result.errorCode, version == '1.4' ? isNull : 'CANCELED');
      }
    }
  });

  test('the clipboard operation is read wherever it is written', () {
    for (final action in <Map<String, dynamic>>[
      {
        'params': {'action': 'write'},
      },
      {'action': 'write'},
      {'operation': 'write'},
    ]) {
      expect(ClientActionHandler.clipboardOperation(action), 'write');
      expect(PermissionManager.clipboardOperation(action), 'write',
          reason: 'weighed as what is performed');
    }
    expect(ClientActionHandler.clipboardOperation(const {}), 'read');
  });
}
