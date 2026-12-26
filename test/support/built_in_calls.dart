// The executors' calls with the stock operation parts in place, in the shape
// the executor tests use: an action and the context it was fired from.
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show PermissionsConfig;
import 'package:flutter_mcp_ui_runtime/src/capabilities/runtime_capabilities.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/host_action.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_gate.dart';
import 'package:flutter_mcp_ui_runtime/src/host/live_runs.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_result.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/client_binding_resolver.dart';
import 'package:flutter_mcp_ui_runtime/src/client_resources/client_resource_resolver.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_types/directory_watch_channel.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_types/file_watch_channel.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_types/system_monitor_channel.dart';
import 'package:flutter_mcp_ui_runtime/src/channels/channel_types/websocket_channel.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/client_action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/executors/file_action_executor.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/executors/http_action_executor.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/executors/shell_action_executor.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/executors/storage_action_executor.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/executors/system_action_executor.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_parts.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/param_reader.dart';
import 'host_parts/built_in_host_parts.dart';

final ClientActionHandler _describer = ClientActionHandler(null);

/// The way to the host of [action] of [type] fired from [context].
HostAction requestOf(
        String type, Map<String, dynamic> action, RenderContext context) =>
    _describer.hostAction(type, action, context);

/// [operation] on its way to a host that takes nothing whole.
HostAction hostActionOf(HostOperation operation) =>
    HostAction(HostGate(() => RuntimeCapabilities.none, LiveRuns()), operation);

extension FileExecutorWithBuiltInPart on FileActionExecutor {
  static const FilePort _files = BuiltInFilePort();

  Future<ActionResult> selectFileBuiltIn(
          Map<String, dynamic> action, RenderContext context) =>
      selectFile(
          action, _files, requestOf('client.selectFile', action, context));

  Future<ActionResult> readFileBuiltIn(
          Map<String, dynamic> action, RenderContext context) =>
      readFile(action, _files, requestOf('client.readFile', action, context));

  Future<ActionResult> writeFileBuiltIn(
          Map<String, dynamic> action, RenderContext context) =>
      writeFile(action, _files, requestOf('client.writeFile', action, context));

  Future<ActionResult> saveFileBuiltIn(
          Map<String, dynamic> action, RenderContext context) =>
      saveFile(action, _files, requestOf('client.saveFile', action, context));

  Future<ActionResult> listFilesBuiltIn(
          Map<String, dynamic> action, RenderContext context) =>
      listFiles(action, _files, requestOf('client.listFiles', action, context));
}

extension HttpExecutorWithBuiltInPart on HttpActionExecutor {
  Future<ActionResult> requestBuiltIn(
          Map<String, dynamic> action, RenderContext context) =>
      request(action, const BuiltInHttpPort(),
          requestOf('client.httpRequest', action, context));
}

extension ShellExecutorWithBuiltInPart on ShellActionExecutor {
  Future<ActionResult> execBuiltIn(
      Map<String, dynamic> action, RenderContext context) {
    final named = ParamReader.named('client.exec', action);
    return exec(named, const BuiltInProcessPort(),
        requestOf('client.exec', named, context));
  }
}

final Expando<BuiltInDeviceFactsPort> _facts =
    Expando<BuiltInDeviceFactsPort>();

extension SystemExecutorWithBuiltInPart on SystemActionExecutor {
  Future<ActionResult> getSystemInfoBuiltIn(
          Map<String, dynamic> action, RenderContext context) =>
      getSystemInfo(action, _facts[this] ??= BuiltInDeviceFactsPort(),
          requestOf('client.getSystemInfo', action, context));

  Future<ActionResult> clipboardReadBuiltIn(
          Map<String, dynamic> action, RenderContext context) =>
      clipboardRead(action, const BuiltInClipboardPort(),
          requestOf('client.clipboard', action, context));

  Future<ActionResult> clipboardWriteBuiltIn(
          Map<String, dynamic> action, RenderContext context) =>
      clipboardWrite(action, const BuiltInClipboardPort(),
          requestOf('client.clipboard', action, context));
}

final Expando<MemoryStoragePort> _stores = Expando<MemoryStoragePort>();

extension StorageExecutorWithBuiltInPart on StorageActionExecutor {
  /// The in-memory store this executor's calls go to.
  MemoryStoragePort get store => _stores[this] ??= MemoryStoragePort();

  Future<ActionResult> executeBuiltIn(String actionType,
          Map<String, dynamic> action, RenderContext context) =>
      execute(
          actionType, action, store, requestOf(actionType, action, context));
}

// Channels with the stock operation parts in place.

FileWatchChannel fileWatchChannel({required String path}) => FileWatchChannel(
      path: path,
      open: () => const BuiltInFilePort().watch(HostRequest(
        action: 'client.watchFile',
        target: HostTarget(path: path),
      )),
    );

DirectoryWatchChannel directoryWatchChannel({
  required String path,
  bool recursive = false,
}) =>
    DirectoryWatchChannel(
      path: path,
      recursive: recursive,
      open: () => const BuiltInFilePort().watch(
        HostRequest(
          action: 'client.watchDirectory',
          target: HostTarget(path: path),
        ),
        recursive: recursive,
      ),
    );

SystemMonitorChannel systemMonitorChannel({
  List<String>? metrics,
  int interval = 5000,
}) =>
    SystemMonitorChannel(
      metrics: metrics,
      interval: interval,
      open: () => BuiltInDeviceFactsPort().monitor(
        HostRequest(action: 'client.systemMonitor'),
        metrics ?? const ['memory'],
        Duration(milliseconds: interval),
      ),
    );

WebSocketChannel webSocketChannel({
  required String url,
  List<String>? protocols,
  Map<String, String>? headers,
  bool autoReconnect = true,
  int maxReconnectAttempts = 5,
  int reconnectDelay = 1000,
  int? heartbeatInterval,
  int? heartbeatTimeout,
  String? heartbeatMessage,
}) =>
    WebSocketChannel(
      url: url,
      protocols: protocols,
      headers: headers,
      autoReconnect: autoReconnect,
      maxReconnectAttempts: maxReconnectAttempts,
      reconnectDelay: reconnectDelay,
      heartbeatInterval: heartbeatInterval,
      heartbeatTimeout: heartbeatTimeout,
      heartbeatMessage: heartbeatMessage,
      open: () => const BuiltInSocketPort().open(
        HostRequest(
          action: 'client.websocket',
          target: HostTarget(uri: Uri.parse(url)),
        ),
        protocols: protocols,
        headers: headers,
      ),
    );

/// A resource resolver over the stock files part and a storage kept in
/// `SharedPreferences`, with the system's temp directory.
ClientResourceResolver builtInResolver({StoragePort? storage}) =>
    ClientResourceResolver(
      files: const BuiltInFilePort(),
      storage: storage ?? BuiltInStoragePort(),
    )..tempDirectory = BuiltInFilePort.tempDirectory;

/// Wires [resolver] to the device facts of the stock host parts, under the
/// stock policy: an environment variable is handed out only where the
/// document declared `system.info`.
void installBuiltInFacts(ClientBindingResolver resolver) {
  final facts = BuiltInHostParts.all().deviceFacts!;
  resolver.hostFact = (name, _) => facts.fact(
        name,
        PermissionScope(
          declaration: resolver.systemInfoDeclared
              ? PermissionsConfig(systemInfo: true)
              : null,
        ),
      );
}
