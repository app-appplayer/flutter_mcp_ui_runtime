/// File actions: parameters, encodings, ranges and result shapes.
///
/// The bytes, the choosers and the directory listing are the host's
/// ([FilePort]); nothing here touches the file system.
library file_action_executor;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule, PathPattern, PermissionChecker;
import 'package:path/path.dart' as p;

import '../../actions/action_result.dart';
import '../../host/host_parts.dart';
import '../host_action.dart';
import '../param_reader.dart';

/// Executes file-related client actions through the host's [FilePort].
class FileActionExecutor {
  /// Default limit on the bytes one `client.readFile` returns.
  static const int defaultMaxReadBytes = 16 * 1024 * 1024;

  /// The most bytes one `client.readFile` returns. A larger read fails with
  /// `TOO_LARGE` carrying this limit, so a document reads in parts.
  final int maxReadBytes;

  FileActionExecutor({this.maxReadBytes = defaultMaxReadBytes});

  /// The extensions a document's `filters` or `allowedExtensions` name; null
  /// where they leave none out. `*` names every file (04 §4.12.1), and one
  /// filter that does so offers every file beside the others.
  static List<String>? _extensions(Map<String, dynamic> action) {
    // Spec format: [{"name": "Images", "extensions": ["png", "jpg"]}]
    // Flat format: ["png", "jpg"]
    final filters = action['filters'];
    final raw = filters is List && filters.isNotEmpty
        ? [
            for (final filter in filters.whereType<Map>())
              if (filter['extensions'] case final List<dynamic> extensions)
                ...extensions,
          ]
        : action['allowedExtensions'] as List<dynamic>?;
    final list = [
      for (final extension in raw ?? const <dynamic>[])
        extension.toString().replaceFirst(RegExp(r'^\*?\.'), ''),
    ];
    return list.isEmpty || list.contains('*') ? null : list;
  }

  /// What a chooser the person closed answers. That is `CANCELED` (08
  /// §8.2.5); a document that declares a version before 1.5 receives a
  /// success with no data.
  static ActionResult _nothingChosen(HostAction host) {
    if (host.holds(DslRule.chooserCanceled)) {
      throw const HostError(HostErrorCodes.cancelled, 'Nothing was chosen');
    }
    return ActionResult.success(data: null);
  }

  static Map<String, dynamic> _picked(PickedFile file) => {
        'name': file.name,
        'path': file.path,
        'size': file.size,
        'extension': file.name.contains('.') ? file.name.split('.').last : null,
      };

  /// Lets the person choose files.
  Future<ActionResult> selectFile(
    Map<String, dynamic> action,
    FilePort? files,
    HostAction host,
  ) =>
      host.through(files, 'Failed to select file', (files, request) async {
        final multiple = action['multiple'] as bool? ?? false;
        final picked = await files.pick(
          request,
          FilePickOptions(
            multiple: multiple,
            extensions: _extensions(action),
            title: action['title'] as String?,
            defaultPath: action['defaultPath'] as String?,
          ),
        );
        if (picked.isEmpty) return _nothingChosen(host);
        return ActionResult.success(
          data: multiple ? picked.map(_picked).toList() : _picked(picked.first),
        );
      });

