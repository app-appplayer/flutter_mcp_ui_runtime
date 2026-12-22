/// Client action handler for MCP UI DSL v1.1
///
/// Routes and executes client-side actions with permission checking.
library client_action_handler;

import 'dart:async';

import 'package:flutter/material.dart';

import '../actions/action_result.dart';
import '../renderer/render_context.dart';
import '../core/constants/client_action_types.dart';
import '../permissions/permission_manager.dart';
import '../models/ui_definition.dart';
import '../routing/page_state_scope.dart';
import 'executors/file_action_executor.dart';
import 'executors/http_action_executor.dart';
import 'executors/storage_action_executor.dart';
import 'executors/system_action_executor.dart';
import 'executors/shell_action_executor.dart';

/// Handles client-side action execution
class ClientActionHandler {
  final PermissionManager _permissionManager;
  final FileActionExecutor _fileExecutor;
  final HttpActionExecutor _httpExecutor;
  final StorageActionExecutor _storageExecutor;
  final SystemActionExecutor _systemExecutor;
  final ShellActionExecutor _shellExecutor;

  /// Create a client action handler with the given permission config
  ClientActionHandler(PermissionsConfig? permissionsConfig)
      : _permissionManager = PermissionManager(permissionsConfig),
        _fileExecutor = FileActionExecutor(),
        _httpExecutor = HttpActionExecutor(),
        _storageExecutor = StorageActionExecutor(),
        _systemExecutor = SystemActionExecutor(),
        _shellExecutor = ShellActionExecutor();

  /// Initialize the handler
  Future<void> init() async {
    await _permissionManager.init();
  }

  /// Check if an action type is a client action
  bool isClientAction(String? actionType) {
    return ClientActionTypes.isClientAction(actionType);
  }

  /// Execute a client action
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final type = action['type'] as String?;
    if (type == null) {
      return ActionResult.error('Action type is required');
    }

    if (!isClientAction(type)) {
      return ActionResult.error('Not a client action: $type');
    }

    // The arguments are resolved here, once, in the context the action was
    // dispatched from — before the permission check, so the gate weighs the
    // path, URL or key that will actually be used. A button hands its action
    // over unresolved because its callbacks bind `{{event.*}}` only after the
    // result exists, so nothing upstream did this for `client.*`.
    action = _resolveArguments(action, context);

    // CA-14: Handle confirmMessage - show confirmation before sensitive actions
    // `as Map<String, dynamic>?` throws on the map a document actually
    // carries: JSON decoding and Dart literals both produce `Map<dynamic,
    // dynamic>` in places, and the cast turned "no params" into an internal
    // cast error instead of "the path is missing".
    final rawParams = action['params'];
    final paramsMap =
        rawParams is Map ? Map<String, dynamic>.from(rawParams) : null;
    final confirmMessage = action['confirmMessage'] as String? ??
        paramsMap?['confirmMessage'] as String?;
    final requireConfirmation = action['requireConfirmation'] as bool? ?? false;

    if ((confirmMessage != null || requireConfirmation) &&
        context.buildContext != null &&
        context.buildContext!.mounted) {
      final confirmed = await _showConfirmation(
        context.buildContext!,
        confirmMessage ?? 'Are you sure you want to proceed?',
      );
      if (!confirmed) {
        return ActionResult.error('Action cancelled by user',
            errorCode: 'USER_CANCELLED');
      }
    }

    // Normalize the action shape before permission checks and
    // executor dispatch. The DSL wraps parameters under a `params`
    // map (`{type: 'client.httpRequest', params: {url, method, ...}}`)
    // but most executors historically read keys from the top-level
    // action map. Flatten `params` onto the action so both shapes
    // resolve identically — keeps the spec honest without rewriting
    // every executor.
    action = _flattenParams(action);

    // What this host cannot do answers `UNSUPPORTED` from its executor,
    // before a permission is weighed or asked for.
    if (PermissionManager.hostCannotDo(type)) {
      return _dispatch(type, action, context, null);
    }

