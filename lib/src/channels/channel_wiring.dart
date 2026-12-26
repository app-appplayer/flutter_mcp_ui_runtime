/// Connects a [ChannelManager] to the document its channels were declared in.
library channel_wiring;

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' show DslRule;

import '../actions/dispatch_origin.dart';
import '../host/host_parts.dart';
import '../models/ui_definition.dart';
import '../renderer/render_context.dart';
import '../utils/mcp_logger.dart';
import 'channel_manager.dart';

final MCPLogger _logger = MCPLogger('ChannelWiring');

/// Routes what [manager] reports into the document: payloads to their
/// `binding`, callbacks to the scope they belong to, the action of a poll,
/// and every failure to the host. [scope] gives the context of the document;
/// an embedded document has its own.
void wireChannels(ChannelManager manager, RenderContext Function() scope) {
  manager.documentScope = () => scope().documentScope;
  manager.runs = scope().actionHandler.runs;

  // What a definition says is read in the place that declared the channel,
  // whichever page is on screen.
  RenderContext declared(String channelId,
          [Map<String, dynamic>? variables]) =>
      scope().createChildContext(variables: variables)
        ..documentScope = manager.scopeOf(channelId);

  manager.callbackScope = (channelId, action, variables) {
    final context = declared(channelId, variables);
    DispatchOrigin.run(DispatchOrigin.runtime,
        () => context.actionHandler.execute(action, context));
  };

  manager.paramsSource = (channelId, params) {
    final context = declared(channelId);
    return <String, dynamic>{
      for (final entry in params.entries)
        // The action of a poll reads its bindings when it runs.
        entry.key: entry.key == 'action'
            ? entry.value
            : resolveBindings(entry.value, context),
    };
  };

  manager.onData = (channelId, data) {
    final config = manager.getConfig(channelId);
    if (config == null) return;

    final binding = config.statePath;
    // Written in the place that declared the channel: a page's is its own
    // state (03 §3.4).
    if (binding != null) declared(channelId).setValue(binding, data);

    // One event is one envelope (08 §8.6.4, §8.6.7), read by the poll's
    // action, the definition's callback and the run's alike. `data` and
    // `event.message` are its payload.
    Map<String, dynamic>? made;
    Map<String, dynamic> variables() => made ??= {
          'data': data,
          'channelId': channelId,
          'event': {
            ...manager.envelopeOf(channelId, data),
            'message': data,
          },
        };
    if (config.type == 'client.poll' &&
        manager.holds(DslRule.pollRunsAction, channelId)) {
      final action = _pollAction(config);
      if (action != null) {
        manager.callbackScope?.call(channelId, action, variables());
      }
    }
    manager.dispatch(channelId, 'onMessage', variables);
  };

  manager.onError = (channelId, error) {
    _logger.error('Channel "$channelId" error: $error');
    final coded = manager.holds(DslRule.failureCodes, channelId);
    final message = error is ChannelRefused
        ? error.message
        : error is UnsupportedError
            ? error.message ?? '$error'
            : error is HostError && coded
                ? error.message
                : '$error';
    // What this host cannot do is told apart from what failed. A transport
    // that failed carries the code the host named, or `FAILED` (08 §8.2.5),
    // for a document that declares 1.5; an earlier version receives the
    // message alone.
    final code = error is ChannelRefused
        ? error.code
        : error is UnsupportedError
            ? HostErrorCodes.unsupported
            : !coded
                ? null
                : error is HostError
                    ? error.code
                    : HostErrorCodes.failed;
    final handled = manager.callbacksOf(channelId, 'onError').isNotEmpty;
    // A start an action asked for fails that action, which reports it.
    if (!manager.isAskedFor(channelId)) {
      declared(channelId).reportFailure(
        message,
        code: code,
        action: manager.getConfig(channelId)?.type,
        handledByDocument: handled,
        error: error,
      );
    }
    // `channels.<name>.error` and `.state` read what this error left
    // (08 §8.6.6), with a callback or without.
    manager.noteError(channelId, {
      'message': message,
      if (code != null) 'code': code,
    });
    // The `channel.error` envelope (08 §8.6.7), with the error's `message`
    // and `code` beside its fields, where `onError` reads them.
    manager.dispatch(
        channelId,
        'onError',
        () => {
              'error': error.toString(),
              'channelId': channelId,
              'event': <String, dynamic>{
                ...manager.errorEnvelope(channelId,
                    message: message, code: code),
                'message': message,
                if (code != null) 'code': code,
              },
            });
  };

  // Each reads the `channel.control` envelope of the transition as `event`.
  Map<String, dynamic> control(String channelId) => {
        'channelId': channelId,
        'event': manager.controlEnvelope(channelId),
      };
  manager.onConnect = (channelId) =>
      manager.dispatch(channelId, 'onConnect', () => control(channelId));
  manager.onDisconnect = (channelId) =>
      manager.dispatch(channelId, 'onDisconnect', () => control(channelId));
}

/// What a `client.poll` runs on each tick (08 §8.6.2): its `action`, or a
/// call of its `tool` with `params.params` where it names one instead.
Map<String, dynamic>? _pollAction(ChannelConfig config) {
  final action = ChannelConfig.callbackOf(config.params?['action']);
  if (action != null) return action;
  final tool = config.tool ?? config.params?['tool'];
  if (tool is! String || tool.isEmpty) return null;
  final params = config.params?['params'];
  return {
    'type': 'tool',
    'tool': tool,
    if (params is Map) 'params': Map<String, dynamic>.from(params),
  };
}

/// [value] with every binding inside it resolved in [context]. It is data,
/// not a definition: a map is walked whatever keys it has.
Object? resolveBindings(Object? value, RenderContext context) {
  if (value is String) return context.resolve<dynamic>(value);
  if (value is List) {
    return [for (final entry in value) resolveBindings(entry, context)];
  }
  if (value is Map) {
    return <String, dynamic>{
      for (final entry in value.entries)
        '${entry.key}': resolveBindings(entry.value, context),
    };
  }
  return value;
}
