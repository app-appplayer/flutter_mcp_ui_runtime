/// Stock implementations of the host parts that perform an operation.
///
/// Performance only: no limit, no window and no words. A host uses them as
/// they are, or wraps them with its own policy.
library built_in_operations;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:file_picker/file_picker.dart' as picker;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watcher/watcher.dart';

import 'socket_link.dart';
import 'package:flutter_mcp_ui_runtime/src/platform/host_platform.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_parts.dart';

/// What a browser cannot do, named for the action that asked.
HostError _notInBrowser(HostRequest request) =>
    HostError.unsupported(switch (request.action) {
      'client.writeFile' ||
      'client.saveFile' =>
        'File writing not supported on web platform',
      'client.listFiles' => 'File listing not supported on web platform',
      'client.exec' => 'Shell execution not supported on web platform',
      'client.watchFile' => 'File watching not supported on web',
      'client.watchDirectory' => 'Directory watching not supported on web',
      _ => 'File reading not supported on web platform',
    });

String _pathOf(HostRequest request) {
  final path = request.target.path;
  if (path == null || path.isEmpty) {
    throw const HostError(
        HostErrorCodes.invalidParams, 'Path parameter is required');
  }
  return path;
}

/// Files through `dart:io`, the platform's choosers and `package:watcher`.
class BuiltInFilePort implements FilePort {
  const BuiltInFilePort();

  /// Replaceable in tests: the watcher for a file and for a directory.
  static Watcher Function(String path) fileWatcherFactory = FileWatcher.new;
  static Watcher Function(String path) directoryWatcherFactory =
      DirectoryWatcher.new;

  /// The system's directory for temporary files; null in a browser.
  static String? get tempDirectory =>
      HostPlatform.isWeb ? null : Directory.systemTemp.path;

  @override
  Future<FileStat> stat(HostRequest request) async {
    if (HostPlatform.isWeb) throw _notInBrowser(request);
    return _statOf(_pathOf(request));
  }

  @override
  Future<Uint8List> read(HostRequest request,
      {int offset = 0, int? length}) async {
    if (HostPlatform.isWeb) throw _notInBrowser(request);
    final file = File(_pathOf(request));
    if (offset == 0 && length == null) return file.readAsBytes();
    final handle = await file.open();
    try {
      await handle.setPosition(offset);
      return await handle.read(length ?? (await handle.length()) - offset);
    } finally {
      await handle.close();
    }
  }