    // Check permissions. `_flattenParams` above is synchronous, but the render
    // context this BuildContext came from can be torn down between the action
    // being dispatched and reaching here (a page popped mid-action), so the
    // surface is re-checked before a prompt can be raised on it.
    // An embedded subtree cannot out-permission its embedder:
    // the effective set is the INTERSECTION, never the union. A device's own
    // document is authored by whoever made the device, so a `view` that could
    // prompt for — and receive — a permission the embedding app never held
    // would let any embedded server escalate through the screen it was given.
    //
    // Enforced before the prompt, not after: a user who is asked already had
    // the request put in front of them, and a denial afterwards is a worse
    // experience than never asking.
    if (context.origin != null) {
      final required = ClientPermissions.getRequiredPermission(type);
      if (required != null && !_permissionManager.isGranted(required)) {
        return ActionResult.error(
          'Permission "$required" is not held by the embedding app — an '
          'embedded view cannot request more than its embedder holds',
          errorCode: 'PERMISSION_DENIED',
        );
      }
    }

    final buildContext = context.buildContext;
    // The declaration of the page the action was fired from (§8.4.2). With
    // no surface the page is unknown and the application's alone applies.
    final page = buildContext != null && buildContext.mounted
        ? MCPPageWidget.declarationOf(buildContext)
        : null;
    if (buildContext != null && buildContext.mounted) {
      final permissionResult = await _permissionManager.checkAndPrompt(
        context: buildContext,
        actionType: type,
        params: action,
        page: page,
      );

      if (!permissionResult.allowed) {
        return ActionResult.error(
          permissionResult.reason ?? 'Permission denied',
          errorCode: 'PERMISSION_DENIED',
        );
      }
    } else if (_permissionManager.enabled) {
      // No BuildContext means no PROMPT — it does not mean no CHECK. This
      // whole block used to sit inside the `buildContext != null` branch, so
      // every headless path (a dashboard tile, an action fired after the page
      // that raised it was popped, any render with no mounted context) ran
      // `client.exec`, `client.readFile` and `client.httpRequest` with the
      // gate skipped entirely. The tests over this path asserted only that an
      // `ActionResult` came back.
      //
      // Fail closed: what can be decided without asking is decided here, and
      // anything that would need a prompt is refused rather than allowed.
      // The trust level applies here exactly as it does with a prompt, and a
      // clipboard read always needs a prompt, so it is always refused.
      if (!_permissionManager.trustAllows(type, action)) {
        return ActionResult.error(
          'Trust level "${_permissionManager.trustLevel.name}" does not admit '
          '"$type"',
          errorCode: 'PERMISSION_DENIED',
        );
      }
      // Read from what is already held: this path waits on nothing, and a
      // store that does not answer must not hold the action.
      if (_permissionManager.revokes(type, action)) {
        return ActionResult.error(
          'The permission for "$type" was revoked, and there is no surface '
          'to ask for it again on',
          errorCode: 'PERMISSION_DENIED',
        );
      }
      if (PermissionManager.isClipboardRead(type, action)) {
        return ActionResult.error(
          'A clipboard read is confirmed by the user every time, and there is '
          'no surface to ask on',
          errorCode: 'PERMISSION_DENIED',
        );
      }
      final required = ClientPermissions.getRequiredPermission(type);
      if (required != null && !_permissionManager.isGranted(required)) {
        final allowedWithoutPrompt = switch (required) {
          ClientPermissions.fileRead ||
          ClientPermissions.fileWrite =>
            _permissionManager.isPathAllowed(
                (action['path'] ?? action['directory'] ?? '') as String? ?? ''),
          ClientPermissions.http => _permissionManager.isDomainAllowed(
              Uri.tryParse(action['url'] as String? ?? '')?.host ?? ''),
          ClientPermissions.shell => _permissionManager.isCommandAllowed(
              (action['command'] as String? ?? '').split(' ').first),
          _ => false,
        };
        if (!allowedWithoutPrompt) {
          return ActionResult.error(
            'Permission "$required" is not granted, and there is no surface to '
            'ask on: a client action cannot be performed unprompted',
            errorCode: 'PERMISSION_DENIED',
          );
        }
      }
    }

