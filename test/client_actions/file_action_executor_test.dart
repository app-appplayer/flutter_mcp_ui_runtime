// The file client-action surface: 22% covered before this file.
//
// Every method here answers with an `ActionResult`, and the failure answers
// are the ones a document actually meets — a missing path, a file that is not
// there, a picker the user cancelled. Those were the uncovered lines, which is
// exactly backwards: the happy path is the one an author notices is broken.
//
// The picker is swapped for a fake through `FilePicker.platform`; the file
// system is real, inside a temp directory, because faking `dart:io` would test
// the fake.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/executors/file_action_executor.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/built_in_calls.dart';

/// A picker that answers what the test tells it to, and records how it was
/// asked — the parameters are half of what these methods do.
class _FakePicker extends FilePicker {
  _FakePicker({this.pick, this.save});

  final FilePickerResult? pick;
  final String? save;

  bool allowMultiple = false;
  FileType? type;
  List<String>? allowedExtensions;
  String? dialogTitle;
  String? fileName;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 20,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    this.dialogTitle = dialogTitle;
    this.type = type;
    this.allowedExtensions = allowedExtensions;
    this.allowMultiple = allowMultiple;
    return pick;
  }

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    bool lockParentWindow = false,
    Uint8List? bytes,
  }) async {
    this.dialogTitle = dialogTitle;
    this.fileName = fileName;
    this.type = type;
    this.allowedExtensions = allowedExtensions;
    return save;
  }
}

FilePickerResult _picked(List<PlatformFile> files) => FilePickerResult(files);

