/// Sync binding resolver for MCP UI DSL v1.1
///
/// Resolves {{sync.*}} bindings to sync state values from SyncManager.
library sync_binding_resolver;

import '../offline/action_queue.dart';
import '../offline/sync_manager.dart';
import '../renderer/render_context.dart';
import '../utils/mcp_logger.dart';
import 'binding_source.dart';

/// Resolves sync-related binding expressions
class SyncBindingResolver implements PathSource {
  final MCPLogger _logger = MCPLogger('SyncBindingResolver');

  /// The sync manager providing backing data
  SyncManager? _syncManager;

  /// The actions of the documents that wait. What the host queues itself is
  /// the manager's, and counts with them.
  ActionQueue? queue;

  /// Set the sync manager instance for resolving bindings
  void setSyncManager(SyncManager syncManager) {
    _syncManager = syncManager;
  }

  static const Set<String> _names = {
    'pending',
    'pendingCount',
    'syncing',
    'saving',
    'lastSyncAt',
    'lastSyncTime',
    'syncedCount',
    'failedCount',
    'status',
    'lastError',
  };

  /// Check if a binding expression is a sync binding
  bool isSyncBinding(String expression) =>
      BindingPath.ofBinding(expression, 'sync') != null;

  @override
  bool owns(BindingPath path, RenderContext context) =>
      _names.contains(path.name);

  @override
  Object? read(BindingPath path, RenderContext context) =>
      _valueAt(path.name);

  /// Resolve a sync binding expression
  ///
  /// Supported bindings:
  /// - {{sync.pending}} — bool, whether actions are pending
  /// - {{sync.pendingCount}} — int, number of queued actions
  /// - {{sync.syncing}} — bool, whether sync is in progress
  /// - {{sync.saving}} — bool, alias for syncing
  /// - {{sync.lastSyncAt}} — string, ISO 8601 timestamp of last sync
  /// - {{sync.syncedCount}} — int, actions synced in last batch
  /// - {{sync.failedCount}} — int, actions failed in last sync
  /// - {{sync.status}} — string, `online`, `offline`, `syncing` or `error`
  /// - {{sync.lastError}} — string, last error message
  dynamic resolve(String expression) {
    final path = BindingPath.ofBinding(expression, 'sync');
    return path == null ? null : _valueAt(path.name);
  }

  static DateTime? _later(DateTime? a, DateTime? b) =>
      a == null || (b != null && b.isAfter(a)) ? b : a;

  dynamic _valueAt(String path) {
    final manager = _syncManager;

    if (manager == null) {
      _logger.warning('SyncManager not configured for sync binding: $path');
      return null;
    }

    switch (path) {
      case 'pending':
        return manager.hasPending || (queue?.length ?? 0) > 0;
      case 'pendingCount':
        return manager.pendingCount + (queue?.length ?? 0);
      case 'syncing':
      case 'saving':
        return manager.status == SyncStatus.syncing ||
            (queue?.isSending ?? false);
      // `lastSyncTime` is the spelling the interpolated path already
      // answered, so `'Last: {{sync.lastSyncTime}}'` printed a timestamp
      // while the same binding on its own printed nothing. One namespace
      // cannot mean two things depending on whether text sits beside it.
      case 'lastSyncAt':
      case 'lastSyncTime':
        return _later(manager.lastSyncTime?.toUtc(), queue?.lastSyncAt)
            ?.toIso8601String();
      case 'syncedCount':
        return manager.syncedCount;
      case 'failedCount':
        return manager.failedCount;
      case 'status':
        return switch (manager.status) {
          SyncStatus.syncing => 'syncing',
          SyncStatus.error when queue?.status != 'offline' => 'error',
          _ => queue?.status ?? 'online',
        };
      case 'lastError':
        return manager.lastError;
      default:
        _logger.warning('Unknown sync binding path: $path');
        return null;
    }
  }
}