  @override
  Future<void> write(HostRequest request, Uint8List bytes,
      {bool append = false, bool createDirectory = true}) async {
    if (HostPlatform.isWeb) throw _notInBrowser(request);
    final file = File(_pathOf(request));
    if (createDirectory && !await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.writeAsBytes(bytes,
        mode: append ? FileMode.append : FileMode.write);
  }

  @override
  Future<List<FileEntry>> list(HostRequest request,
      {bool recursive = false}) async {
    if (HostPlatform.isWeb) throw _notInBrowser(request);
    final path = _pathOf(request);
    final directory = Directory(path);
    if (!await directory.exists()) {
      throw HostError(HostErrorCodes.notFound, 'Directory not found: $path');
    }
    final entries = <FileEntry>[];
    await for (final entity in directory.list(recursive: recursive)) {
      final stat = await entity.stat();
      entries.add(FileEntry(
        name: entity.path.split(Platform.pathSeparator).last,
        path: entity.path,
        isDirectory: stat.type == FileSystemEntityType.directory,
        size: stat.size,
        modified: stat.modified,
      ));
    }
    return entries;
  }

  @override
  Future<List<PickedFile>> pick(
      HostRequest request, FilePickOptions options) async {
    if (options.directory) {
      final path = await picker.FilePicker.platform
          .getDirectoryPath(dialogTitle: options.title);
      return path == null
          ? const []
          : [
              PickedFile(
                  name: path.split(HostPlatform.pathSeparator).last, path: path)
            ];
    }
    final extensions = options.extensions;
    final custom = extensions != null && extensions.isNotEmpty;
    final result = await picker.FilePicker.platform.pickFiles(
      allowMultiple: options.multiple,
      type: custom ? picker.FileType.custom : picker.FileType.any,
      allowedExtensions: custom ? extensions : null,
      dialogTitle: options.title,
      withData: options.withBytes,
    );
    if (result == null) return const [];
    return [
      for (final file in result.files)
        PickedFile(
          name: file.name,
          // A browser hands out no path, and asking for one throws there.
          path: HostPlatform.isWeb ? null : file.path,
          size: file.size,
          bytes: file.bytes,
        ),
    ];
  }

  @override
  Future<SaveLocation?> pickSaveLocation(HostRequest request, Uint8List bytes,
      {String? suggestedName, List<String>? extensions, String? title}) async {
    final custom = extensions != null && extensions.isNotEmpty;
    final path = await picker.FilePicker.platform.saveFile(
      dialogTitle: title,
      fileName: suggestedName,
      type: custom ? picker.FileType.custom : picker.FileType.any,
      allowedExtensions: custom ? extensions : null,
    );
    return path == null ? null : SaveLocation(path);
  }

  @override
  Future<HostStream<FileChange>> watch(HostRequest request,
      {bool recursive = false}) async {
    if (HostPlatform.isWeb) throw _notInBrowser(request);
    final path = _pathOf(request);
    final directory = request.action == 'client.watchDirectory';
    final exists =
        directory ? Directory(path).existsSync() : File(path).existsSync();
    if (!exists) {
      throw HostError(HostErrorCodes.notFound,
          '${directory ? 'Directory' : 'File'} not found: $path');
    }
    final watcher =
        directory ? directoryWatcherFactory(path) : fileWatcherFactory(path);
    final controller = StreamController<FileChange>();
    final subscription = watcher.events.listen(
      (event) => controller.add(FileChange(
        type: switch (event.type) {
          ChangeType.ADD => 'create',
          ChangeType.REMOVE => 'delete',
          _ => 'modify',
        },
        path: event.path,
      )),
      onError: controller.addError,
    );
    return HostStream<FileChange>(controller.stream, () async {
      await subscription.cancel();
      await controller.close();
    }, ready: watcher.ready);
  }
}

Future<FileStat> _statOf(String path) async {
  final type = await FileSystemEntity.type(path);
  if (type == FileSystemEntityType.notFound) {
    return const FileStat(exists: false);
  }
  final stat = await File(path).stat();
  return FileStat(
    exists: true,
    isDirectory: type == FileSystemEntityType.directory,
    size: stat.size,
    modified: stat.modified,
    resolvedPath: type == FileSystemEntityType.directory
        ? await Directory(path).resolveSymbolicLinks()
        : await File(path).resolveSymbolicLinks(),
  );
}

/// HTTP through `package:http`.
class BuiltInHttpPort implements HttpPort {
  const BuiltInHttpPort();

  @override
  Future<HttpAnswer> send(HostRequest request, HttpExchange exchange) async {
    final uri = request.target.uri;
    if (uri == null) {
      throw const HostError(
          HostErrorCodes.invalidParams, 'URL parameter is required');
    }
    final client = http.Client();
    try {
      final outgoing = http.Request(exchange.method, uri)
        ..followRedirects = exchange.followRedirects
        ..headers.addAll(exchange.headers);
      final body = exchange.body;
      if (body != null) outgoing.bodyBytes = body;
      final sent = client.send(outgoing);
      final timeout = exchange.timeout;
      final streamed =
          timeout == null ? await sent : await sent.timeout(timeout);
      final response = await http.Response.fromStream(streamed);
      return HttpAnswer(
        status: response.statusCode,
        statusText: response.reasonPhrase,
        headers: response.headers,
        body: response.bodyBytes,
        finalUri: switch (streamed) {
          http.BaseResponseWithUrl(:final url) => url,
          _ => uri,
        },
      );
    } on TimeoutException {
      throw HostError(
          HostErrorCodes.timeout,
          'HTTP request failed: timed out after '
          '${exchange.timeout?.inMilliseconds}ms');
    } finally {
      client.close();
    }
  }
}

/// WebSocket through `dart:io`, or the browser's own in a browser.
class BuiltInSocketPort implements SocketPort {
  const BuiltInSocketPort();

  @override
  Future<HostSocket> open(HostRequest request,
      {List<String>? protocols, Map<String, String>? headers}) async {
    final uri = request.target.uri;
    if (uri == null) {
      throw const HostError(
          HostErrorCodes.invalidParams, 'URL parameter is required');
    }
    return _LinkSocket(await openSocketLink(uri.toString(),
        protocols: protocols, headers: headers));
  }
}

class _LinkSocket implements HostSocket {
  _LinkSocket(this._link);
  final SocketLink _link;

  @override
  Stream<Object?> get messages => _link.messages;

  @override
  void add(Object? message) {
    if (message != null) _link.add(message);
  }

  @override
  Future<void> close([int? code, String? reason]) => _link.close();

  @override
  int? get closeCode => _link.closeCode;