void main() {
  late FileActionExecutor executor;
  late Directory tmp;
  late RenderContext context;

  setUp(() {
    executor = FileActionExecutor();
    tmp = Directory.systemTemp.createTempSync('file_action_');
    // These methods never touch the context; passing a real one would drag the
    // whole renderer in for nothing.
    context = _nullContext();
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('selectFile', () {
    test('a cancelled picker is a success with no data, not an error',
        () async {
      FilePicker.platform = _FakePicker(pick: null);
      final result = await executor.selectFileBuiltIn({}, context);
      expect(result.success, isTrue,
          reason: 'the user declining is not a failure of the action');
      expect(result.data, isNull);
    });

    test('spec filter objects become extensions, dots stripped', () async {
      final picker = _FakePicker(
        pick:
            _picked([PlatformFile(name: 'a.png', size: 3, path: '/tmp/a.png')]),
      );
      FilePicker.platform = picker;

      await executor.selectFileBuiltIn({
        'title': 'Pick art',
        'filters': [
          {
            'name': 'Images',
            'extensions': ['.png', 'jpg']
          },
        ],
      }, context);

      expect(picker.allowedExtensions, ['png', 'jpg']);
      expect(picker.type, FileType.custom);
      expect(picker.dialogTitle, 'Pick art');
    });

    test('the flat allowedExtensions form is accepted too', () async {
      final picker = _FakePicker(pick: _picked(const []));
      FilePicker.platform = picker;
      await executor.selectFileBuiltIn({
        'allowedExtensions': ['.pdf']
      }, context);
      expect(picker.allowedExtensions, ['pdf']);
    });

    test('no filters means any type, and no extension list', () async {
      final picker = _FakePicker(pick: _picked(const []));
      FilePicker.platform = picker;
      await executor.selectFileBuiltIn({}, context);
      expect(picker.type, FileType.any);
      expect(picker.allowedExtensions, isNull);
    });

    test('single vs multiple shape the result differently', () async {
      final files = [
        PlatformFile(name: 'a.png', size: 3, path: '/tmp/a.png'),
        PlatformFile(name: 'b.png', size: 4, path: '/tmp/b.png'),
      ];

      FilePicker.platform = _FakePicker(pick: _picked(files));
      final single = await executor.selectFileBuiltIn({}, context);
      expect(single.data, isA<Map<String, dynamic>>(),
          reason: 'one file is an object, so a document reads `.name`');
      expect((single.data as Map)['name'], 'a.png');

      FilePicker.platform = _FakePicker(pick: _picked(files));
      final many = await executor.selectFileBuiltIn({'multiple': true}, context);
      expect(many.data, isA<List<dynamic>>());
      expect((many.data as List).length, 2);
    });
  });

  group('readFile', () {
    test('a missing path parameter is reported', () async {
      final result = await executor.readFileBuiltIn({}, context);
      expect(result.success, isFalse);
      expect(result.error, contains('Path parameter is required'));
    });

    test('a file that is not there is reported with its path', () async {
      final missing = '${tmp.path}/nope.txt';
      final result = await executor.readFileBuiltIn({'path': missing}, context);
      expect(result.success, isFalse);
      expect(result.error, contains(missing));
    });

    test('text: content, size and mime type', () async {
      final file = File('${tmp.path}/note.txt')..writeAsStringSync('hello');
      final result = await executor.readFileBuiltIn({'path': file.path}, context);

      expect(result.success, isTrue);
      final data = result.data as Map<String, dynamic>;
      expect(data['content'], 'hello');
      expect(data['size'], 5);
      expect(data['binary'], isFalse);
      expect(data['mimeType'], 'text/plain');
      expect(data['lastModified'], isNotEmpty);
    });

    test('binary: bytes rather than a string', () async {
      final file = File('${tmp.path}/blob.bin')
        ..writeAsBytesSync([0, 1, 2, 250]);
      final result =
          await executor.readFileBuiltIn({'path': file.path, 'binary': true}, context);

      final data = result.data as Map<String, dynamic>;
      expect(data['binary'], isTrue);
      expect(data['content'], [0, 1, 2, 250]);
      expect(data['size'], 4);
      expect(data['mimeType'], 'application/octet-stream');
    });

    test('a named encoding is honoured', () async {
      final file = File('${tmp.path}/latin.txt')
        ..writeAsBytesSync(latin1.encode('café'));
      final utf8Read = await executor.readFileBuiltIn({'path': file.path}, context);
      final latinRead = await executor
          .readFileBuiltIn({'path': file.path, 'encoding': 'latin1'}, context);

      expect((latinRead.data as Map)['content'], 'café');
      expect((utf8Read.data as Map?)?['content'], isNot('café'),
          reason: 'the same bytes read as utf-8 are not the same string — and '
              'when the decoder refuses outright the read fails, which is also '
              'not the latin1 answer');
    });
  });

  group('writeFile', () {
    test('a missing path is reported', () async {
      final result = await executor.writeFileBuiltIn({'content': 'x'}, context);
      expect(result.success, isFalse);
      expect(result.error, contains('Path'));
    });

    test('writes text and reports where and how much', () async {
      final path = '${tmp.path}/out/deep/note.txt';
      final result =
          await executor.writeFileBuiltIn({'path': path, 'content': 'hello'}, context);

      expect(result.success, isTrue);
      expect(File(path).readAsStringSync(), 'hello',
          reason: 'a missing parent directory is created, not an error');
      expect((result.data as Map)['path'], path);
    });

    test('append adds instead of replacing', () async {
      final path = '${tmp.path}/log.txt';
      await executor.writeFileBuiltIn({'path': path, 'content': 'a'}, context);
      await executor
          .writeFileBuiltIn({'path': path, 'content': 'b', 'append': true}, context);
      expect(File(path).readAsStringSync(), 'ab');

      await executor.writeFileBuiltIn({'path': path, 'content': 'c'}, context);
      expect(File(path).readAsStringSync(), 'c',
          reason: 'without append the file is replaced');
    });

    test('a byte list is written as bytes', () async {
      final path = '${tmp.path}/blob.bin';
      final result = await executor.writeFileBuiltIn({
        'path': path,
        'content': [1, 2, 3]
      }, context);
      expect(result.success, isTrue);
      expect(File(path).readAsBytesSync(), [1, 2, 3]);
    });
  });

  group('saveFile', () {
    test('content is required', () async {
      FilePicker.platform = _FakePicker(save: null);
      final result = await executor.saveFileBuiltIn({}, context);
      expect(result.success, isFalse);
      expect(result.error, contains('Content parameter is required'));
    });

    test('a cancelled dialog is a success with no data', () async {
      FilePicker.platform = _FakePicker(save: null);
      final result = await executor.saveFileBuiltIn({'content': 'x'}, context);
      expect(result.success, isTrue);
      expect(result.data, isNull);
    });

    test('writes to the chosen path and reports its size', () async {
      final target = '${tmp.path}/chosen/report.txt';
      final picker = _FakePicker(save: target);
      FilePicker.platform = picker;

      final result = await executor.saveFileBuiltIn({
        'content': 'saved',
        'fileName': 'report.txt',
        'title': 'Save the report',
        'allowedExtensions': ['.txt'],
      }, context);

      expect(File(target).readAsStringSync(), 'saved');
      final data = result.data as Map<String, dynamic>;
      expect(data['path'], target);
      expect(data['size'], 5);
      expect(picker.fileName, 'report.txt');
      expect(picker.dialogTitle, 'Save the report');
      expect(picker.allowedExtensions, ['txt']);
      expect(picker.type, FileType.custom);
    });

    test('bytes are saved as bytes', () async {
      final target = '${tmp.path}/blob.bin';
      FilePicker.platform = _FakePicker(save: target);
      await executor.saveFileBuiltIn({
        'content': [7, 8]
      }, context);
      expect(File(target).readAsBytesSync(), [7, 8]);
    });
  });

  group('listFiles', () {
    setUp(() {
      File('${tmp.path}/a.txt').writeAsStringSync('aaa');
      File('${tmp.path}/b.log').writeAsStringSync('bb');
      File('${tmp.path}/.hidden').writeAsStringSync('h');
      Directory('${tmp.path}/sub').createSync();
      File('${tmp.path}/sub/c.txt').writeAsStringSync('c');
    });

    test('a missing path is reported', () async {
      final result = await executor.listFilesBuiltIn({}, context);
      expect(result.success, isFalse);
      expect(result.error, contains('Path parameter is required'));
    });

    test('a directory that is not there is reported', () async {
      final result =
          await executor.listFilesBuiltIn({'path': '${tmp.path}/nope'}, context);
      expect(result.success, isFalse);
      expect(result.error, contains('Directory not found'));
    });

    test('hidden entries are left out unless asked for', () async {
      final plain = await executor.listFilesBuiltIn({'path': tmp.path}, context);
      final names = ((plain.data as Map)['files'] as List)
          .map((e) => (e as Map)['name'] as String)
          .toList();
      expect(names, isNot(contains('.hidden')));

      final all = await executor
          .listFilesBuiltIn({'path': tmp.path, 'includeHidden': true}, context);
      final allNames = ((all.data as Map)['files'] as List)
          .map((e) => (e as Map)['name'] as String)
          .toList();
      expect(allNames, contains('.hidden'));
    });

    test('a pattern filters, and recursive reaches the subdirectory', () async {
      final flat = await executor
          .listFilesBuiltIn({'path': tmp.path, 'pattern': r'\.txt$'}, context);
      expect(((flat.data as Map)['files'] as List).length, 1);

      final deep = await executor.listFilesBuiltIn(
          {'path': tmp.path, 'pattern': r'\.txt$', 'recursive': true}, context);
      expect(((deep.data as Map)['files'] as List).length, 2,
          reason: 'recursive must include `sub/c.txt`');
    });

    test('sortBy name and size order the answer', () async {
      final bySize = await executor
          .listFilesBuiltIn({'path': tmp.path, 'sortBy': 'size'}, context);
      final sizes = ((bySize.data as Map)['files'] as List)
          .map((e) => (e as Map)['size'] as int)
          .toList();
      final sorted = [...sizes]..sort();
      expect(sizes, sorted);

      final byName = await executor
          .listFilesBuiltIn({'path': tmp.path, 'sortBy': 'name'}, context);
      final names = ((byName.data as Map)['files'] as List)
          .map((e) => (e as Map)['name'] as String)
          .toList();
      final alpha = [...names]..sort();
      expect(names, alpha);
    });

    test('limit truncates', () async {
      final result =
          await executor.listFilesBuiltIn({'path': tmp.path, 'limit': 1}, context);
      expect(((result.data as Map)['files'] as List).length, 1);
    });

    test('an entry says whether it is a directory', () async {
      final result = await executor.listFilesBuiltIn({'path': tmp.path}, context);
      final entry = ((result.data as Map)['files'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((e) => e['name'] == 'sub');
      expect(entry['type'], 'directory');
    });
  });
  group('writeFile — the shapes and refusals', () {
    test('a missing path or content is refused by name', () async {
      expect((await executor.writeFileBuiltIn(<String, dynamic>{}, context)).error,
          contains('Path parameter is required'));
      expect(
          (await executor.writeFileBuiltIn(
                  <String, dynamic>{'path': '${tmp.path}/a.txt'}, context))
              .error,
          contains('Content parameter is required'),
          reason: 'writing nothing would truncate a file the document meant '
              'to append to');
    });

    test('a write says whether it created or overwrote', () async {
      final path = '${tmp.path}/notes/a.txt';

      final created = await executor.writeFileBuiltIn(<String, dynamic>{
        'path': path,
        'content': 'one',
      }, context);
      expect(created.success, isTrue);
      expect((created.data! as Map)['created'], isTrue);
      expect(File(path).existsSync(), isTrue,
          reason: 'the parent directory is created on the way, which is what '
              '`createDirectory` defaults to');

      final overwritten = await executor.writeFileBuiltIn(<String, dynamic>{
        'path': path,
        'content': 'two',
      }, context);
      expect((overwritten.data! as Map)['overwritten'], isTrue);
      expect(File(path).readAsStringSync(), 'two');
    });

    test('appending adds to what is there', () async {
      final path = '${tmp.path}/a.txt';
      await executor.writeFileBuiltIn(
          <String, dynamic>{'path': path, 'content': 'one'}, context);
      await executor.writeFileBuiltIn(<String, dynamic>{
        'path': path,
        'content': ' two',
        'append': true,
      }, context);

      expect(File(path).readAsStringSync(), 'one two');
    });

    test('binary content is written as bytes, and appended as bytes', () async {
      final path = '${tmp.path}/a.bin';

      await executor.writeFileBuiltIn(<String, dynamic>{
        'path': path,
        'content': <int>[1, 2, 3],
      }, context);
      expect(File(path).readAsBytesSync(), <int>[1, 2, 3]);

      await executor.writeFileBuiltIn(<String, dynamic>{
        'path': path,
        'content': <int>[4, 5],
        'append': true,
      }, context);
      expect(File(path).readAsBytesSync(), <int>[1, 2, 3, 4, 5],
          reason: 'appending bytes by re-encoding them as text would corrupt '
              'the file');
    });

    test('each named encoding is honoured', () async {
      for (final name in const [
        'utf-8',
        'utf8',
        'latin1',
        'iso-8859-1',
        'ascii',
      ]) {
        final path = '${tmp.path}/${name.replaceAll('-', '')}.txt';
        final result = await executor.writeFileBuiltIn(<String, dynamic>{
          'path': path,
          'content': 'plain',
          'encoding': name,
        }, context);

        expect(result.success, isTrue, reason: name);
        expect(File(path).readAsStringSync(), 'plain', reason: name);
      }
    });

    test('a path that cannot be written is reported, not thrown', () async {
      final result = await executor.writeFileBuiltIn(<String, dynamic>{
        'path': tmp.path, // a directory
        'content': 'x',
      }, context);

      expect(result.success, isFalse);
      expect(result.error, contains('Failed to write file'));
    });
  });

  group('readFile — mime types and binary', () {
    test('a missing path, and a file that is not there', () async {
      expect((await executor.readFileBuiltIn(<String, dynamic>{}, context)).error,
          contains('Path parameter is required'));
      expect(
          (await executor.readFileBuiltIn(
                  <String, dynamic>{'path': '${tmp.path}/nope.txt'}, context))
              .error,
          contains('File not found'));
    });

    test('a text read carries the mime type it inferred', () async {
      final path = '${tmp.path}/a.csv';
      File(path).writeAsStringSync('a,b');

      final result =
          await executor.readFileBuiltIn(<String, dynamic>{'path': path}, context);

      expect((result.data! as Map)['content'], 'a,b');
      expect((result.data! as Map)['mimeType'], 'text/csv',
          reason: 'the type is what a document uses to decide how to show '
              'what it just read');
    });

    test('an unknown extension reads as opaque bytes rather than guessing',
        () async {
      final path = '${tmp.path}/a.unheardof';
      File(path).writeAsStringSync('x');

      final result =
          await executor.readFileBuiltIn(<String, dynamic>{'path': path}, context);

      expect((result.data! as Map)['mimeType'], 'application/octet-stream');
    });

    test('a binary read returns bytes and says so', () async {
      final path = '${tmp.path}/a.bin';
      File(path).writeAsBytesSync(<int>[1, 2, 3]);

      final result = await executor
          .readFileBuiltIn(<String, dynamic>{'path': path, 'binary': true}, context);

      expect((result.data! as Map)['binary'], isTrue);
      expect((result.data! as Map)['size'], 3);
    });
  });

  // Spec 04 §4.12.2: `encoding: base64` with `offset` and `length`, `size` in
  // bytes, `INVALID_RANGE` and `TOO_LARGE`.
  group('readFile — base64 and byte ranges', () {
    late String path;
    final bytes = List<int>.generate(10, (i) => i * 25); // 0..225

    setUp(() {
      path = '${tmp.path}/range.bin';
      File(path).writeAsBytesSync(bytes);
    });

    Future<Map<String, dynamic>> read(Map<String, dynamic> params) async {
      final result =
          await executor.readFileBuiltIn({'path': path, ...params}, context);
      expect(result.success, isTrue, reason: result.error);
      return result.data as Map<String, dynamic>;
    }

    test('base64 without a range is the whole file', () async {
      final data = await read({'encoding': 'base64'});
      expect(base64Decode(data['content'] as String), bytes);
      expect(data['encoding'], 'base64');
      expect(data['offset'], 0);
      expect(data['length'], 10);
      expect(data['size'], 10);
    });

    test('offset and length read only that range', () async {
      final data = await read({'encoding': 'base64', 'offset': 3, 'length': 4});
      expect(base64Decode(data['content'] as String), bytes.sublist(3, 7));
      expect(data['offset'], 3);
      expect(data['length'], 4);
      expect(data['size'], 10, reason: 'size is the whole file, not the part');
    });

    test('a length running past the end reads to the end', () async {
      final data =
          await read({'encoding': 'base64', 'offset': 8, 'length': 50});
      expect(base64Decode(data['content'] as String), bytes.sublist(8));
      expect(data['length'], 2);
    });

    test('an offset at the end reads nothing', () async {
      final data = await read({'encoding': 'base64', 'offset': 10});
      expect(data['content'], '');
      expect(data['length'], 0);
    });

    test('numeric strings from bindings are accepted', () async {
      final data =
          await read({'encoding': 'base64', 'offset': '2', 'length': '2'});
      expect(base64Decode(data['content'] as String), bytes.sublist(2, 4));
    });

    test('an offset past the end is INVALID_RANGE', () async {
      final result = await executor.readFileBuiltIn(
          {'path': path, 'encoding': 'base64', 'offset': 11}, context);
      expect(result.success, isFalse);
      expect(result.errorCode, 'INVALID_RANGE');
    });

    test('a negative offset or length is INVALID_RANGE', () async {
      for (final params in [
        {'offset': -1},
        {'length': -1},
      ]) {
        final result = await executor
            .readFileBuiltIn({'path': path, 'encoding': 'base64', ...params}, context);
        expect(result.errorCode, 'INVALID_RANGE', reason: '$params');
      }
    });

    test('a read above the limit is TOO_LARGE and carries the limit', () async {
      final small = FileActionExecutor(maxReadBytes: 4);
      final result =
          await small.readFileBuiltIn({'path': path, 'encoding': 'base64'}, context);
      expect(result.success, isFalse);
      expect(result.errorCode, 'TOO_LARGE');
      expect(result.errorDetails, {'limit': 4});

      final part = await small.readFileBuiltIn(
          {'path': path, 'encoding': 'base64', 'offset': 4, 'length': 4},
          context);
      expect(part.success, isTrue,
          reason: 'the limit is per read, so the file is readable in parts');
      expect(base64Decode((part.data as Map)['content'] as String),
          bytes.sublist(4, 8));
    });

    test('a text file above the limit is TOO_LARGE', () async {
      final textPath = '${tmp.path}/big.txt';
      File(textPath).writeAsStringSync('abcdefgh');
      final result = await FileActionExecutor(maxReadBytes: 4)
          .readFileBuiltIn({'path': textPath}, context);
      expect(result.errorCode, 'TOO_LARGE');
    });

    test('a text read reports size in bytes, not characters', () async {
      final textPath = '${tmp.path}/ko.txt';
      File(textPath).writeAsStringSync('가나'); // 6 bytes in UTF-8
      final result = await executor.readFileBuiltIn({'path': textPath}, context);
      final data = result.data as Map<String, dynamic>;
      expect(data['content'], '가나');
      expect(data['size'], 6);
    });

    test('a missing file is NOT_FOUND', () async {
      final result = await executor.readFileBuiltIn(
          {'path': '${tmp.path}/none.bin', 'encoding': 'base64'}, context);
      expect(result.errorCode, 'NOT_FOUND');
    });
  });

  // Text reads take the same byte range and keep whole characters
  // (spec 04 §4.12.2).
  group('readFile — text in parts', () {
    late String path;
    // 'a' (1 byte) · '가' (3) · 'b' (1) · '😀' (4) · 'c' (1) = 10 bytes.
    const text = 'a가b😀c';

    setUp(() {
      path = '${tmp.path}/mixed.txt';
      File(path).writeAsStringSync(text);
    });

    Future<Map<String, dynamic>> read(Map<String, dynamic> params,
        {FileActionExecutor? using}) async {
      final result = await (using ?? executor).readFileBuiltIn({'path': path, ...params}, context);
      expect(result.success, isTrue, reason: result.error);
      return result.data as Map<String, dynamic>;
    }

    test('a range on whole characters reads exactly that range', () async {
      final data = await read({'offset': 1, 'length': 4});
      expect(data['content'], '가b');
      expect(data['offset'], 1);
      expect(data['length'], 4);
      expect(data['size'], 10);
    });

    test('an end inside a character moves back before it', () async {
      final data = await read({'offset': 0, 'length': 3});
      expect(data['content'], 'a');
      expect(data['length'], 1);
    });

    test('a start inside a character moves past it', () async {
      final data = await read({'offset': 2, 'length': 8});
      expect(data['content'], 'b😀c');
      expect(data['offset'], 4);
      expect(data['length'], 6);
    });

    test('a range holding no whole character widens to one', () async {
      final data = await read({'offset': 5, 'length': 1});
      expect(data['content'], '😀');
      expect(data['offset'], 5);
      expect(data['length'], 4);
    });

    test('length 0 reads nothing', () async {
      final data = await read({'offset': 1, 'length': 0});
      expect(data['content'], '');
      expect(data['length'], 0);
    });

    test('parts read at offset + length rebuild the text', () async {
      final parts = StringBuffer();
      var offset = 0;
      while (offset < 10) {
        final data = await read({'offset': offset, 'length': 2});
        parts.write(data['content']);
        offset = (data['offset'] as int) + (data['length'] as int);
      }
      expect(parts.toString(), text);
    });

    test('a file above the limit is read in text parts', () async {
      final small = FileActionExecutor(maxReadBytes: 4);
      final whole = await small.readFileBuiltIn({'path': path}, context);
      expect(whole.errorCode, 'TOO_LARGE');
      expect(whole.errorDetails, {'limit': 4});

      final parts = StringBuffer();
      var offset = 0;
      while (offset < 10) {
        final data = await read({'offset': offset, 'length': 4}, using: small);
        parts.write(data['content']);
        offset = (data['offset'] as int) + (data['length'] as int);
      }
      expect(parts.toString(), text);
    });

    test('latin1 reads the byte range as is', () async {
      final latinPath = '${tmp.path}/latin.txt';
      File(latinPath).writeAsBytesSync(latin1.encode('café!'));
      final result = await executor.readFileBuiltIn(
          {'path': latinPath, 'encoding': 'latin1', 'offset': 2, 'length': 2},
          context);
      final data = result.data as Map<String, dynamic>;
      expect(data['content'], 'fé');
      expect(data['offset'], 2);
      expect(data['length'], 2);
    });
  });

  // An encoding is named, never guessed: text read or written under the
  // wrong encoding is silently different text.
  group('encodings', () {
    test('reading under an unknown encoding is refused', () async {
      final path = '${tmp.path}/plain.txt';
      File(path).writeAsStringSync('hello');

      final result = await executor
          .readFileBuiltIn({'path': path, 'encoding': 'utf-16'}, context);

      expect(result.success, isFalse);
      expect(result.errorCode, 'UNSUPPORTED');
      expect(result.errorDetails, {'encoding': 'utf-16'});
    });

    test('writing under an unknown encoding is refused and writes nothing',
        () async {
      final path = '${tmp.path}/never.txt';

      final result = await executor.writeFileBuiltIn(
          {'path': path, 'content': 'hello', 'encoding': 'utf-16'}, context);

      expect(result.success, isFalse);
      expect(result.errorCode, 'UNSUPPORTED');
      expect(File(path).existsSync(), isFalse);
    });

    test('base64 content is written as its bytes, and read back the same',
        () async {
      final path = '${tmp.path}/bytes.bin';
      final bytes = [0, 255, 16, 128, 7];

      final written = await executor.writeFileBuiltIn(
          {'path': path, 'content': base64.encode(bytes), 'encoding': 'base64'},
          context);
      expect(written.success, isTrue, reason: written.error);
      expect(File(path).readAsBytesSync(), bytes);

      final read = await executor
          .readFileBuiltIn({'path': path, 'encoding': 'base64'}, context);
      expect((read.data as Map)['content'], base64.encode(bytes));
    });

    test('base64 content appends as bytes', () async {
      final path = '${tmp.path}/parts.bin';
      for (final part in [
        [1, 2, 3],
        [4, 5]
      ]) {
        final result = await executor.writeFileBuiltIn({
          'path': path,
          'content': base64.encode(part),
          'encoding': 'base64',
          'append': true,
        }, context);
        expect(result.success, isTrue, reason: result.error);
      }
      expect(File(path).readAsBytesSync(), [1, 2, 3, 4, 5]);
    });

    test('an object and an array are written as JSON', () async {
      for (final (content, text) in [
        ({'a': 1, 'b': ['x', null]}, '{"a":1,"b":["x",null]}'),
        (<Object?>[1, 'two'], '[1,"two"]'),
        (7, '7'),
      ]) {
        final path = '${tmp.path}/data.json';
        final result = await executor
            .writeFileBuiltIn({'path': path, 'content': content}, context);
        expect(result.success, isTrue, reason: result.error);
        expect(File(path).readAsStringSync(), text);
      }
    });

    test('an object JSON has no form for writes nothing', () async {
      final path = '${tmp.path}/none.json';
      final result = await executor.writeFileBuiltIn({
        'path': path,
        'content': {'at': Object()},
      }, context);
      expect(result.errorCode, 'INVALID_CONTENT');
      expect(File(path).existsSync(), isFalse);
    });

    test('content that is not base64 is refused and writes nothing', () async {
      final path = '${tmp.path}/bad.bin';

      final result = await executor.writeFileBuiltIn(
          {'path': path, 'content': 'not base64!', 'encoding': 'base64'},
          context);

      expect(result.success, isFalse);
      expect(result.errorCode, 'INVALID_CONTENT');
      expect(File(path).existsSync(), isFalse);
    });

    test('text its encoding cannot carry is refused', () async {
      final path = '${tmp.path}/ascii.txt';

      final result = await executor.writeFileBuiltIn(
          {'path': path, 'content': '가', 'encoding': 'ascii'}, context);

      expect(result.success, isFalse);
      expect(result.errorCode, 'INVALID_CONTENT');
    });

    test('text writes and appends under its encoding', () async {
      final path = '${tmp.path}/latin.txt';
      await executor.writeFileBuiltIn(
          {'path': path, 'content': 'caf', 'encoding': 'latin1'}, context);
      await executor.writeFileBuiltIn({
        'path': path,
        'content': 'é',
        'encoding': 'latin1',
        'append': true,
      }, context);
      expect(File(path).readAsBytesSync(), [0x63, 0x61, 0x66, 0xE9]);
    });
  });

  group('listFiles — sorting and limits', () {
    setUp(() {
      File('${tmp.path}/b.txt').writeAsStringSync('bb');
      File('${tmp.path}/a.txt').writeAsStringSync('a');
      Directory('${tmp.path}/sub').createSync();
      File('${tmp.path}/sub/c.txt').writeAsStringSync('ccc');
    });

    Future<List<dynamic>> list(Map<String, dynamic> action) async {
      final result = await executor
          .listFilesBuiltIn(<String, dynamic>{'path': tmp.path, ...action}, context);
      expect(result.success, isTrue);
      return (result.data! as Map)['files'] as List<dynamic>;
    }

    test('a missing path is refused by name', () async {
      expect((await executor.listFilesBuiltIn(<String, dynamic>{}, context)).error,
          contains('Path parameter is required'));
    });

    test('each sort order is applied', () async {
      expect(
          (await list(<String, dynamic>{'sortBy': 'name'}))
              .map((f) => (f as Map)['name']),
          containsAllInOrder(<String>['a.txt', 'b.txt']));

      final bySize = await list(<String, dynamic>{'sortBy': 'size'});
      expect((bySize.first as Map)['size'],
          lessThanOrEqualTo((bySize.last as Map)['size'] as int));

      await list(<String, dynamic>{'sortBy': 'modified'});
      await list(<String, dynamic>{'sortBy': 'type'});
      await list(<String, dynamic>{'sortBy': 'nonsense'});
    });

    test('a limit truncates the listing', () async {
      expect(await list(<String, dynamic>{'limit': 1}), hasLength(1));
    });

    test('a directory that is not there is reported, not thrown', () async {
      final result = await executor
          .listFilesBuiltIn(<String, dynamic>{'path': '${tmp.path}/nope'}, context);

      expect(result.success, isFalse);
    });
  });
}

/// The executors take a `RenderContext` and none of these paths read it, so the
/// cheapest real one will do.
RenderContext _nullContext() {
  final stateManager = StateManager();
  final engine = BindingEngine();
  final actionHandler = ActionHandler();
  return RenderContext(
    renderer: Renderer(
      widgetRegistry: WidgetRegistry(),
      bindingEngine: engine,
      actionHandler: actionHandler,
      stateManager: stateManager,
    ),
    stateManager: stateManager,
    actionHandler: actionHandler,
    themeManager: ThemeManager(),
    bindingEngine: engine,
    buildContext: null,
  );
}
