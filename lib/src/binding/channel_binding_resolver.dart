/// Channel binding resolver for MCP UI DSL v1.1
///
/// Resolves {{channels.*}} bindings to channel data values.
/// Integrates with ChannelManager to retrieve data from active channels.
library channel_binding_resolver;

import '../channels/channel_manager.dart';
import '../renderer/render_context.dart';
import '../utils/mcp_logger.dart';
import 'binding_source.dart';

/// Resolves channel-related binding expressions
class ChannelBindingResolver implements PathSource {
  final MCPLogger _logger = MCPLogger('ChannelBindingResolver');

  /// Channel manager for accessing channel data
  ChannelManager? _channelManager;

  /// Cached latest data per channel (updated via stream listeners)
  final Map<String, dynamic> _latestData = {};

  /// Set the channel manager and start listening for data
  void setChannelManager(ChannelManager channelManager) {
    _channelManager = channelManager;
  }

  /// Update cached data for a channel (called when channel emits data)
  void updateChannelData(String channelId, dynamic data) {
    _latestData[channelId] = data;
  }

  /// Whether [expression] is one `channels.*` path and nothing beside it.
  bool isChannelBinding(String expression) =>
      BindingPath.ofBinding(expression, 'channels') != null;

  /// Extract the channel path from an expression
  String? extractPath(String expression) =>
      BindingPath.ofBinding(expression, 'channels')?.name;

  /// A declared channel of the document that reads it. Any other path under
  /// `channels` is the document's own state.
  @override
  bool owns(BindingPath path, RenderContext context) =>
      (context.channels ?? _channelManager)?.namedBy(path.steps) != null;

  @override
  Object? read(BindingPath path, RenderContext context) =>
      _valueAt(path.steps, within: context.channels);

  /// Resolve a channels binding expression
  ///
  /// Supported patterns:
  /// - `channels.{channelId}` -> latest data from channel
  /// - `channels.{channelId}.{dataKey}` -> specific field from channel data
  /// - `channels.{channelId}.state` -> the connection state
  /// - `channels.{channelId}.active` -> connected or reconnecting
  /// - `channels.{channelId}.lastMessage` -> the latest message envelope
  /// - `channels.{channelId}.error` -> the last error, if any
  ///
  /// These four names are the channel's own (08 §8.6.6); a payload field of
  /// the same name is read through `lastMessage.payload`.
  dynamic resolve(String expression, {ChannelManager? within}) {
    final path = BindingPath.ofBinding(expression, 'channels');
    return path == null ? null : _valueAt(path.steps, within: within);
  }

  dynamic _valueAt(List<String> path, {ChannelManager? within}) {
    final holder = within ?? _channelManager;
    // A host may feed payloads itself and hold no channel manager.
    if (holder == null) return _fed(path);
    final named = holder.namedBy(path);
    if (named == null) {
      _logger.warning('Channel not found: ${path.join('.')}');
      return null;
    }
    final (manager, channelId, steps) = named;

    switch (steps.firstOrNull) {
      // `active` is true while the channel is connected or reconnecting.
      case 'active':
        final state = manager.getChannelState(channelId);
        return state == ChannelState.connected ||
            state == ChannelState.reconnecting;
      case 'state':
        return manager.getChannelState(channelId).name;
      case 'lastMessage':
        return BindingPath.walk(manager.lastMessageOf(channelId), steps.skip(1));
      case 'error':
        return BindingPath.walk(manager.lastErrorOf(channelId), steps.skip(1));
    }

    // The latest payload, or a field of it.
    final payload = _latestData[channelId] ??
        manager.lastMessageOf(channelId)?['payload'];
    return BindingPath.walk(payload, steps);
  }

  dynamic _fed(List<String> steps) {
    if (steps.isEmpty) return null;
    return switch (steps.elementAtOrNull(1)) {
      'active' => false,
      'state' => ChannelState.disconnected.name,
      'lastMessage' || 'error' => null,
      _ => BindingPath.walk(_latestData[steps.first], steps.skip(1)),
    };
  }

  /// Clear cached data for a channel
  void clearChannelData(String channelId) {
    _latestData.remove(channelId);
  }

  /// Clear all cached data
  void clearAll() {
    _latestData.clear();
  }
}