  @override
  String? get closeReason => _link.closeReason;
}

/// The platform clipboard's text.
class BuiltInClipboardPort implements ClipboardPort {
  const BuiltInClipboardPort();

  @override
  Future<String?> read(HostRequest request) async =>
      (await Clipboard.getData(Clipboard.kTextPlain))?.text;

  @override
  Future<void> write(HostRequest request, String text) =>
      Clipboard.setData(ClipboardData(text: text));
}

/// Device facts through `device_info_plus` and the platform.
class BuiltInDeviceFactsPort implements DeviceFactsPort {
  BuiltInDeviceFactsPort();

  final DeviceInfoPlugin _deviceInfo = DeviceInfoPlugin();

  /// The least time between two readings of a monitor.
  static const Duration minMonitorInterval = Duration(seconds: 1);

  @override
  Future<Map<String, Object?>> info(
      HostRequest request, List<String>? items) async {
    final info = <String, Object?>{
      'platform': HostPlatform.name,
      'isWeb': HostPlatform.isWeb,
    };
    if (!HostPlatform.isWeb) await _addDeviceInfo(info);
    info['locale'] = PlatformDispatcher.instance.locale.toString();
    info['locales'] =
        PlatformDispatcher.instance.locales.map((l) => l.toString()).toList();
    return info;
  }

  @override
  Object? fact(String name, PermissionScope scope) {
    switch (name) {
      case 'platform':
        return HostPlatform.name;
      case 'isWeb':
        return HostPlatform.isWeb;
      case 'osVersion':
        return HostPlatform.osVersion;
      case 'locale':
        return PlatformDispatcher.instance.locale.toString();
      case 'userName':
        return HostPlatform.userName;
      case 'workingDirectory':
        return HostPlatform.workingDirectory;
      case 'tempDirectory':
        return BuiltInFilePort.tempDirectory;
      case 'pathSeparator':
        return HostPlatform.pathSeparator;
      default:
        return name.startsWith('env.')
            ? HostPlatform.env(name.substring(4))
            : null;
    }
  }

  @override
  Listenable? get changes => null;

  @override
  Future<HostStream<Map<String, Object?>>> monitor(
      HostRequest request, List<String> metrics, Duration interval) async {
    final controller = StreamController<Map<String, Object?>>();
    void read() {
      if (controller.isClosed) return;
      try {
        controller.add({
          'timestamp': DateTime.now().toIso8601String(),
          if (metrics.contains('memory'))
            'memory': {
              'rss': HostPlatform.memory.rss,
              'maxRss': HostPlatform.memory.maxRss,
            },
          if (metrics.contains('cpu'))
            'cpu': {'processors': HostPlatform.processorCount},
          if (metrics.contains('platform'))
            'platform': {
              'os': HostPlatform.name,
              'version': HostPlatform.osVersion,
              'numberOfProcessors': HostPlatform.processorCount,
            },
        });
      } catch (error) {
        controller.addError(error);
      }
    }

    final every = interval < minMonitorInterval ? minMonitorInterval : interval;
    final timer = Timer.periodic(every, (_) => read());
    // The first reading goes out on the next turn, once the caller listens.
    final first = Timer(Duration.zero, read);
    return HostStream<Map<String, Object?>>(controller.stream, () async {
      first.cancel();
      timer.cancel();
      await controller.close();
    });
  }

  Future<void> _addDeviceInfo(Map<String, Object?> info) async {
    try {
      switch (HostPlatform.name) {
        case 'android':
          final android = await _deviceInfo.androidInfo;
          info['device'] = android.device;
          info['model'] = android.model;
          info['manufacturer'] = android.manufacturer;
          info['osVersion'] = 'Android ${android.version.release}';
          info['sdkInt'] = android.version.sdkInt;
        case 'ios':
          final ios = await _deviceInfo.iosInfo;
          info['device'] = ios.name;
          info['model'] = ios.model;
          info['osVersion'] = 'iOS ${ios.systemVersion}';
          info['isPhysicalDevice'] = ios.isPhysicalDevice;
        case 'macos':
          final macos = await _deviceInfo.macOsInfo;
          info['device'] = macos.computerName;
          info['model'] = macos.model;
          info['osVersion'] = 'macOS ${macos.osRelease}';
          info['arch'] = macos.arch;
        case 'windows':
          final windows = await _deviceInfo.windowsInfo;
          info['device'] = windows.computerName;
          info['osVersion'] =
              'Windows ${windows.majorVersion}.${windows.minorVersion}';
        case 'linux':
          final linux = await _deviceInfo.linuxInfo;
          info['device'] = linux.name;
          info['osVersion'] = linux.prettyName;
      }
    } catch (_) {
      // The platform hands out no device facts; the basic ones stand.
    }
  }
}

/// Commands through `dart:io`, never through a shell.
class BuiltInProcessPort implements ProcessPort {
  const BuiltInProcessPort();

