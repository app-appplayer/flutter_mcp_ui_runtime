/// Storage actions: `client.storage.set`, `.get` and `.remove`.
///
/// The values are kept by the host ([StoragePort]). With no part the actions
/// fail; the runtime does not keep a value itself and report it stored.
library storage_action_executor;

import '../../actions/action_result.dart';
import '../../host/host_parts.dart';
import '../../renderer/render_context.dart';
import '../host_action.dart';

/// Executes storage-related client actions through the host's [StoragePort].
class StorageActionExecutor {
  /// The key a document's [key] is kept under for the calling scope.
  ///
  /// The document's own key for the application's tree. An embedded subtree
  /// gets its origin's connection id in front, which is what separates two
  /// devices on one screen that both store `config`.
  static String scopedKey(RenderContext context, String key) {
    final origin = context.origin;
    final id = origin?['connection'];
    return id is String && id.isNotEmpty ? 'origin:$id/$key' : key;
  }

  /// The key the action names, in nested (`params.key`) or flat form.
  static String? keyOf(Map<String, dynamic> action) =>
      _param(action, 'key') as String?;

  static dynamic _param(Map<String, dynamic> action, String name) {
    final params = action['params'];
    return (params is Map ? params[name] : null) ?? action[name];
  }

  static ActionResult _missingKey(HostAction host) =>
      host.invalid('Key parameter is required', before: 'MISSING_PARAM');

  /// Execute a storage action. [host] targets the scoped key.
  Future<ActionResult> execute(
    String actionType,
    Map<String, dynamic> action,
    StoragePort? storage,
    HostAction host,
  ) {
    final key = keyOf(action);
    switch (actionType) {
      case 'client.storage.set':
        return host.through(storage, 'Failed to set storage value', (storage, request) async {
          if (key == null) return _missingKey(host);
          final value = _param(action, 'value');
          await storage.set(request, value);
          return ActionResult.success(data: {'key': key, 'value': value});
        });
      case 'client.storage.get':
        return host.through(storage, 'Failed to get storage value', (storage, request) async {
          if (key == null) return _missingKey(host);
          final exists = await storage.contains(request);
          final value = exists ? await storage.get(request) : null;
          return ActionResult.success(data: {
            'key': key,
            'value': value ?? _param(action, 'defaultValue'),
            'exists': exists,
          });
        });
      case 'client.storage.remove':
        return host.through(storage, 'Failed to remove storage value', (storage, request) async {
          if (key == null) return _missingKey(host);
          final existed = await storage.contains(request);
          await storage.remove(request);
          return ActionResult.success(data: {'key': key, 'removed': existed});
        });
      default:
        return Future.value(ActionResult.error(
          'Unknown storage action: $actionType',
          errorCode: 'UNKNOWN_ACTION',
        ));
    }
  }
}