  /// Read file content
  Future<ActionResult> readFile(
    Map<String, dynamic> action,
    FilePort? files,
    HostAction host,
  ) =>
      host.through(files, 'Failed to read file', (files, request) async {
        final path = action['path'] as String?;
        if (path == null) {
          return host.invalid('Path parameter is required');
        }

        final encoding = action['encoding'] as String? ?? 'utf-8';
        final asBase64 = encoding.toLowerCase() == 'base64';
        final asBinary = action['binary'] as bool? ?? false;
        final codec = _textEncoding(encoding);
        if (!asBase64 && !asBinary && codec == null) {
          return _unknownEncoding(encoding);
        }

        final stat = await files.stat(request);
        if (!stat.exists) {
          return ActionResult.error('File not found: $path',
              errorCode: 'NOT_FOUND');
        }
        final size = stat.size ?? 0;
        final mimeType = _getMimeType(path);
        final lastModified = stat.modified?.toIso8601String();

        // `offset` and `length` select a byte range for every encoding; `size`
        // is the whole file in bytes (spec 04 §4.12.2).
        final offset = ParamReader.integer(action['offset']) ?? 0;
        final requested = ParamReader.integer(action['length']);
        if (offset < 0 || (requested != null && requested < 0)) {
          return ActionResult.error('offset and length must not be negative',
              errorCode: 'INVALID_RANGE');
        }
        if (offset > size) {
          return ActionResult.error(
              'offset $offset is past the end of a $size-byte file',
              errorCode: 'INVALID_RANGE',
              errorDetails: {'offset': offset, 'size': size});
        }
        final available = size - offset;
        final length =
            requested == null || requested > available ? available : requested;
        if (length > maxReadBytes) {
          return ActionResult.error(
              'Reading $length bytes exceeds the limit of $maxReadBytes; '
              'read in parts with offset and length',
              errorCode: 'TOO_LARGE',
              errorDetails: {'limit': maxReadBytes});
        }

        Future<List<int>> range(int offset, int length) async => length == 0
            ? const <int>[]
            : await files.read(request, offset: offset, length: length);

        if (asBase64 || asBinary) {
          final bytes = await range(offset, length);
          if (asBase64) {
            return ActionResult.success(data: {
              'path': path,
              'content': base64Encode(bytes),
              'encoding': 'base64',
              'offset': offset,
              'length': bytes.length,
              'size': size,
              'mimeType': mimeType,
              'lastModified': lastModified,
            });
          }
          // `binary: true` hands back the raw bytes; kept for existing
          // callers, the documented form is `encoding: base64`.
          return ActionResult.success(data: {
            'path': path,
            'content': bytes,
            'offset': offset,
            'length': bytes.length,
            'size': size,
            'binary': true,
            'mimeType': mimeType,
            'lastModified': lastModified,
          });
        }
        // UTF-8 spends up to four bytes on a character, so a byte range is
        // set on whole characters; the single-byte encodings need nothing.
        final read = codec == utf8
            ? await _readUtf8Range(range, offset, length, size)
            : (offset: offset, bytes: await range(offset, length));
        return ActionResult.success(data: {
          'path': path,
          'content': codec!.decode(read.bytes),
          'encoding': encoding,
          'offset': read.offset,
          'length': read.bytes.length,
          'size': size,
          'binary': false,
          'mimeType': mimeType,
          'lastModified': lastModified,
        });
      });

  /// Write content to a file
  Future<ActionResult> writeFile(
    Map<String, dynamic> action,
    FilePort? files,
    HostAction host,
  ) =>
      host.through(files, 'Failed to write file', (files, request) async {
        final path = action['path'] as String?;
        if (path == null) {
          return host.invalid('Path parameter is required');
        }
        final content = action['content'];
        if (content == null) {
          return host.invalid('Content parameter is required');
        }
        final toWrite =
            _bytesToWrite(content, action['encoding'] as String? ?? 'utf-8');
        if (toWrite.error != null) return toWrite.error!;

        final before = await files.stat(request);
        await files.write(
          request,
          Uint8List.fromList(toWrite.bytes!),
          append: action['append'] as bool? ?? false,
          createDirectory: action['createDirectory'] as bool? ?? true,
        );
        final after = await files.stat(request);
        return ActionResult.success(data: {
          'path': path,
          'size': after.size,
          'modified': after.modified?.toIso8601String(),
          'created': !before.exists,
          'overwritten': before.exists,
        });
      });

