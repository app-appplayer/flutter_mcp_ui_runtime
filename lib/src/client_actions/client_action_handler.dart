/// Client actions: from a document's action to a call on the host.
///
/// The handler resolves the action's parameters, describes the call in a
/// [HostRequest] and hands it to the host part that performs it. It weighs
/// nothing and asks nothing: limiting, asking the person and refusing are
/// the host's, inside its part (MCP UI DSL 06 §6.6).
library client_action_handler;

import '../resources/resource_set.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule, PermissionChecker;

import '../actions/action_result.dart';
import '../capabilities/runtime_capabilities.dart';
import '../core/constants/client_action_types.dart';
import '../channels/channel_manager.dart' show ChannelManager;
import '../host/document_scope.dart';
import '../host/host_gate.dart';
import '../host/host_parts.dart';
import '../host/live_runs.dart';
import '../permissions/permission_manager.dart';
import '../models/ui_definition.dart';
import '../renderer/render_context.dart';
import '../models/state_protection.dart';
import 'executors/file_action_executor.dart';
import 'executors/http_action_executor.dart';
import 'executors/shell_action_executor.dart';
import 'executors/storage_action_executor.dart';
import 'executors/system_action_executor.dart';
import 'host_action.dart';
import 'param_reader.dart';

/// Handles client-side action execution
class ClientActionHandler {
  final PermissionsConfig? _application;
  final FileActionExecutor _fileExecutor;
  final HttpActionExecutor _httpExecutor;
  final StorageActionExecutor _storageExecutor;
  final SystemActionExecutor _systemExecutor;
  final ShellActionExecutor _shellExecutor;

  /// Create a client action handler for an application that declares
  /// [permissionsConfig].
  ClientActionHandler(PermissionsConfig? permissionsConfig)
      : _application = permissionsConfig,
        _fileExecutor = FileActionExecutor(),
        _httpExecutor = HttpActionExecutor(),
        _storageExecutor = StorageActionExecutor(),
        _systemExecutor = SystemActionExecutor(),
        _shellExecutor = ShellActionExecutor();

  /// The application's `permissions` declaration.
  PermissionsConfig? get applicationDeclaration => _application;

  /// Server identity the host gave this runtime; carried in every request.
  String? serverId;

  /// The DSL version the application declares, resolved; carried in every
  /// request, a page's own declared version in its place.
  String? dslVersion;

  /// The state paths the application protects (07 §7.4.1).
  StateProtection stateProtection = StateProtection.none;

  /// Nothing to prepare; kept for callers that await it.
  Future<void> init() async {}

  /// Check if an action type is a client action
  bool isClientAction(String? actionType) {
    return ClientActionTypes.isClientAction(actionType);
  }

  /// The clipboard sub-operation of a `client.clipboard` action:
  /// `params.action`, `read` when absent.
  static String clipboardOperation(Map<String, dynamic> action) =>
      PermissionManager.clipboardOperation(action);

  /// The application's own scope, its channels in [channels].
  DocumentScope documentScope(ChannelManager? channels,
          [ResourceSet? resources]) =>
      DocumentScope.application(
        serverId: serverId,
        dslVersion: dslVersion,
        declaration: _application,
        stateProtection: stateProtection,
        channels: channels,
        resources: resources,
      );

  /// [action] of [type], resolved and flattened, on its way to the host.
  /// What the document asks to have confirmed is asked of the person first
  /// (04 §4.12), whoever performs the action.
  HostAction hostAction(
    String type,
    Map<String, dynamic> action,
    RenderContext context, {
    LiveRun? wait,
  }) {
    final message = action['confirmMessage'];
    return HostAction(
      context.hostGate,
      HostOperation(
        type,
        scope: context.documentScope,
        category: ClientPermissions.getRequiredPermission(type),
        target: _targetOf(type, action, context),
        params: action,
        surface: context.liveBuildContext,
        wait: wait ?? context.actionGroup,
        confirm: message != null || action['requireConfirmation'] == true
            ? ConfirmRequest(message?.toString())
            : null,
      ),
    );
  }