  @override
  Future<ProcessAnswer> run(HostRequest request,
      {String? workingDirectory,
      Map<String, String>? environment,
      Duration? timeout}) async {
    if (HostPlatform.isWeb) throw _notInBrowser(request);
    final executable = request.target.command;
    if (executable == null) {
      throw const HostError(
          HostErrorCodes.invalidParams, 'Command parameter is required');
    }
    if (workingDirectory != null &&
        !await Directory(workingDirectory).exists()) {
      throw HostError(HostErrorCodes.notFound,
          'Working directory does not exist: $workingDirectory');
    }
    final process = await Process.start(
      executable,
      request.target.arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      // Never through a shell: the arguments are not re-read as a command.
      runInShell: false,
    );
    // Both streams finish independently of the exit code, so both are
    // awaited: a process can exit while its last chunk is still in the pipe.
    final stdoutDone =
        process.stdout.transform(const SystemEncoding().decoder).join();
    final stderrDone =
        process.stderr.transform(const SystemEncoding().decoder).join();
    var timedOut = false;
    final exited = process.exitCode;
    final exitCode = timeout == null
        ? await exited
        : await exited.timeout(timeout, onTimeout: () {
            timedOut = true;
            process.kill(ProcessSignal.sigterm);
            return -1;
          });
    if (timedOut) {
      return const ProcessAnswer(exitCode: -1, timedOut: true);
    }
    return ProcessAnswer(
      exitCode: exitCode,
      stdout: await stdoutDone,
      stderr: await stderrDone,
    );
  }
}

/// Values kept in memory for the life of the object. A host that wants them
/// to last supplies its own [StoragePort].
class MemoryStoragePort implements StoragePort {
  MemoryStoragePort();

  final Map<String, Object?> _values = {};

  String _key(HostRequest request) {
    final key = request.target.key;
    if (key == null) {
      throw const HostError('MISSING_PARAM', 'Key parameter is required');
    }
    return key;
  }

  @override
  Future<bool> contains(HostRequest request) async =>
      _values.containsKey(_key(request));

  @override
  Future<Object?> get(HostRequest request) async => _values[_key(request)];

  @override
  Future<void> set(HostRequest request, Object? value) async =>
      _values[_key(request)] = value;

  @override
  Future<void> remove(HostRequest request) async =>
      _values.remove(_key(request));

  /// Every key held.
  List<String> get keys => _values.keys.toList();

  void clear() => _values.clear();
}

/// Storage as the stock runtime keeps it: what a document stores with
/// `client.storage` is held in memory for the session, and what the runtime
/// itself keeps — cached state, `client://cache` entries — is kept in
/// `SharedPreferences` across launches.
class BuiltInStoragePort implements StoragePort {
  BuiltInStoragePort();

  /// The values documents stored with `client.storage`.
  final MemoryStoragePort session = MemoryStoragePort();

  bool _isSession(HostRequest request) =>
      request.action.startsWith('client.storage');

  String _key(HostRequest request) {
    final key = request.target.key;
    if (key == null) {
      throw const HostError('MISSING_PARAM', 'Key parameter is required');
    }
    return key;
  }

  /// Marks a kept value that is not plain text; text is kept as it is.
  static const String _encoded = '\u0001json:';

  @override
  Future<bool> contains(HostRequest request) async {
    if (_isSession(request)) return session.contains(request);
    return (await SharedPreferences.getInstance()).containsKey(_key(request));
  }

  @override
  Future<Object?> get(HostRequest request) async {
    if (_isSession(request)) return session.get(request);
    final held =
        (await SharedPreferences.getInstance()).getString(_key(request));
    if (held == null || !held.startsWith(_encoded)) return held;
    return jsonDecode(held.substring(_encoded.length));
  }

  @override
  Future<void> set(HostRequest request, Object? value) async {
    if (_isSession(request)) return session.set(request, value);
    await (await SharedPreferences.getInstance()).setString(_key(request),
        value is String ? value : '$_encoded${jsonEncode(value)}');
  }

  @override
  Future<void> remove(HostRequest request) async {
    if (_isSession(request)) return session.remove(request);
    await (await SharedPreferences.getInstance()).remove(_key(request));
  }
}