  /// Lets the person choose where to save, then writes there.
  Future<ActionResult> saveFile(
    Map<String, dynamic> action,
    FilePort? files,
    HostAction host,
  ) =>
      host.through(files, 'Failed to save file', (files, request) async {
        final content = action['content'];
        if (content == null) {
          return host.invalid('Content parameter is required');
        }
        // Settled before the person is asked: a save that cannot be written
        // is refused without asking where to put it.
        final toWrite =
            _bytesToWrite(content, action['encoding'] as String? ?? 'utf-8');
        if (toWrite.error != null) return toWrite.error!;

        final bytes = Uint8List.fromList(toWrite.bytes!);
        final chosen = await files.pickSaveLocation(
          request,
          bytes,
          suggestedName: action['fileName'] as String?,
          extensions: _extensions(action),
          title: action['title'] as String?,
        );
        if (chosen == null) return _nothingChosen(host);
        if (chosen.isWritten) {
          return ActionResult.success(data: {
            'path': chosen.path,
            if (chosen.name != null) 'name': chosen.name,
            'size': bytes.length,
            'modified': null,
          });
        }

        final path = chosen.path!;
        final at = request.copyWith(
          target: HostTarget(path: path, contentBytes: bytes.length),
        );
        await files.write(at, bytes, createDirectory: true);
        final stat = await files.stat(at);
        return ActionResult.success(data: {
          'path': path,
          'size': stat.size,
          'modified': stat.modified?.toIso8601String(),
        });
      });

  /// What `pattern` keeps of a listing (04 §4.12.4): a glob over the name,
  /// or over the path below [directory] where the pattern names directories.
  /// A document that declares a version before 1.5 may hold a regular
  /// expression, and one that reads as such is one there.
  static bool Function(FileEntry entry) _listed(
      String pattern, String directory, HostAction host) {
    if (!host.holds(DslRule.listPatternIsGlob)) {
      try {
        final expression = RegExp(pattern);
        return (entry) => expression.hasMatch(entry.name);
      } on FormatException {
        // A glob, as every version writes it.
      }
    }
    final glob = PathPattern(p.normalize(pattern));
    if (!pattern.contains('/')) return (entry) => glob.matches(entry.name);
    return (entry) => glob.matches(p.relative(entry.path, from: directory));
  }

  /// List files in a directory.
  Future<ActionResult> listFiles(
    Map<String, dynamic> action,
    FilePort? files,
    HostAction host,
  ) =>
      host.through(files, 'Failed to list files', (files, request) async {
        final path = action['path'] as String?;
        if (path == null) {
          return host.invalid('Path parameter is required');
        }

        final pattern = action['pattern'] as String?;
        final matches = pattern == null
            ? null
            : _listed(pattern, path, host);
        final sortBy = action['sortBy'] as String?;
        final limit = ParamReader.integer(action['limit']);
        final includeHidden = action['includeHidden'] as bool? ?? false;

        final entries = await files.list(request,
            recursive: action['recursive'] as bool? ?? false);

        var listed = <Map<String, dynamic>>[
          for (final entry in entries)
            if ((includeHidden || !entry.name.startsWith('.')) &&
                (matches == null || matches(entry)))
              {
                'path': entry.path,
                'name': entry.name,
                'type': entry.isDirectory ? 'directory' : 'file',
                'size': entry.size ?? 0,
                'modified': entry.modified?.toIso8601String() ?? '',
              },
        ];

        if (sortBy != null) {
          listed.sort((a, b) {
            switch (sortBy) {
              case 'name':
                return (a['name'] as String).compareTo(b['name'] as String);
              case 'size':
                return (a['size'] as int).compareTo(b['size'] as int);
              case 'modified':
                return (a['modified'] as String)
                    .compareTo(b['modified'] as String);
              case 'type':
                return (a['type'] as String).compareTo(b['type'] as String);
              default:
                return 0;
            }
          });
        }

        if (limit != null && limit > 0 && listed.length > limit) {
          listed = listed.take(limit).toList();
        }

        return ActionResult.success(data: {
          'path': path,
          'files': listed,
          'count': listed.length,
        });
      });