  static HostTarget _targetOf(
      String type, Map<String, dynamic> action, RenderContext context) {
    switch (type) {
      case ClientActionTypes.readFile:
      case ClientActionTypes.listFiles:
      case ClientActionTypes.selectFile:
      case ClientActionTypes.saveFile:
        return HostTarget(path: action['path'] as String?);
      case ClientActionTypes.writeFile:
        return HostTarget(
          path: action['path'] as String?,
          contentBytes: _contentBytes(action),
        );
      case ClientActionTypes.httpRequest:
        final url = action['url'];
        return HostTarget(uri: url is String ? Uri.tryParse(url) : null);
      case ClientActionTypes.exec:
        final command = ShellActionExecutor.commandOf(action);
        return HostTarget(
          command: command?.executable,
          arguments: command?.arguments ?? const [],
        );
      case ClientActionTypes.storageGet:
      case ClientActionTypes.storageSet:
      case ClientActionTypes.storageRemove:
        final key = StorageActionExecutor.keyOf(action);
        return HostTarget(
          key: key == null
              ? null
              : StorageActionExecutor.scopedKey(context, key),
        );
      default:
        return HostTarget.none;
    }
  }

  /// Bytes the content of a write comes to once its encoding is applied;
  /// null where that cannot be told.
  static int? _contentBytes(Map<String, dynamic> action) {
    final content = action['content'];
    if (content == null) return null;
    if (content is List<int>) return content.length;
    final text = PermissionChecker.textOfContent(content);
    if (text == null) return null;
    final encoding = (action['encoding'] as String? ?? 'utf-8').toLowerCase();
    try {
      switch (encoding) {
        case 'base64':
          return base64.decode(base64.normalize(text)).length;
        case 'utf-8':
        case 'utf8':
          return utf8.encode(text).length;
        default:
          return text.length;
      }
    } on FormatException {
      return null;
    }
  }

