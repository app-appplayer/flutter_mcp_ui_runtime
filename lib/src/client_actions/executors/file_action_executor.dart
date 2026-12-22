/// File action executor for MCP UI DSL v1.1
///
/// Handles file selection, reading, and writing operations.
library file_action_executor;

import 'dart:convert';
import '../../platform/host_platform.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import '../../permissions/permission_checker.dart';

import '../../actions/action_result.dart';
import '../../renderer/render_context.dart';

/// Executes file-related client actions
class FileActionExecutor {
  /// Default limit on the bytes one `client.readFile` returns.
  static const int defaultMaxReadBytes = 16 * 1024 * 1024;

  /// The most bytes one `client.readFile` returns. A larger read fails with
  /// `TOO_LARGE` carrying this limit, so a document reads in parts.
  final int maxReadBytes;

  FileActionExecutor({this.maxReadBytes = defaultMaxReadBytes});

  /// Select files using a file picker dialog
  Future<ActionResult> selectFile(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    try {
      // Extract parameters
      final multiple = action['multiple'] as bool? ?? false;
      final dialogTitle = action['title'] as String?;

      // Support both flat allowedExtensions list and spec filter objects
      // Spec format: [{"name": "Images", "extensions": ["png", "jpg"]}]
      // Flat format: ["png", "jpg"]
      List<String>? allowedExtensions;
      final filters = action['filters'] as List<dynamic>?;
      if (filters != null && filters.isNotEmpty) {
        allowedExtensions = filters
            .whereType<Map<String, dynamic>>()
            .expand((f) => (f['extensions'] as List<dynamic>? ?? []))
            .cast<String>()
            .map((e) => e.replaceAll('.', ''))
            .toList();
      } else {
        allowedExtensions = (action['allowedExtensions'] as List<dynamic>?)
            ?.cast<String>()
            .map((e) => e.replaceAll('.', ''))
            .toList();
      }

      // Determine file type
      FileType fileType = FileType.any;
      if (allowedExtensions != null && allowedExtensions.isNotEmpty) {
        fileType = FileType.custom;
      }

      // Show file picker
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: multiple,
        type: fileType,
        allowedExtensions:
            fileType == FileType.custom ? allowedExtensions : null,
        dialogTitle: dialogTitle,
      );

      if (result == null || result.files.isEmpty) {
        return ActionResult.success(data: null);
      }

      if (multiple) {
        final files = result.files
            .map((file) => {
                  'name': file.name,
                  'path': file.path,
                  'size': file.size,
                  'extension': file.extension,
                })
            .toList();
        return ActionResult.success(data: files);
      } else {
        final file = result.files.first;
        return ActionResult.success(data: {
          'name': file.name,
          'path': file.path,
          'size': file.size,
          'extension': file.extension,
        });
      }
    } catch (e) {
      return ActionResult.error('Failed to select file: $e');
    }
  }

  /// Read file content
  Future<ActionResult> readFile(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    // Web platform doesn't support direct file reading
    if (HostPlatform.isWeb) {
      return ActionResult.error('File reading not supported on web platform',
          errorCode: 'UNSUPPORTED');
    }

    try {
      final path = action['path'] as String?;
      if (path == null) {
        return ActionResult.error('Path parameter is required');
      }

      final encoding = action['encoding'] as String? ?? 'utf-8';
      final asBase64 = encoding.toLowerCase() == 'base64';
      final asBinary = action['binary'] as bool? ?? false;
      final codec = _textEncoding(encoding);
      if (!asBase64 && !asBinary && codec == null) {
        return _unknownEncoding(encoding);
      }

      final file = File(path);

      if (!await file.exists()) {
        return ActionResult.error('File not found: $path',
            errorCode: 'NOT_FOUND');
      }

      final stat = await file.stat();
      final size = stat.size;
      final mimeType = _getMimeType(path);
      final lastModified = stat.modified.toIso8601String();

      // `offset` and `length` select a byte range for every encoding; `size`
      // is the whole file in bytes (spec 04 §4.12.2).
      final offset = _intParam(action['offset']) ?? 0;
      final requested = _intParam(action['length']);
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

      if (asBase64 || asBinary) {
        final bytes = await _readRange(file, offset, length);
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
      } else {
        // UTF-8 spends up to four bytes on a character, so a byte range is
        // set on whole characters; the single-byte encodings need nothing.
        final read = codec == utf8
            ? await _readUtf8Range(file, offset, length, size)
            : (
                offset: offset,
                bytes: await _readRange(file, offset, length),
              );
        final content = codec!.decode(read.bytes);
        return ActionResult.success(data: {
          'path': path,
          'content': content,
          'encoding': encoding,
          'offset': read.offset,
          'length': read.bytes.length,
          'size': size,
          'binary': false,
          'mimeType': mimeType,
          'lastModified': lastModified,
        });
      }
    } catch (e) {
      return ActionResult.error('Failed to read file: $e');
    }
  }

  /// Write content to a file
  Future<ActionResult> writeFile(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    // Web platform doesn't support direct file writing
    if (HostPlatform.isWeb) {
      return ActionResult.error('File writing not supported on web platform',
          errorCode: 'UNSUPPORTED');
    }

    try {
      final path = action['path'] as String?;
      if (path == null) {
        return ActionResult.error('Path parameter is required');
      }

      final content = action['content'];
      if (content == null) {
        return ActionResult.error('Content parameter is required');
      }

      final encoding = action['encoding'] as String? ?? 'utf-8';
      final append = action['append'] as bool? ?? false;
      final createDirectory = action['createDirectory'] as bool? ?? true;
      final toWrite = _bytesToWrite(content, encoding);
      if (toWrite.error != null) return toWrite.error!;

      final file = File(path);
      final existedBefore = await file.exists();

      // Create parent directory if needed
      if (createDirectory) {
        final parent = file.parent;
        if (!await parent.exists()) {
          await parent.create(recursive: true);
        }
      }

      await file.writeAsBytes(
        toWrite.bytes!,
        mode: append ? FileMode.append : FileMode.write,
      );

      final stat = await file.stat();
      return ActionResult.success(data: {
        'path': path,
        'size': stat.size,
        'modified': stat.modified.toIso8601String(),
        'created': !existedBefore,
        'overwritten': existedBefore,
      });
    } catch (e) {
      return ActionResult.error('Failed to write file: $e');
    }
  }

  /// Save file with Save-As dialog
  Future<ActionResult> saveFile(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    try {
      final content = action['content'];
      if (content == null) {
        return ActionResult.error('Content parameter is required');
      }

      // Settled before the dialog opens: a save that cannot be written is
      // refused without asking the user where to put it.
      final toWrite =
          _bytesToWrite(content, action['encoding'] as String? ?? 'utf-8');
      if (toWrite.error != null) return toWrite.error!;

      final fileName = action['fileName'] as String?;
      final allowedExtensions = (action['allowedExtensions'] as List<dynamic>?)
          ?.cast<String>()
          .map((e) => e.replaceAll('.', ''))
          .toList();
      final dialogTitle = action['title'] as String?;

      FileType fileType = FileType.any;
      if (allowedExtensions != null && allowedExtensions.isNotEmpty) {
        fileType = FileType.custom;
      }

      final result = await FilePicker.platform.saveFile(
        dialogTitle: dialogTitle ?? 'Save File',
        fileName: fileName,
        type: fileType,
        allowedExtensions:
            fileType == FileType.custom ? allowedExtensions : null,
      );

      if (result == null) {
        return ActionResult.success(data: null);
      }

      if (!HostPlatform.isWeb) {
        final file = File(result);
        final parent = file.parent;
        if (!await parent.exists()) {
          await parent.create(recursive: true);
        }

        await file.writeAsBytes(toWrite.bytes!);

        final stat = await file.stat();
        return ActionResult.success(data: {
          'path': result,
          'size': stat.size,
          'modified': stat.modified.toIso8601String(),
        });
      }

      return ActionResult.success(data: {
        'path': result,
      });
    } catch (e) {
      return ActionResult.error('Failed to save file: $e');
    }
  }

  /// List files in a directory. With [extensions] — the ones a `file.read`
  /// declaration names — only the files the document may read are listed;
  /// directories are always listed.
  Future<ActionResult> listFiles(
    Map<String, dynamic> action,
    RenderContext context, {
    List<String>? extensions,
  }) async {
    if (HostPlatform.isWeb) {
      return ActionResult.error('File listing not supported on web platform',
          errorCode: 'UNSUPPORTED');
    }

    try {
      final path = action['path'] as String?;
      if (path == null) {
        return ActionResult.error('Path parameter is required');
      }

      final pattern = action['pattern'] as String?;
      final recursive = action['recursive'] as bool? ?? false;
      final sortBy = action['sortBy'] as String?;
      final limit = action['limit'] as int?;
      final includeHidden = action['includeHidden'] as bool? ?? false;

      final directory = Directory(path);
      if (!await directory.exists()) {
        return ActionResult.error('Directory not found: $path');
      }

      final entities =
          await directory.list(recursive: recursive).where((entity) {
        final name = entity.path.split(Platform.pathSeparator).last;
        // Filter hidden files unless includeHidden is true
        if (!includeHidden && name.startsWith('.')) return false;
        if (pattern == null) return true;
        return RegExp(pattern).hasMatch(name);
      }).toList();

      var files = <Map<String, dynamic>>[];
      final declared =
          extensions == null || extensions.isEmpty ? null : extensions;
      for (final entity in entities) {
        final stat = await entity.stat();
        if (declared != null &&
            stat.type != FileSystemEntityType.directory &&
            !PermissionChecker.extensionListed(
                p.extension(entity.path), declared)) {
          continue;
        }
        files.add({
          'path': entity.path,
          'name': entity.path.split(Platform.pathSeparator).last,
          'type': stat.type == FileSystemEntityType.directory
              ? 'directory'
              : 'file',
          'size': stat.size,
          'modified': stat.modified.toIso8601String(),
        });
      }

      // Sort results based on sortBy parameter
      if (sortBy != null) {
        files.sort((a, b) {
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

      // Apply limit if provided
      if (limit != null && limit > 0 && files.length > limit) {
        files = files.take(limit).toList();
      }

      return ActionResult.success(data: {
        'path': path,
        'files': files,
        'count': files.length,
      });
    } catch (e) {
      return ActionResult.error('Failed to list files: $e');
    }
  }

  /// Reads `length` bytes from `offset` without loading the rest of the file.
  Future<List<int>> _readRange(File file, int offset, int length) async {
    if (length == 0) return const <int>[];
    final raf = await file.open();
    try {
      await raf.setPosition(offset);
      return await raf.read(length);
    } finally {
      await raf.close();
    }
  }

  /// Reads the UTF-8 characters inside `length` bytes from `offset`.
  ///
  /// A start inside a character moves past it, and an end inside one moves
  /// back before it, so the content decodes whole and the next part starts
  /// where this one ends. A range too short for even one character is
  /// widened to the character it starts on, so reading in parts always
  /// moves forward.
  Future<({int offset, List<int> bytes})> _readUtf8Range(
    File file,
    int offset,
    int length,
    int size,
  ) async {
    // Up to three bytes past the range: enough to finish a character that
    // starts inside it.
    final windowLength = (length + 3).clamp(0, size - offset);
    final window = await _readRange(file, offset, windowLength);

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

  /// An integer parameter as a document may write it: a number or a
  /// numeric string. Anything else reads as absent.
  int? _intParam(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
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
  /// decoded (`encoding: base64`), or text under its encoding. Content that
  /// its encoding cannot carry fails with `INVALID_CONTENT`.
  static ({List<int>? bytes, ActionResult? error}) _bytesToWrite(
      dynamic content, String encoding) {
    if (content is List<int>) return (bytes: content, error: null);
    final text = content.toString();
    try {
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