  /// Reads the UTF-8 characters inside `length` bytes from `offset`.
  ///
  /// A start inside a character moves past it, and an end inside one moves
  /// back before it, so the content decodes whole and the next part starts
  /// where this one ends. A range too short for even one character is
  /// widened to the character it starts on, so reading in parts always
  /// moves forward.
  Future<({int offset, List<int> bytes})> _readUtf8Range(
    Future<List<int>> Function(int offset, int length) range,
    int offset,
    int length,
    int size,
  ) async {
    // Up to six bytes past the range. A range may open on the last three
    // bytes of a character, and the one after it — the character the range is
    // widened to when it holds none — takes up to four.
    final windowLength = (length + 6).clamp(0, size - offset);
    final window = await range(offset, windowLength);

    var start = 0;
    while (start < 3 && start < window.length && _isUtf8Tail(window[start])) {
      start++;
    }

    var end = length < start ? start : length;
    if (offset + end < size) {
      while (end > start && _isUtf8Tail(window[end])) {
        end--;
      }
      if (end == start && length > 0 && start < window.length) {
        end = (start + _utf8CharLength(window[start])).clamp(
          start,
          window.length,
        );
      }
    }
    return (offset: offset + start, bytes: window.sublist(start, end));
  }

  /// A UTF-8 continuation byte (`10xxxxxx`), never the first of a character.
  bool _isUtf8Tail(int byte) => byte & 0xC0 == 0x80;

  /// The bytes of the UTF-8 character whose first byte is [lead].
  int _utf8CharLength(int lead) {
    if (lead & 0x80 == 0) return 1;
    if (lead & 0xE0 == 0xC0) return 2;
    if (lead & 0xF0 == 0xE0) return 3;
    if (lead & 0xF8 == 0xF0) return 4;
    return 1;
  }

  /// Get MIME type from file extension
  String _getMimeType(String path) {
    final ext = path.split('.').last.toLowerCase();
    const mimeTypes = {
      'txt': 'text/plain',
      'html': 'text/html',
      'htm': 'text/html',
      'css': 'text/css',
      'js': 'application/javascript',
      'json': 'application/json',
      'xml': 'application/xml',
      'pdf': 'application/pdf',
      'zip': 'application/zip',
      'png': 'image/png',
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'gif': 'image/gif',
      'svg': 'image/svg+xml',
      'mp3': 'audio/mpeg',
      'mp4': 'video/mp4',
      'csv': 'text/csv',
      'dart': 'text/x-dart',
      'yaml': 'text/yaml',
      'yml': 'text/yaml',
      'md': 'text/markdown',
    };
    return mimeTypes[ext] ?? 'application/octet-stream';
  }

  /// The text encoding [name] names, or null when it names none this host
  /// reads and writes.
  static Encoding? _textEncoding(String name) {
    switch (name.toLowerCase()) {
      case 'utf-8':
      case 'utf8':
        return utf8;
      case 'latin1':
      case 'iso-8859-1':
        return latin1;
      case 'ascii':
      case 'us-ascii':
        return ascii;
      default:
        return null;
    }
  }

  /// An encoding name is never guessed at: text read or written under the
  /// wrong encoding is silently different text.
  static ActionResult _unknownEncoding(String name) => ActionResult.error(
        'Unsupported encoding: $name',
        errorCode: 'UNSUPPORTED',
        errorDetails: {'encoding': name},
      );

  /// The bytes a write puts in the file: the content as bytes, base64 text
  /// decoded (`encoding: base64`), or text under its encoding, where an
  /// object or an array is its JSON. Content that
  /// its encoding cannot carry fails with `INVALID_CONTENT`.
  static ({List<int>? bytes, ActionResult? error}) _bytesToWrite(
      dynamic content, String encoding) {
    if (content is List<int>) return (bytes: content, error: null);
    final text = PermissionChecker.textOfContent(content);
    try {
      if (text == null) {
        throw const FormatException('The content has no JSON form');
      }
      if (encoding.toLowerCase() == 'base64') {
        return (bytes: base64.decode(base64.normalize(text)), error: null);
      }
      final codec = _textEncoding(encoding);
      if (codec == null) {
        return (bytes: null, error: _unknownEncoding(encoding));
      }
      return (bytes: codec.encode(text), error: null);
    } on Object catch (e) {
      if (e is! FormatException && e is! ArgumentError) rethrow;
      return (
        bytes: null,
        error: ActionResult.error(
          'Content is not valid $encoding',
          errorCode: 'INVALID_CONTENT',
          errorDetails: {'encoding': encoding},
        ),
      );
    }
  }
}