  /// Execute a client action. [wait] is the run a `cancel` ends it by.
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context, {
    LiveRun? wait,
  }) async {
    final type = action['type'] as String?;
    if (type == null) {
      return ActionResult.error('Action type is required');
    }

    if (!isClientAction(type)) {
      return ActionResult.error('Not a client action: $type');
    }

    // The arguments are resolved here, once, in the context the action was
    // dispatched from, so the host is handed the path, URL or key that will
    // actually be used. A button hands its action over unresolved because
    // its callbacks bind `{{event.*}}` only after the result exists.
    action = _resolveArguments(action, context);

    // The DSL wraps parameters under `params`; executors read flat keys.
    action = ParamReader.named(type, _flattenParams(action));

    // Settled before the call is described, so a parameter of the wrong
    // type is the action's failure and reaches its `onError`.
    final scope = context.documentScope;
    if (DslRule.failureCodes.holds(scope.dslVersion)) {
      final wrong = ParamReader.wrongType(type, action);
      if (wrong != null) {
        return ActionResult.error(
          '"${wrong.name}" of $type must be ${wrong.typeWords}',
          errorCode: HostErrorCodes.invalidParams,
          errorDetails: {'param': wrong.name},
        );
      }
    }

    final result = await _dispatch(type, action, context, context.capabilities,
        hostAction(type, action, context, wait: wait));
    return _remember(type, result, context, scope.permission);
  }

  /// Keeps what `client.file.*` and `client.system.*` answer with (08 §8.5):
  /// the metadata of the last file selected, read and written, and the
  /// system information returned. Of several files chosen together it is the
  /// last.
  static ActionResult _remember(String type, ActionResult result,
      RenderContext context, PermissionScope scope) {
    if (!result.success) return result;
    final slot = switch (type) {
      ClientActionTypes.selectFile => 'lastSelected',
      ClientActionTypes.readFile => 'lastRead',
      ClientActionTypes.writeFile ||
      ClientActionTypes.saveFile =>
        'lastWritten',
      _ => null,
    };
    if (slot == null && type != ClientActionTypes.getSystemInfo) return result;
    final data = result.data;
    final value = data is List && data.isNotEmpty ? data.last : data;
    if (value is! Map) return result;
    final resolver = context.bindingEngine.clientBindingResolver;
    final kept = Map<String, dynamic>.from(value);
    if (slot == null) {
      resolver.recordSystemInfo(kept, scope);
    } else {
      resolver.recordFile(slot, kept, scope);
    }
    return result;
  }

  Future<ActionResult> _dispatch(
    String type,
    Map<String, dynamic> action,
    RenderContext context,
    RuntimeCapabilities capabilities,
    HostAction host,
  ) {
    switch (type) {
      case ClientActionTypes.selectFile:
        return _fileExecutor.selectFile(action, capabilities.files, host);
      case ClientActionTypes.readFile:
        return _fileExecutor.readFile(action, capabilities.files, host);
      case ClientActionTypes.writeFile:
        return _fileExecutor.writeFile(action, capabilities.files, host);
      case ClientActionTypes.saveFile:
        return _fileExecutor.saveFile(action, capabilities.files, host);
      case ClientActionTypes.listFiles:
        return _fileExecutor.listFiles(action, capabilities.files, host);
      case ClientActionTypes.httpRequest:
        return _httpExecutor.request(action, capabilities.http, host);
      case ClientActionTypes.getSystemInfo:
        return _systemExecutor.getSystemInfo(
            action, capabilities.deviceFacts, host);
      case ClientActionTypes.exec:
        return _shellExecutor.exec(action, capabilities.processes, host);
      case ClientActionTypes.clipboard:
        if (clipboardOperation(action) == 'write') {
          return _systemExecutor.clipboardWrite(
              action, capabilities.clipboard, host);
        }
        return _systemExecutor.clipboardRead(
            action, capabilities.clipboard, host);
      case ClientActionTypes.notification:
        return _systemExecutor.showNotification(action, context, host);
      case ClientActionTypes.storageGet:
      case ClientActionTypes.storageSet:
      case ClientActionTypes.storageRemove:
        return _storageExecutor.execute(
            type, action, capabilities.storage, host);
      default:
        return Future.value(ActionResult.error('Unknown client action: $type'));
    }
  }

  /// Resolves the bindings in an action's arguments: every entry of `params`
  /// and every top-level key except `type`, `bindResult` and the callbacks
  /// (`onSuccess`, `onError`, ...), which resolve later against the result.
  /// Each entry is resolved on its own, so an argument that happens to be a
  /// map with a `type` key is still read through.
  static Map<String, dynamic> _resolveArguments(
    Map<String, dynamic> action,
    RenderContext context,
  ) {
    dynamic resolveEntry(dynamic value) {
      if (value is List) return value.map(resolveEntry).toList();
      if (value is! Map) return context.resolve<dynamic>(value);
      // JSON and Dart literals both produce `Map<dynamic, dynamic>`, which
      // `context.resolve` passes through unread; normalise and walk it here.
      final map = Map<String, dynamic>.from(value);
      // `{binding: path}` is the object form of a binding.
      if (map.containsKey('binding') && !map.containsKey('type')) {
        return context.resolve<dynamic>(map);
      }
      return <String, dynamic>{
        for (final e in map.entries) e.key: resolveEntry(e.value),
      };
    }

    final resolved = <String, dynamic>{};
    for (final entry in action.entries) {
      final key = entry.key;
      final keep = key == 'type' || key == 'bindResult' || _isCallbackKey(key);
      resolved[key] = keep ? entry.value : resolveEntry(entry.value);
    }
    return resolved;
  }

  static bool _isCallbackKey(String key) =>
      key.length > 2 &&
      key.startsWith('on') &&
      key.codeUnitAt(2) >= 0x41 &&
      key.codeUnitAt(2) <= 0x5A;

  /// Merge the spec's `params` map onto the action's top level so
  /// executors that read flat keys (e.g. `action['url']`) and those
  /// that read `action['params']['url']` both see the same value.
  /// Explicit top-level keys win over nested duplicates.
  Map<String, dynamic> _flattenParams(Map<String, dynamic> action) {
    final raw = action['params'];
    if (raw is! Map) return action;
    final params = Map<String, dynamic>.from(raw);
    final merged = <String, dynamic>{...params, ...action};
    merged['params'] = params;
    return merged;
  }
}