    // A permission revoked while the action runs ends the action there: it
    // answers `PERMISSION_DENIED` at once and what it started is not handed
    // back (§8.7). What the host already did — bytes written, a request
    // sent — is not undone.
    final required = ClientPermissions.getRequiredPermission(type);
    if (required == null) return _dispatch(type, action, context, page);

    final ended = Completer<ActionResult>();
    final revoked = _permissionManager.revocations
        .where((permission) => permission == required)
        .listen((_) {
      if (ended.isCompleted) return;
      ended.complete(ActionResult.error(
        'Permission "$required" was revoked while the action ran',
        errorCode: 'PERMISSION_DENIED',
      ));
    });
    unawaited(_dispatch(type, action, context, page).then((result) {
      if (!ended.isCompleted) ended.complete(result);
    }, onError: (Object error, StackTrace stack) {
      if (!ended.isCompleted) ended.completeError(error, stack);
    }));
    try {
      return await ended.future;
    } finally {
      await revoked.cancel();
    }
  }

  /// Routes a permitted action to its executor.
  Future<ActionResult> _dispatch(
    String type,
    Map<String, dynamic> action,
    RenderContext context,
    PermissionsConfig? page,
  ) async {
    switch (type) {
      case ClientActionTypes.selectFile:
        return _fileExecutor.selectFile(action, context);
      case ClientActionTypes.readFile:
        return _fileExecutor.readFile(action, context);
      case ClientActionTypes.writeFile:
        return _fileExecutor.writeFile(action, context);
      case ClientActionTypes.saveFile:
        return _fileExecutor.saveFile(action, context);
      case ClientActionTypes.listFiles:
        return _fileExecutor.listFiles(
          action,
          context,
          extensions: _permissionManager.enabled
              ? _permissionManager
                  .declarationInEffect(page)
                  ?.fileRead
                  ?.allowedExtensions
              : null,
        );
      case ClientActionTypes.httpRequest:
        return _httpExecutor.request(action, context);
      case ClientActionTypes.getSystemInfo:
        return _onlyDeclaredInfo(
          await _systemExecutor.getSystemInfo(action, context),
          _permissionManager.declarationInEffect(page)?.systemInfoItems,
        );
      case ClientActionTypes.exec:
        return _shellExecutor.exec(action, context);
      case ClientActionTypes.clipboard:
        if (PermissionManager.clipboardOperation(action) == 'write') {
          return _systemExecutor.clipboardWrite(action, context);
        }
        return _systemExecutor.clipboardRead(action, context);
      case ClientActionTypes.notification:
        return _systemExecutor.showNotification(action, context);
      case ClientActionTypes.storageGet:
      case ClientActionTypes.storageSet:
      case ClientActionTypes.storageRemove:
        return _storageExecutor.execute(type, action, context);
      default:
        return Future.value(ActionResult.error('Unknown client action: $type'));
    }
  }

  /// Keeps the items a `system.info` declaration lists; a declaration that
  /// lists none covers every item.
  static ActionResult _onlyDeclaredInfo(
      ActionResult result, List<String>? items) {
    final data = result.data;
    if (items == null || !result.success || data is! Map) return result;
    return ActionResult.success(data: <String, dynamic>{
      for (final entry in data.entries)
        if (items.contains(entry.key)) entry.key.toString(): entry.value,
    });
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
    // Same reason as above: accept any map shape, then normalise. A document
    // whose params arrived through JSON is not a different document.
    final params = Map<String, dynamic>.from(raw);
    final merged = <String, dynamic>{...params, ...action};
    merged['params'] = params;
    return merged;
  }

  /// Get the permission manager for external configuration
  PermissionManager get permissionManager => _permissionManager;

  /// Show a confirmation dialog before executing a sensitive action
  Future<bool> _showConfirmation(BuildContext context, String message) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirmation Required'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
    return result ?? false;
  }
}
