/// Channel manager for MCP UI DSL v1.1
///
/// Manages bidirectional communication channels.
library channel_manager;

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule, PathPattern;

import '../capabilities/runtime_capabilities.dart';
import '../core/constants/client_action_types.dart';
import '../host/document_scope.dart';
import '../host/host_closing.dart';
import '../host/host_gate.dart';
import '../host/host_parts.dart';
import '../host/live_runs.dart';
import '../models/ui_definition.dart';
import '../utils/mcp_logger.dart';
import 'channel_message.dart';
import 'channel_types/file_watch_channel.dart';
import 'channel_types/directory_watch_channel.dart';
import 'channel_types/host_stream_channel.dart';
import 'channel_types/mcp_stream_channel.dart';
import 'channel_types/poll_channel.dart';
import 'channel_types/system_monitor_channel.dart';
import 'channel_types/websocket_channel.dart';
import 'rate_limiter.dart';

/// Channel lifecycle state enum (CH-05)
enum ChannelState {
  /// Channel is connecting/starting
  connecting,

  /// Channel is connected and active
  connected,

  /// Channel is disconnected
  disconnected,

  /// Channel is attempting to reconnect
  reconnecting,

  /// Channel has failed after max retries
  failed,

  /// Channel has been explicitly stopped
  stopped,
}

/// Runs [action], a callback of a channel, with [variables] in scope.
typedef ChannelCallbackScope = void Function(
    Map<String, dynamic> action, Map<String, dynamic> variables);

/// Manages channel lifecycle and data flow
class ChannelManager {
  /// The manager of the document this one is part of, where a name this one
  /// does not hold is looked for: that of an embedded definition with no
  /// origin of its own. Null for any other.
  ChannelManager? enclosing;

  ChannelManager? _parent;

  /// The managers of the documents embedded in this one, which end with it.
  final Set<ChannelManager> _embedded = {};

  /// Takes in the channels of a document embedded in this one. Its names
  /// reach this one's channels only where both are [ofOneOrigin].
  void embed(ChannelManager manager, {bool ofOneOrigin = true}) {
    manager._parent = this;
    manager.enclosing = ofOneOrigin ? this : null;
    _embedded.add(manager);
  }

  final Map<String, Channel> _channels = {};
  final Map<String, StreamSubscription> _subscriptions = {};
  final Map<String, StreamController<dynamic>> _controllers = {};
  final Map<String, ChannelState> _channelStates = {};
  final Map<String, int> _restartCounts = {};
  final Map<String, ChannelConfig> _channelConfigs = {};
  final Map<String, dynamic> _channelData = {};

  /// Returns the registered config for a channelId (null if unknown).
  /// Used by RuntimeEngine to route `onData`/`onError` actions regardless
  /// of whether the channel was declared at application or page scope.
  ChannelConfig? getConfig(String channelId) => _channelConfigs[channelId];
  final MCPLogger _logger = MCPLogger('ChannelManager');

  /// Track channel IDs that have autoDispose enabled
  final Set<String> _autoDisposeChannels = {};

  /// Flow control configs per channel
  final Map<String, FlowControlConfig> _flowControlConfigs = {};

  /// Inbound rate limiters per channel
  final Map<String, ChannelRateLimiter> _inboundChannelRateLimiters = {};

  /// Outbound rate limiters per channel
  final Map<String, ChannelRateLimiter> _outboundChannelRateLimiters = {};

  /// Sequence counters per channel for message protocol
  final Map<String, int> _sequenceCounters = {};

  /// The envelope (08 §8.6.7) of the latest message of each channel.
  final Map<String, Map<String, dynamic>> _lastMessages = {};

  /// The automatic restart each errored channel waits for. A stop cancels
  /// it: a stopped channel stays stopped.
  final Map<String, Timer> _restartTimers = {};

  /// The start of each channel that is still being opened. A second start
  /// joins it instead of opening the transport again.
  final Map<String, Future<ChannelRefused?>> _starting = {};

  /// The stop of each channel that is still closing its transport. A start
  /// waits for it, so the two never work on the transport at once.
  final Map<String, Future<void>> _closing = {};

  /// How many times each channel was stopped. A start or a restart that
  /// finds the count moved while it waited was overtaken by a stop and
  /// gives up.
  final Map<String, int> _stops = {};

  /// Callback for channel data
  void Function(String channelId, dynamic data)? onData;

  /// Callback for channel errors
  void Function(String channelId, dynamic error)? onError;

  /// Callback fired when a channel transitions to `connected`
  /// (`onConnect`).
  void Function(String channelId)? onConnect;

  /// Callback fired when a channel transitions to `disconnected`
  /// (`onDisconnect` — graceful or error-driven stop).
  void Function(String channelId)? onDisconnect;

  /// The host's parts. A channel that reaches outside the runtime starts
  /// through one of them; with none the start fails with `UNSUPPORTED`.
  /// Set by the runtime.
  RuntimeCapabilities Function() capabilitiesSource =
      () => RuntimeCapabilities.none;

  /// The surface the next start of each channel came from.
  final Map<String, BuildContext> _surfaces = {};

  /// The scope the run of each channel was asked for from; none for a run
  /// that began on its own.
  final Map<String, DocumentScope> _callers = {};

  /// Everything under way in the runtime, the runs of these channels among
  /// it. Set by the runtime.
  LiveRuns runs = LiveRuns();

  final Map<String, LiveRun> _live = {};

  /// What a run of [channelId] asks of the host. It is held to
  /// the declaration of the place that declared the channel; the page is
  /// that place's, or for a channel of the document itself the one it was
  /// started from.
  HostOperation _operation(String channelId, ChannelConfig config) {
    var scope = scopeOf(channelId);
    final from = _callers[channelId]?.route;
    if (scope.route == null && from != null) scope = scope.page(route: from);
    final path = _text(config.params?['path']);
    final url = _text(config.params?['url']);
    final surface = _surfaces[channelId];
    return HostOperation(
      config.type,
      scope: scope,
      category: ClientPermissions.getChannelPermission(config.type),
      params: config.params ?? const {},
      target: HostTarget(
        path: config.type.startsWith('client.watch') ? path ?? '' : path,
        uri: url == null ? null : Uri.tryParse(url),
      ),
      userInitiated: surface == null ? false : null,
      surface: surface,
    );
  }

  late final HostGate _gate = HostGate(() => capabilitiesSource(), runs);

  /// Enters the run of [channelId] among those a `cancel` and a revocation
  /// end (04 §4.15, 08 §8.7).
  void _enter(String channelId, ChannelConfig config) {
    _live.remove(channelId)?.done();
    final name = _runNames[channelId];
    _live[channelId] = runs.add(
      scopeOf(channelId),
      id: name ?? channelId,
      category: ClientPermissions.getChannelPermission(config.type),
      target: config.target,
      cancellable: name != null,
      // It ends with the page that declared it, and only with `autoDispose`
      // ([releaseDeclaredBy]).
      endsWithOwner: false,
      onEnd: (_) {
        if (!isRunning(channelId)) return;
        stopChannel(channelId).then<void>((_) {}, onError: (Object error) {
          _logger.warning('Channel $channelId did not close: $error');
        });
      },
    );
  }

  /// Where each channel a page declared was declared.
  final Map<String, DocumentScope> _declarations = {};

  /// The scope of the document these channels belong to. Set by the runtime.
  DocumentScope Function() documentScope = () => DocumentScope.none;

  /// Where [channelId] was declared: its callbacks run there, its requests
  /// carry it, and it is read by the version declared there.
  DocumentScope scopeOf(String channelId) =>
      _declarations[channelId] ?? documentScope();

  /// Whether [rule] holds for the document that declared [channelId].
  bool holds(DslRule rule, String channelId) =>
      rule.holds(scopeOf(channelId).dslVersion);

  /// The parameters of a definition with their bindings resolved in the
  /// scope it was declared in. Set by the runtime.
  Map<String, dynamic> Function(String channelId, Map<String, dynamic> params)?
      paramsSource;

  /// The definition the current run of each channel was started with: its
  /// parameters are those of the moment it started.
  final Map<String, ChannelConfig> _running = {};

  /// The document's own definitions, which stand again for a name once the
  /// page that declared it for itself has released it.
  final Map<String, ChannelConfig> _standing = {};

  /// The names of channels that were released. They read `stopped`
  /// (08 §8.6.5) until a page declares them again.
  final Set<String> _released = {};

  /// Resolves a `client.mcpStream` channel's `uri`/`params` to a live source
  /// stream. Registered by the host via `MCPUIRuntime.registerStreamSource`;
  /// `null` until a host wires at least one scheme. Keeps the manager
  /// transport-agnostic — it never knows what a given uri scheme streams.
  StreamSourceResolver? streamSourceResolver;

  /// Registers [configs] and starts those that start on their own. Every
  /// channel is there before the first one starts, and none waits for
  /// another. Completes when each start has answered; a type nobody takes is
  /// then refused by name.
  Future<void> initializeChannels(Map<String, ChannelConfig>? configs) async {
    if (configs == null) return;
    final known = Map.of(configs)
      ..removeWhere((_, config) => !_isTaken(config.type));
    declareChannels(known);
    await _startOnTheirOwn(known.keys);
    for (final config in configs.values) {
      _refuseUntaken(config.type);
    }
  }

  static const Set<String> _types = {
    'client.watchFile',
    'client.watchDirectory',
    'client.systemMonitor',
    'client.poll',
    'client.websocket',
    'client.mcpStream',
  };

  bool _isTaken(String type) =>
      _types.contains(type) ||
      capabilitiesSource().clientChannels.containsKey(type);

  void _refuseUntaken(String type) {
    if (!_isTaken(type)) throw ArgumentError('Unknown channel type: $type');
  }

  /// Registers [configs] without starting any, and returns the names that
  /// were registered anew. The document's own channels are declared without
  /// a [scope]. A type nobody takes is registered too: it fails its
  /// own start and stops nothing else of the document.
  ///
  /// The page on screen governs a name two pages declare. Where the
  /// definitions are equal the channel that is there stays, with its run;
  /// where they differ that run ends and this definition takes its place.
  Set<String> declareChannels(Map<String, ChannelConfig>? configs,
      {DocumentScope? scope}) {
    final registered = <String>{};
    if (configs == null) return registered;
    for (final MapEntry(key: id, value: config) in configs.entries) {
      if (scope == null) _standing[id] = config;
      if (_channels.containsKey(id)) {
        if (_sameDefinition(_channelConfigs[id]!, config) &&
            _readsAlike(scopeOf(id), scope ?? documentScope())) {
          _declare(id, scope);
          continue;
        }
        unawaited(disposeChannel(id));
      }
      _declare(id, scope);
      _register(id, config);
      registered.add(id);
    }
    return registered;
  }

  void _declare(String channelId, DocumentScope? scope) {
    if (scope == null) {
      _declarations.remove(channelId);
    } else {
      _declarations[channelId] = scope;
    }
  }

  /// Whether a channel delivers the same in [a] and [b].
  static bool _readsAlike(DocumentScope a, DocumentScope b) =>
      const [
        DslRule.channelPayloads,
        DslRule.watchSelection,
        DslRule.pollRunsAction,
        DslRule.restartAsDeclared,
      ].every((rule) => rule.holds(a.dslVersion) == rule.holds(b.dslVersion));

  static bool _sameDefinition(ChannelConfig a, ChannelConfig b) =>
      identical(a, b) ||
      const DeepCollectionEquality().equals(a.toJson(), b.toJson());

  /// Starts those of [channelIds] that start on their own (`autoStart`) and
  /// have no run. None is waited for: each reports its own failure.
  void startDeclared(Iterable<String> channelIds) =>
      unawaited(_startOnTheirOwn(channelIds));

  Future<void> _startOnTheirOwn(Iterable<String> channelIds) => Future.wait([
        for (final id in channelIds.toList())
          if ((_channelConfigs[id]?.autoStart ?? false) && !isRunning(id))
            _startOnItsOwn(id),
      ]);

  /// A channel that cannot start has said so through [onError].
  Future<void> _startOnItsOwn(String channelId) async {
    _restartCounts[channelId] = 0;
    try {
      await _begin(channelId);
    } on Object catch (error) {
      _logger.warning('Channel $channelId did not start: $error');
    }
  }

  /// Releases the channels [owner] declared with `autoDispose` (08 §8.6.5).
  /// Those of another page, and those it declared to outlive it, stay.
  Future<void> releaseDeclaredBy(Object owner) {
    final ids = _autoDisposeChannels
        .where((id) => identical(_declarations[id]?.owner, owner))
        .toList();
    return Future.wait(ids.map((id) {
      final closed = disposeChannel(id);
      final standing = _standing[id];
      if (standing != null) {
        _declare(id, null);
        _register(id, standing);
        startDeclared([id]);
      }
      return closed;
    }));
  }

  /// Subscribe to channel data updates with a callback.
  ///
  /// Returns a [StreamSubscription] that can be used with [unsubscribe].
  StreamSubscription? subscribe(
      String channelName, void Function(dynamic data) onData) {
    final controller = _controllers[channelName];
    if (controller == null) return null;
    return controller.stream.listen(onData);
  }

  /// Unsubscribe a previously registered subscription.
  void unsubscribeListener(StreamSubscription subscription) {
    subscription.cancel();
  }

  /// Initialize and register a channel from config. A type nobody takes is
  /// refused by name and registers nothing.
  ///
  /// Idempotent: if a channel with the same id is already registered, the
  /// call is a no-op. Channels are connection-scoped by default
  /// (autoDispose: false), so a page re-mount that redeclares the same
  /// channel must preserve a live Timer/subscription rather than tear it
  /// down and recreate it without autoStart.
  Future<void> initChannel(String channelId, ChannelConfig config) async {
    if (_channels.containsKey(channelId)) {
      return;
    }
    _refuseUntaken(config.type);
    _register(channelId, config);
    if (config.autoStart) await _startOnItsOwn(channelId);
  }

  void _register(String channelId, ChannelConfig config) {
    _released.remove(channelId);
    _channelConfigs[channelId] = config;
    _setState(channelId, ChannelState.disconnected);
    _restartCounts[channelId] = 0;
    _channels[channelId] = _createChannel(channelId, config);

    // Track autoDispose flag (default true)
    if (config.autoDispose) {
      _autoDisposeChannels.add(channelId);
    } else {
      _autoDisposeChannels.remove(channelId);
    }

    // Parse flow control config if present
    final flowControlJson =
        config.params?['flowControl'] as Map<String, dynamic>?;
    if (flowControlJson != null) {
      final flowControl = FlowControlConfig.fromJson(flowControlJson);
      _flowControlConfigs[channelId] = flowControl;

      if (flowControl.inbound != null) {
        _inboundChannelRateLimiters[channelId] =
            ChannelRateLimiter(flowControl.inbound!);
      }
      if (flowControl.outbound != null) {
        _outboundChannelRateLimiters[channelId] =
            ChannelRateLimiter(flowControl.outbound!);
      }
    }

    // Initialize sequence counter for message protocol
    _sequenceCounters[channelId] = 0;

    // Create stream controller for this channel
    _controllers[channelId] = StreamController<dynamic>.broadcast();
  }

  /// Begins a run of [channelId] on a transport made from its definition as
  /// it resolves now: a binding in its parameters is read at every start.
  Future<ChannelRefused?> _begin(String channelId) {
    final before = _channels[channelId]!;
    final written = _channelConfigs[channelId]!;
    final params = written.params;
    final config = params == null || paramsSource == null
        ? written
        : written.withParams(paramsSource!(channelId, params));
    // What a run that an error ended left behind is let go, so the stream
    // is listened to once.
    if (_subscriptions.containsKey(channelId)) {
      unawaited(_release(channelId, before));
    }
    _running[channelId] = config;
    _enter(channelId, config);
    final channel = _channels[channelId] = _createChannel(channelId, config);
    return _startChannel(channelId, channel, _controllers[channelId]!);
  }

  /// Dispose and fully remove a channel by ID.
  Future<void> disposeChannel(String channelId) async {
    final controller = _controllers.remove(channelId);
    final closed = stopChannel(channelId);
    if (_channels.remove(channelId) != null) _released.add(channelId);
    _setState(channelId, ChannelState.stopped);
    _declarations.remove(channelId);
    _channelConfigs.remove(channelId);
    _channelData.remove(channelId);
    _lastErrors.remove(channelId);
    _runCallbacks.remove(channelId);
    _pendingCallbacks.remove(channelId);
    _lastMessages.remove(channelId);
    _stops.remove(channelId);
    _restartCounts.remove(channelId);
    _autoDisposeChannels.remove(channelId);
    _flowControlConfigs.remove(channelId);
    _inboundChannelRateLimiters.remove(channelId)?.dispose();
    _outboundChannelRateLimiters.remove(channelId)?.dispose();
    _sequenceCounters.remove(channelId);
    try {
      await closed;
    } on Object catch (error) {
      _logger.warning('Channel $channelId did not close: $error');
    }
    await controller?.close();
  }

  /// Dispose all channels that have autoDispose enabled, whoever declared
  /// them. A page that leaves releases its own ([releaseDeclaredBy]).
  Future<void> disposeAutoChannels() async {
    final toDispose = _autoDisposeChannels.toList();
    _logger.debug('Auto-disposing channels: $toDispose');
    // All end as this is called; one slow to close keeps none open.
    await Future.wait(toDispose.map(disposeChannel));
  }

  /// Start a channel. A channel the host refuses or has no part for is not
  /// started: it stays `disconnected`, [onError] receives a
  /// [ChannelRefused], and the same refusal is the answer here.
  ///
  /// A channel that is running ([isRunning]) is left as it is: its
  /// transport is open once and its stream is listened to once, so a second
  /// start opens nothing, announces nothing and answers as the first did.
  Future<ChannelRefused?> startChannel(String channelId) async {
    if (!_channels.containsKey(channelId)) {
      throw StateError('Channel not found: $channelId');
    }

    if (isRunning(channelId)) {
      _surfaces.remove(channelId);
      _pendingCallbacks.remove(channelId);
      return _starting[channelId];
    }

    // A start that was asked for begins with the whole restart allowance.
    _restartCounts[channelId] = 0;
    _asked.add(channelId);
    try {
      return await _begin(channelId);
    } finally {
      _asked.remove(channelId);
    }
  }

  final Set<String> _asked = {};

  /// Whether the start of [channelId] under way answers to a caller: its
  /// failure is then the caller's to report.
  bool isAskedFor(String channelId) => _asked.contains(channelId);

  /// Whether [channelId] has a run: it is being opened, is open and
  /// listened to, or waits for its automatic restart. A channel an error
  /// left `disconnected` or `failed` has none, so a start opens it afresh.
  bool isRunning(String channelId) =>
      _starting.containsKey(channelId) ||
      _restartTimers.containsKey(channelId) ||
      (_subscriptions.containsKey(channelId) &&
          _isLive(_channelStates[channelId]));

  static bool _isLive(ChannelState? state) =>
      state == ChannelState.connecting ||
      state == ChannelState.connected ||
      state == ChannelState.reconnecting;

  /// Notes where the next start of [channelId] comes from: the [scope] it
  /// was asked for in and the [surface] the person acted on, so the host can
  /// ask them there. Whether the channel may start is the host's answer when
  /// it starts.
  ///
  /// A channel that is running keeps what its run was started from.
  void startsFrom(String channelId,
      {DocumentScope? scope, BuildContext? surface}) {
    if (!_channelConfigs.containsKey(channelId) || isRunning(channelId)) {
      return;
    }
    if (surface == null) {
      _surfaces.remove(channelId);
    } else {
      _surfaces[channelId] = surface;
    }
    if (scope == null) {
      _callers.remove(channelId);
    } else {
      _callers[channelId] = scope;
    }
  }

  final Map<String, _RunCallbacks> _runCallbacks = {};

  /// The callbacks of a start asked for while the channel is still closing.
  /// The run that is ending keeps its own until it has ended.
  final Map<String, _RunCallbacks> _pendingCallbacks = {};

  /// The `id` of the action that started each run, which a `cancel` action
  /// names (04 §4.15).
  final Map<String, String> _runNames = {};

  /// Notes the [name] a `cancel` action ends the run of [channelId] by.
  void nameRun(String channelId, String name) => _runNames[channelId] = name;

  /// Runs a callback of a definition, in the scope the channel was declared
  /// in. Set by the runtime.
  void Function(String channelId, Map<String, dynamic> action,
      Map<String, dynamic> variables)? callbackScope;

  /// Runs the callbacks [name] of [channelId], the definition's first, each
  /// in its own scope: the definition's in the one it was declared in, the
  /// starting action's in the one that action ran in. [variables] is asked
  /// for once and only where there is a callback to read it.
  void dispatch(String channelId, String name,
      Map<String, dynamic> Function() variables) {
    final defined = _definedCallback(channelId, name);
    final run = _runCallbacks[channelId];
    final written = run?.actions[name];
    if (defined == null && written == null) return;
    final scope = variables();
    void byDefinition(Map<String, dynamic> action, Map<String, dynamic> scope) =>
        callbackScope?.call(channelId, action, scope);
    if (defined != null) byDefinition(defined, scope);
    if (written != null) (run!.scope ?? byDefinition)(written, scope);
  }

  static Map<String, dynamic>? _callbackOf(Object? raw) =>
      ChannelConfig.callbackOf(raw);

  /// Notes the callbacks the action starting [channelId] wrote (08 §8.6.4):
  /// for the run it starts they are called after the definition's of the
  /// same name. `onError` is left out until the start has succeeded
  /// ([startedWith]): a start that fails is the action's own failure and is
  /// reported once, through the action.
  ///
  /// The callbacks belong to the run the action starts, so this is called
  /// only for an action that starts one: a channel that is running keeps
  /// the callbacks of the action that started it.
  ///
  /// [scope] runs them where the action ran: its page, its list item, its
  /// embedded view.
  void startsWith(String channelId, Map<String, dynamic> action,
      {ChannelCallbackScope? scope}) {
    if (!_channelConfigs.containsKey(channelId)) return;
    final written = <String, Map<String, dynamic>>{};
    void take(String name, Object? value) {
      final callback = _callbackOf(value);
      if (callback != null) written[name] = callback;
    }

    take('onMessage', action['onMessage'] ?? action['onData']);
    take('onConnect', action['onConnect']);
    take('onDisconnect', action['onDisconnect']);
    if (_closing.containsKey(channelId)) {
      _pendingCallbacks[channelId] = _RunCallbacks(written, scope);
    } else {
      _runCallbacks[channelId] = _RunCallbacks(written, scope);
    }
  }

  /// Notes the `onError` the action that started [channelId] wrote, once
  /// the start has succeeded.
  void startedWith(String channelId, Map<String, dynamic> action) {
    final onError = _callbackOf(action['onError']);
    if (onError != null && _channelConfigs.containsKey(channelId)) {
      (_runCallbacks[channelId] ??= _RunCallbacks({}, null))
          .actions['onError'] = onError;
    }
  }

  /// Names the run [channelId] is in: it changes when the channel is
  /// stopped, so what belongs to one run is not given to the next.
  int runOf(String channelId) => _stops[channelId] ?? 0;

  /// The callbacks [name] (`onMessage`, `onError`, `onConnect`,
  /// `onDisconnect`) of [channelId] for its current run: the definition's,
  /// then the one the starting action wrote.
  List<Map<String, dynamic>> callbacksOf(String channelId, String name) {
    final defined = _definedCallback(channelId, name);
    final written = _runCallbacks[channelId]?.actions[name];
    return [if (defined != null) defined, if (written != null) written];
  }

  Map<String, dynamic>? _definedCallback(String channelId, String name) {
    final config = _channelConfigs[channelId];
    return switch (name) {
      'onMessage' => config?.onMessage,
      'onError' => config?.onError,
      'onConnect' => config?.onConnect,
      'onDisconnect' => config?.onDisconnect,
      _ => null,
    };
  }

  /// The envelope of 08 §8.6.7 a callback reads as `event`.
  static Map<String, dynamic> _envelope(ChannelMessage message) => {
        'type': 'channel.${message.type.name}',
        'id': message.id,
        'channel': message.channel,
        'direction':
            message.direction == ChannelMessageDirection.clientToServer
                ? 'client-to-server'
                : 'server-to-client',
        'payload': message.payload,
        'timestamp': message.timestamp.toUtc().toIso8601String(),
        'sequence': message.sequence,
      };

  /// The envelope of the latest message of [channelId] (08 §8.6.6), or
  /// null before any arrived.
  Map<String, dynamic>? lastMessageOf(String channelId) =>
      _lastMessages[channelId];

  final Map<String, Map<String, dynamic>> _lastErrors = {};

  /// The last error of [channelId] (08 §8.6.6): its `message` and, where it
  /// has one, its `code`. Null where the channel reported none.
  Map<String, dynamic>? lastErrorOf(String channelId) => _lastErrors[channelId];

  /// Keeps [error] as the last one [channelId] reported.
  void noteError(String channelId, Map<String, dynamic> error) {
    _lastErrors[channelId] = error;
    onChanged?.call();
  }

  /// Called when what `channels.<name>.*` reads of any channel changed: its
  /// state, its latest message or its last error (08 §8.6.6).
  void Function()? onChanged;

  void _setState(String channelId, ChannelState state) {
    if (_channelStates[channelId] == state) return;
    _channelStates[channelId] = state;
    onChanged?.call();
  }

  int _nextSequence(String channelId) {
    final sequence = _sequenceCounters[channelId] ?? 0;
    _sequenceCounters[channelId] = sequence + 1;
    return sequence;
  }

  /// The `channel.message` envelope (08 §8.6.7) that carries [data] on
  /// [channelId]: the one [data] arrived in, or one made for it when [data]
  /// did not arrive through the channel.
  Map<String, dynamic> envelopeOf(String channelId, Object? data) {
    final last = _lastMessages[channelId];
    if (last != null && identical(last['payload'], data)) return last;
    return _envelope(ChannelMessage.inbound(channelId, data,
        sequence: _nextSequence(channelId)));
  }

  /// A `channel.control` envelope (08 §8.6.7) for a change of the state of
  /// [channelId]; its payload names the state the channel is in.
  Map<String, dynamic> controlEnvelope(String channelId) =>
      _envelope(ChannelMessage.inbound(
        channelId,
        <String, dynamic>{'state': getChannelState(channelId).name},
        sequence: _nextSequence(channelId),
        type: ChannelMessageType.control,
      ));

  /// A `channel.error` envelope (08 §8.6.7) for an error of [channelId];
  /// its payload is the error's [message] and, where it has one, [code].
  Map<String, dynamic> errorEnvelope(String channelId,
          {required String message, String? code}) =>
      _envelope(ChannelMessage.inbound(
        channelId,
        <String, dynamic>{'message': message, if (code != null) 'code': code},
        sequence: _nextSequence(channelId),
        type: ChannelMessageType.error,
      ));

  /// The channels whose connection was reported and whose disconnect was
  /// not yet: each connection has one disconnect, however many things end
  /// it, and a channel that never connected has none.
  final Set<String> _announced = {};

  void _connected(String channelId) {
    _announced.add(channelId);
    _setState(channelId, ChannelState.connected);
    _logger.debug('Channel started: $channelId');
    onConnect?.call(channelId);
  }

  /// Moves [channelId] to [state], where it is connected no more, and
  /// reports the disconnect (08 §8.6.4) of the connection it had.
  void _ended(String channelId, ChannelState state) {
    _setState(channelId, state);
    if (_announced.remove(channelId)) onDisconnect?.call(channelId);
  }

  /// Brings the state of [channelId] to that of its transport: connected,
  /// `reconnecting` while the transport tries again on its own, else
  /// `disconnected`.
  void _follow(String channelId, Channel channel) {
    if (!identical(_channels[channelId], channel) ||
        !_subscriptions.containsKey(channelId)) {
      return;
    }
    final state = _channelStates[channelId];
    if (channel.isActive) {
      if (state != ChannelState.connected) _connected(channelId);
      return;
    }
    if (channel is! WebSocketChannel) return;
    final now = channel.isRetrying
        ? ChannelState.reconnecting
        : ChannelState.disconnected;
    if (state != now) _ended(channelId, now);
  }

  void _report(String channelId, ChannelRefused refused) {
    _setState(channelId, ChannelState.disconnected);
    _logger.warning('Channel $channelId not started: ${refused.message}');
    onError?.call(channelId, refused);
  }

  /// Lets go of the run of [channelId]: its subscription ends at once, so
  /// it delivers nothing more, and its transport is closed after any
  /// closing already under way. The closing is on record until it is done.
  Future<void> _close(String channelId, Channel? channel) {
    final before = _closing[channelId];
    final done = Completer<void>();
    _closing[channelId] = done.future;
    final cancelled = _subscriptions.remove(channelId)?.cancel();

    Future<void> close() async {
      try {
        await before;
        await cancelled;
        await channel?.stop();
      } finally {
        if (identical(_closing[channelId], done.future)) {
          _closing.remove(channelId);
        }
        done.complete();
      }
    }

    return close();
  }

  /// Stop a channel.
  ///
  /// It is stopped as this is called: `getChannelState` and every
  /// `{{channels.*.state}}` binding report `disconnected` and the
  /// disconnect is reported, whatever its transport takes to close or
  /// whether it closes at all; what is awaited is the transport. The
  /// restart the channel waits for after an error is cancelled and a start
  /// still being opened gives up, so a stopped channel stays stopped. The
  /// run's callbacks end once its disconnect is reported.
  Future<void> stopChannel(String channelId) {
    _surfaces.remove(channelId);
    _callers.remove(channelId);
    _live.remove(channelId)?.done();
    _runNames.remove(channelId);
    _running.remove(channelId);
    _restartTimers.remove(channelId)?.cancel();
    final channel = _channels[channelId];
    if (channel == null) return Future<void>.value();
    _stops[channelId] = (_stops[channelId] ?? 0) + 1;
    // A start still being opened belongs to the run that ends here. The
    // next run has a transport of its own, so what the host answers late to
    // the old one reaches nothing of it.
    _starting.remove(channelId);
    _pendingCallbacks.remove(channelId);
    final config = _channelConfigs[channelId];
    if (config != null) _channels[channelId] = _createChannel(channelId, config);
    final closed = _close(channelId, channel);
    // A start asked for by what hears of the disconnect is a new run, which
    // waits for the closing and brings its own callbacks.
    final run = _runCallbacks[channelId];
    _ended(channelId, ChannelState.disconnected);
    if (identical(_runCallbacks[channelId], run)) {
      _runCallbacks.remove(channelId);
    }
    return closed;
  }

  /// Lets go of the run of [channelId] an error ended, so nothing is
  /// delivered twice by the run that follows.
  Future<void> _release(String channelId, Channel channel) =>
      _close(channelId, channel).then<void>((_) {}, onError: (Object error) {
        _logger.warning('Channel $channelId did not close: $error');
      });

  /// Get stream for a channel
  Stream<dynamic>? getStream(String channelId) {
    return _controllers[channelId]?.stream;
  }

  /// Check if a channel exists
  bool hasChannel(String channelId) {
    return _channels.containsKey(channelId);
  }

  /// The channel that [path], the steps below `channels`, begins with, the
  /// manager that holds it, and the steps left over. The longest name wins:
  /// a name may itself hold dots. Null where no channel is named, here or in
  /// a document around this one.
  (ChannelManager, String, List<String>)? namedBy(List<String> path) {
    for (var taken = path.length; taken > 0; taken--) {
      final name = path.take(taken).join('.');
      if (_channels.containsKey(name) || _released.contains(name)) {
        return (this, name, path.sublist(taken));
      }
    }
    return enclosing?.namedBy(path);
  }

  /// The manager that holds the channel [channelId]: this one, or that of a
  /// document around this one. Null where none does.
  ChannelManager? holderOf(String channelId) => hasChannel(channelId)
      ? this
      : enclosing?.holderOf(channelId);

  /// Get all channel IDs
  List<String> get channelIds => _channels.keys.toList();

  /// Restart a channel: its run ends, with its disconnect, and a new one
  /// begins under the same callbacks once the transport is closed. A stop
  /// asked for meanwhile wins.
  Future<void> restartChannel(String channelId) async {
    if (!_channels.containsKey(channelId)) {
      throw StateError('Channel not found: $channelId');
    }

    _logger.debug('Restarting channel: $channelId');
    final callbacks = _runCallbacks[channelId];
    final caller = _callers[channelId];
    final name = _runNames[channelId];
    unawaited(stopChannel(channelId).then<void>((_) {},
        onError: (Object error) {
      _logger.warning('Channel $channelId did not close: $error');
    }));
    // What heard of the disconnect may have started the channel itself.
    if (isRunning(channelId)) return;
    if (callbacks != null) _pendingCallbacks[channelId] = callbacks;
    if (caller != null) _callers[channelId] = caller;
    if (name != null) _runNames[channelId] = name;
    _setState(channelId, ChannelState.reconnecting);
    await startChannel(channelId);
  }

  /// Send data to a channel (for bidirectional channels like WebSocket)
  Future<void> sendToChannel(String channelId, dynamic data) async {
    final channel = _channels[channelId];
    if (channel == null) {
      throw StateError('Channel not found: $channelId');
    }

    // Apply outbound rate limiting if configured
    final outboundLimiter = _outboundChannelRateLimiters[channelId];
    if (outboundLimiter != null && !outboundLimiter.tryEmit(data)) {
      _logger.debug('Channel $channelId outbound rate limit exceeded');
      return;
    }

    final config = _channelConfigs[channelId];

    // Wrap in ChannelMessage protocol
    final seq = _sequenceCounters[channelId] ?? 0;
    _sequenceCounters[channelId] = seq + 1;
    final message = ChannelMessage.outbound(channelId, data, sequence: seq);

    if (channel is WebSocketChannel) {
      channel.send(message.payload);
    } else {
      // Reported, not logged-and-forgotten. A document calling `channel.send`
      // on an inbound-only channel used to get a success it could not tell
      // apart from a delivered message, so the send simply vanished.
      throw UnsupportedError(
        'Channel "$channelId" (${config?.type ?? channel.runtimeType}) does '
        'not send: it is an inbound stream, so "$data" was not delivered.',
      );
    }
  }

  /// Get the current state of a channel
  ChannelState getChannelState(String channelId) {
    return _channelStates[channelId] ?? ChannelState.disconnected;
  }

  /// Toggle a channel on or off
  Future<ChannelRefused?> toggleChannel(String channelId) async {
    final channel = _channels[channelId];
    if (channel == null) {
      throw StateError('Channel not found: $channelId');
    }

    // A channel with a run is turned off — a socket still dialling and a
    // channel waiting for its restart included. One without is turned on.
    if (isRunning(channelId)) {
      await stopChannel(channelId);
      return null;
    }
    return startChannel(channelId);
  }

  /// Check if a channel is currently active
  bool isActive(String channelId) {
    final channel = _channels[channelId];
    return channel?.isActive ?? false;
  }

  /// Get data associated with a channel
  ///
  /// If [key] is provided, returns the value for that key from the channel data.
  /// Otherwise returns the full channel data map including latest data values.
  Map<String, dynamic>? getChannelData(String channelId, [String? key]) {
    if (!_channels.containsKey(channelId)) return null;

    final result = <String, dynamic>{
      'id': channelId,
      'active': isActive(channelId),
      'state': getChannelState(channelId).name,
      'hasSubscription': _subscriptions.containsKey(channelId),
    };

    // Include stored channel data values for binding resolution
    final data = _channelData[channelId];
    if (data is Map<String, dynamic>) {
      result.addAll(data);
    } else if (data != null) {
      result['value'] = data;
    }

    if (key != null) {
      final value = result[key];
      if (value == null) return null;
      return {key: value};
    }

    return result;
  }

  /// Dispose all channels
  Future<void> dispose() async {
    _parent?._embedded.remove(this);
    await Future.wait([
      for (final manager in _embedded.toList()) manager.dispose(),
      ..._channels.keys.toList().map(disposeChannel),
    ]);
  }

  // A parameter that was a binding arrives as the state holds it: a number
  // may be written as text, and a whole number as a double.
  static String? _text(Object? value) => value?.toString();

  static int? _whole(Object? value) => value is num
      ? value.toInt()
      : value is String
          ? num.tryParse(value)?.toInt()
          : null;

  static bool? _flag(Object? value) => value is bool
      ? value
      : value == 'true'
          ? true
          : value == 'false'
              ? false
              : null;

  static List<String>? _texts(Object? value) =>
      value is List ? [for (final entry in value) '$entry'] : null;

  /// Create a channel based on type
  Channel _createChannel(String channelId, ChannelConfig config) {
    Future<HostStream<T>> opened<P extends Object, T>(
            P? part,
            Future<HostStream<T>> Function(P part, HostRequest request)
                start) =>
        _gate.open(_operation(channelId, config), part, start,
            within: _live[channelId]);

    switch (config.type) {
      case 'client.watchFile':
        return FileWatchChannel(
          path: _text(config.params?['path']) ?? '',
          open: () => opened(capabilitiesSource().files,
              (FilePort files, request) => files.watch(request)),
        );

      case 'client.watchDirectory':
        final recursive = _flag(config.params?['recursive']) ?? false;
        return DirectoryWatchChannel(
          path: _text(config.params?['path']) ?? '',
          recursive: recursive,
          open: () => opened(
              capabilitiesSource().files,
              (FilePort files, request) =>
                  files.watch(request, recursive: recursive)),
        );

      case 'client.poll':
        return PollChannel(
          interval: _whole(config.params?['interval']) ?? 5000,
          action: ChannelConfig.callbackOf(config.params?['action']),
        );

      case 'client.systemMonitor':
        final metrics =
            _texts(config.params?['metrics']) ?? const ['memory'];
        final interval = _whole(config.params?['interval']) ?? 5000;
        return SystemMonitorChannel(
          metrics: metrics,
          interval: interval,
          open: () => opened(
              capabilitiesSource().deviceFacts,
              (DeviceFactsPort facts, request) => facts.monitor(
                  request, metrics, Duration(milliseconds: interval))),
        );

      case 'client.mcpStream':
        // The source is looked up when the channel starts, not here: a host
        // may register one at any time. With none by then
        // McpStreamChannel.start throws a StateError naming the uri.
        final args = config.params?['params'];
        return McpStreamChannel(
          uri: _text(config.params?['uri']) ?? '',
          params: args is Map ? Map<String, dynamic>.from(args) : const {},
          open: (uri, p) => streamSourceResolver?.call(uri, p),
        );

      case 'client.websocket':
        final protocols = _texts(config.params?['protocols']);
        final written = config.params?['headers'];
        final headers = written is Map
            ? written.map((k, v) => MapEntry('$k', '$v'))
            : null;
        return WebSocketChannel(
          url: _text(config.params?['url']) ?? '',
          protocols: protocols,
          headers: headers,
          open: () => _gate.call(
              _operation(channelId, config),
              capabilitiesSource().sockets,
              (SocketPort sockets, request) => sockets.open(request,
                  protocols: protocols, headers: headers),
              within: _live[channelId]),
          // The restart policy of the lifecycle is the only one (08 §8.6.5).
          autoReconnect: !holds(DslRule.restartAsDeclared, channelId) &&
              (_flag(config.params?['autoReconnect']) ?? true),
          maxReconnectAttempts:
              _whole(config.params?['maxReconnectAttempts']) ?? 5,
          reconnectDelay: _whole(config.params?['reconnectDelay']) ?? 1000,
          heartbeatInterval: _whole(config.params?['heartbeatInterval']),
          heartbeatTimeout: _whole(config.params?['heartbeatTimeout']),
          heartbeatMessage: _text(config.params?['heartbeatMessage']),
        );

      default:
        // A type the DSL does not define is the host's to take; one it does
        // not take fails its own start and keeps nothing else from working.
        return HostStreamChannel<Object?>(
          open: () => opened<Object, Object?>(
              null, (_, request) => throw StateError('no part')),
        );
    }
  }

  /// [events] of [channelId] as the payloads a document reads: JSON values,
  /// as every payload is.
  Stream<dynamic> _payloads(
      String channelId, ChannelConfig config, Stream<dynamic> events) {
    final selects = holds(DslRule.watchSelection, channelId);
    final typed = holds(DslRule.channelPayloads, channelId);
    final wanted = _texts(config.params?['events']);
    final written = _text(config.params?['pattern']);
    final pattern = written == null ||
            written.isEmpty ||
            config.type != 'client.watchDirectory'
        ? null
        : PathPattern(written);
    final root = _text(config.params?['path']) ?? '';

    // `events` and `pattern` name what is reported (08 §8.6.2).
    bool isReported(String type, String path) {
      if (!selects) return true;
      if (wanted != null &&
          wanted.isNotEmpty &&
          !wanted.any((word) => _changes[word]?.contains(type) ?? false)) {
        return false;
      }
      if (pattern == null) return true;
      // A pattern with a separator is read from the watched directory, one
      // without against the name.
      final inner = path.startsWith(root) ? path.substring(root.length) : path;
      final relative = inner.replaceFirst(RegExp(r'^[/\\]+'), '');
      return pattern.matches(relative) ||
          (!written!.contains('/') &&
              pattern.matches(relative.split(RegExp(r'[/\\]')).last));
    }

    Iterable<dynamic> change(
        String type, String path, Map<String, dynamic> json) {
      if (!isReported(type, path)) return const [];
      // An earlier document knows a rename as a modification.
      if (type == 'renamed' && !typed) json['type'] = 'modified';
      return [json];
    }

    return events.expand((event) {
      if (event is FileWatchEvent) {
        return change(event.type.name, event.path, event.toJson());
      }
      if (event is DirectoryWatchEvent) {
        return change(event.type.name, event.path, event.toJson());
      }
      if (event is SystemMetrics) {
        if (!typed) return [event.toJson()];
        final metrics = _texts(config.params?['metrics']) ??
            SystemMonitorChannel.defaultMetrics;
        return [
          {
            for (final entry in event.data.entries)
              if (metrics.contains(entry.key)) entry.key: entry.value,
          },
        ];
      }
      if (event is PollEvent) {
        final tick = event.toJson();
        if (typed) tick.remove('action');
        return [tick];
      }
      if (config.type == 'client.websocket' && typed) {
        return _frame(event);
      }
      return [event];
    });
  }

  /// The words of `events[]`, and the changes each stands for.
  static const Map<String, Set<String>> _changes = {
    'change': {'created', 'modified'},
    'rename': {'renamed'},
    'delete': {'deleted'},
    'create': {'created'},
    'modify': {'modified'},
    'move': {'renamed'},
    'created': {'created'},
    'modified': {'modified'},
    'renamed': {'renamed'},
    'deleted': {'deleted'},
  };

  /// What a socket delivered as a document that declares 1.5 reads it: the
  /// frame itself, or the `payload` of a frame that is an envelope of
  /// 08 §8.6.7. Word of the connection is the state's and the control
  /// callbacks', not a message.
  static Iterable<dynamic> _frame(dynamic event) {
    if (event is! Map || event['type'] != 'message') return const [];
    final data = event['data'];
    if (data is Map &&
        data.containsKey('payload') &&
        const {'channel.message', 'channel.control', 'channel.error'}
            .contains(data['type'])) {
      return [data['payload']];
    }
    return [data];
  }

  /// Build a [BackpressureController] from a backpressure config map.
  ///
  /// Reads `overflowStrategy`, `bufferSize`, and `windowMs` (or `highWaterMark`
  /// as an alias for bufferSize) from the config map.
  BackpressureController? _buildBackpressureController(
      Map<String, dynamic>? bpConfig) {
    if (bpConfig == null) return null;

    final strategyStr = bpConfig['overflowStrategy'] as String? ??
        bpConfig['strategy'] as String?;
    if (strategyStr == null) return null;

    final BackpressureStrategy strategy;
    switch (strategyStr) {
      case 'drop':
        strategy = BackpressureStrategy.drop;
        break;
      case 'latest':
        strategy = BackpressureStrategy.latest;
        break;
      case 'throttle':
        strategy = BackpressureStrategy.throttle;
        break;
      case 'debounce':
        strategy = BackpressureStrategy.debounce;
        break;
      case 'buffer':
      default:
        strategy = BackpressureStrategy.buffer;
    }

    // highWaterMark is treated as bufferSize
    final bufferSize = bpConfig['bufferSize'] as int? ??
        bpConfig['highWaterMark'] as int? ??
        100;
    final windowMs = bpConfig['windowMs'] as int? ?? 100;

    return BackpressureController(
      strategy: strategy,
      bufferSize: bufferSize,
      windowMs: windowMs,
    );
  }

  /// Start a channel and begin listening. The start is on record while it
  /// is being opened, so a second one joins it.
  Future<ChannelRefused?> _startChannel(
    String channelId,
    Channel channel,
    StreamController<dynamic> controller,
  ) {
    final start = _open(channelId, channel, controller);
    _starting[channelId] = start;
    return start.whenComplete(() {
      if (identical(_starting[channelId], start)) _starting.remove(channelId);
    });
  }

  Future<ChannelRefused?> _open(
    String channelId,
    Channel created,
    StreamController<dynamic> controller,
  ) async {
    var channel = created;
    final stops = _stops[channelId] ?? 0;
    // Whether a stop or a disposal overtook this start while it waited.
    bool overtaken() =>
        !identical(_channels[channelId], channel) ||
        (_stops[channelId] ?? 0) != stops;

    try {
      // The transport is closed before it is opened again.
      for (var closing = _closing[channelId];
          closing != null;
          closing = _closing[channelId]) {
        try {
          await closing;
        } on Object catch (_) {
          // The stop reports its own failure to whoever asked for it.
        }
        if (identical(_closing[channelId], closing)) {
          _closing.remove(channelId);
        }
      }
      if (overtaken()) return null;
      final pending = _pendingCallbacks.remove(channelId);
      if (pending != null) _runCallbacks[channelId] = pending;

      _setState(channelId, ChannelState.connecting);

      final config = _running[channelId] ?? _channelConfigs[channelId]!;
      try {
        // A host may take a type whole; what it leaves goes to the parts.
        final taken = await _gate.takeChannel(_operation(channelId, config),
            within: _live[channelId]);
        if (overtaken()) {
          if (taken != null) await hostClosed(taken.close());
          return null;
        }
        if (taken != null) {
          channel = _channels[channelId] =
              HostStreamChannel<Object?>(open: () async => taken);
        }
        await channel.start();
      } on HostError catch (error) {
        // The run it was opened for is over.
        if (error.isWithdrawn) return null;
        if (!error.isRefusal) rethrow;
        final refused = ChannelRefused(error.message, code: error.code);
        if (!overtaken()) _report(channelId, refused);
        return refused;
      } finally {
        // The surface describes this start alone, whether or not the start
        // came to build its request.
        if (!overtaken()) _surfaces.remove(channelId);
      }

      // A stop that came while the transport was opening wins.
      if (overtaken()) {
        await channel.stop();
        return null;
      }

      // A channel that is still dialling (a socket whose peer is not there
      // yet) is not connected: it is announced when it is.
      if (channel.isActive) {
        _connected(channelId);
      } else {
        _setState(channelId, ChannelState.reconnecting);
      }

      // Apply backpressure if configured
      final payloads = _payloads(channelId, config, channel.stream);
      final bpController = _buildBackpressureController(config.backpressure);
      Stream<dynamic> dataStream =
          bpController != null ? bpController.apply(payloads) : payloads;

      // Apply inbound rate limiting if configured
      final inboundLimiter = _inboundChannelRateLimiters[channelId];
      if (inboundLimiter != null) {
        dataStream = inboundLimiter.applyToStream(dataStream);
      }

      final subscription = dataStream.listen(
        (data) {
          _follow(channelId, channel);
          // A channel that delivers is working: `maxRestarts` caps the
          // restarts in a row that brought nothing, so a connection that
          // drops now and then over a long session keeps its allowance.
          // Word of a lost connection is not a delivery.
          if (channel.isActive) _restartCounts[channelId] = 0;

          // Wrap raw data in ChannelMessage protocol
          final message = ChannelMessage.inbound(
            channelId,
            data,
            sequence: _nextSequence(channelId),
          );

          // Store payload for binding resolution (backward compatible)
          _lastMessages[channelId] = _envelope(message);
          _channelData[channelId] = message.payload;
          onChanged?.call();
          controller.add(message.payload);
          onData?.call(channelId, message.payload);
        },
        onError: (Object error) =>
            _errored(channelId, channel, controller, error),
        onDone: () => _finished(channelId, channel),
      );

      _subscriptions[channelId] = subscription;
      if (channel is WebSocketChannel) {
        channel.onStateChanged = () => _follow(channelId, channel);
      }
      return null;
    } catch (e) {
      // A start that was stopped has no failure to report.
      if (overtaken()) return null;
      _setState(channelId, ChannelState.failed);
      onError?.call(channelId, e);
      // A first start that fails is an error of the channel as a later one
      // is (08 §8.6.5). What heard of it may have stopped the channel.
      if (!overtaken() && _restartsOnError(channelId)) {
        _scheduleRestart(channelId, channel, controller);
      }
      rethrow;
    }
  }

  bool _restartsOnError(String channelId) =>
      _flag((_running[channelId] ?? _channelConfigs[channelId])
          ?.params?['restartOnError']) ??
      false;

  /// The stream of a channel ended without an error: the channel is
  /// `disconnected` and says so. It is not restarted, for nothing failed.
  void _finished(String channelId, Channel channel) {
    if (!identical(_channels[channelId], channel) ||
        !_subscriptions.containsKey(channelId)) {
      return;
    }
    unawaited(_release(channelId, channel));
    _ended(channelId, ChannelState.disconnected);
  }

  /// An error of a running channel: it is reported, the channel is
  /// `disconnected` and says so (08 §8.6.4), and it is restarted where the
  /// document asked for that (08 §8.6.5). What the host declined is not
  /// retried, and reaches [onError] as the refusal it is.
  void _errored(
    String channelId,
    Channel channel,
    StreamController<dynamic> controller,
    Object error,
  ) {
    final refused = error is HostError && error.isRefusal
        ? ChannelRefused(error.message, code: error.code)
        : null;
    // What hears of the error may stop the channel, or start it anew: the
    // run this error belongs to is over then, and is not restarted.
    final stops = _stops[channelId] ?? 0;
    bool over() =>
        !identical(_channels[channelId], channel) ||
        (_stops[channelId] ?? 0) != stops;
    if (!controller.isClosed) controller.addError(error);
    onError?.call(channelId, refused ?? error);
    if (over()) return;
    // An attempt that failed while the transport goes on trying ends
    // nothing: the channel is still reconnecting.
    if (channel is WebSocketChannel && (channel.isRetrying || channel.isActive)) {
      _follow(channelId, channel);
      return;
    }
    _ended(channelId, ChannelState.disconnected);
    if (over()) return;

    if (refused == null && _restartsOnError(channelId)) {
      _scheduleRestart(channelId, channel, controller);
    }
  }

  /// Schedules the automatic restart of an errored channel (CH-03, CH-06),
  /// or ends the channel as `failed` once `maxRestarts` of them in a row
  /// brought nothing. Either way the errored run is let go first.
  void _scheduleRestart(
    String channelId,
    Channel channel,
    StreamController<dynamic> controller,
  ) {
    final params = (_running[channelId] ?? _channelConfigs[channelId])?.params;
    final maxRestarts = _whole(params?['maxRestarts']) ?? 3;
    final used = _restartCounts[channelId] ?? 0;
    unawaited(_release(channelId, channel));

    if (used >= maxRestarts) {
      _setState(channelId, ChannelState.failed);
      _logger.debug('Channel $channelId max restarts exceeded ($maxRestarts)');
      return;
    }

    _restartCounts[channelId] = used + 1;
    _setState(channelId, ChannelState.reconnecting);
    _logger.debug(
        'Channel $channelId error, restarting (${used + 1}/$maxRestarts)');

    final restartDelay = _whole(params?['restartDelay']) ?? 1000;
    final backoff = _text(params?['restartBackoff']) ?? 'fixed';
    final int delay;
    if (backoff == 'exponential') {
      delay = restartDelay * (1 << used);
    } else if (backoff == 'linear') {
      delay = restartDelay * (used + 1);
    } else {
      // 'fixed' (default per spec): constant delay
      delay = restartDelay;
    }

    final stops = _stops[channelId] ?? 0;
    _restartTimers[channelId]?.cancel();
    _restartTimers[channelId] = Timer(Duration(milliseconds: delay), () {
      _restartTimers.remove(channelId);
      unawaited(_restart(channelId, channel, stops));
    });
  }

  /// The restart an error scheduled. A start that fails here has reported
  /// itself through [onError], counts against `maxRestarts` and has
  /// scheduled the next restart, so the failure is never an unhandled error.
  Future<void> _restart(String channelId, Channel channel, int stops) async {
    if (!identical(_channels[channelId], channel) ||
        (_stops[channelId] ?? 0) != stops) {
      return;
    }
    try {
      await _begin(channelId);
    } on Object catch (error) {
      _logger.warning('Channel $channelId did not restart: $error');
    }
  }
}

/// The callbacks the action that started a run wrote, and what runs them.
class _RunCallbacks {
  _RunCallbacks(this.actions, this.scope);

  final Map<String, Map<String, dynamic>> actions;
  final ChannelCallbackScope? scope;
}

/// Why a channel was not started: the host refused it or has no part for it.
class ChannelRefused implements Exception {
  const ChannelRefused(this.message, {this.code = 'PERMISSION_DENIED'});

  /// The error code a document reads as `event.code`: the host's, or
  /// `UNSUPPORTED` where no part takes the channel.
  final String code;

  final String message;

  @override
  String toString() => '$code: $message';
}

/// Base class for channels
abstract class Channel {
  /// Start the channel
  Future<void> start();

  /// Stop the channel
  Future<void> stop();

  /// Get the data stream
  Stream<dynamic> get stream;

  /// Whether the channel is active
  bool get isActive;
}

/// Backpressure strategy for channel data flow control (CH-07)
enum BackpressureStrategy {
  /// Buffer events up to a limit, then drop oldest
  buffer,

  /// Drop new events when buffer is full
  drop,

  /// Only keep the latest event
  latest,

  /// Throttle events by time interval
  throttle,

  /// Debounce events by time interval
  debounce,
}

/// Controls backpressure for channel streams (CH-07)
///
/// Wraps a source stream and applies a backpressure strategy to prevent
/// overwhelming consumers when data arrives faster than it can be processed.
class BackpressureController {
  /// The backpressure strategy to apply
  final BackpressureStrategy strategy;

  /// Buffer size limit (for buffer/drop strategies)
  final int bufferSize;

  /// Time window in milliseconds (for throttle/debounce strategies)
  final int windowMs;

  BackpressureController({
    this.strategy = BackpressureStrategy.buffer,
    this.bufferSize = 100,
    this.windowMs = 100,
  });

  /// Apply backpressure to a source stream
  Stream<dynamic> apply(Stream<dynamic> source) {
    switch (strategy) {
      case BackpressureStrategy.buffer:
        return _applyBuffer(source);
      case BackpressureStrategy.drop:
        return _applyDrop(source);
      case BackpressureStrategy.latest:
        return _applyLatest(source);
      case BackpressureStrategy.throttle:
        return _applyThrottle(source);
      case BackpressureStrategy.debounce:
        return _applyDebounce(source);
    }
  }

  Stream<dynamic> _applyBuffer(Stream<dynamic> source) {
    final buffer = <dynamic>[];
    late StreamController<dynamic> controller;

    controller = StreamController<dynamic>.broadcast(
      onListen: () {
        source.listen(
          (data) {
            if (buffer.length >= bufferSize) {
              buffer.removeAt(0); // Drop oldest
            }
            buffer.add(data);
            controller.add(data);
          },
          onError: controller.addError,
          onDone: controller.close,
        );
      },
    );

    return controller.stream;
  }

  Stream<dynamic> _applyDrop(Stream<dynamic> source) {
    int count = 0;
    late StreamController<dynamic> controller;

    controller = StreamController<dynamic>.broadcast(
      onListen: () {
        source.listen(
          (data) {
            if (count < bufferSize) {
              count++;
              controller.add(data);
            }
            // Drop if buffer is full; count resets are handled externally
          },
          onError: controller.addError,
          onDone: controller.close,
        );
      },
    );

    return controller.stream;
  }

  Stream<dynamic> _applyLatest(Stream<dynamic> source) {
    late StreamController<dynamic> controller;
    bool scheduled = false;
    dynamic latest;

    controller = StreamController<dynamic>.broadcast(
      onListen: () {
        source.listen(
          (data) {
            latest = data;
            if (!scheduled) {
              scheduled = true;
              // Deferred to the next event-loop turn, not to a microtask.
              // Stream events are themselves delivered one per microtask, so a
              // microtask scheduled here always ran BEFORE the next event
              // arrived — nothing was ever collapsed and `latest` behaved
              // exactly like `buffer`. A document asking for "only the current
              // reading" was handed every reading instead.
              Timer.run(() {
                if (!scheduled) return;
                scheduled = false;
                controller.add(latest);
              });
            }
          },
          onError: controller.addError,
          onDone: () {
            // The last reading is the one the document asked for.
            if (scheduled) controller.add(latest);
            scheduled = false;
            controller.close();
          },
        );
      },
    );

    return controller.stream;
  }

  Stream<dynamic> _applyThrottle(Stream<dynamic> source) {
    late StreamController<dynamic> controller;
    DateTime? lastEmit;

    controller = StreamController<dynamic>.broadcast(
      onListen: () {
        source.listen(
          (data) {
            final now = DateTime.now();
            if (lastEmit == null ||
                now.difference(lastEmit!).inMilliseconds >= windowMs) {
              lastEmit = now;
              controller.add(data);
            }
          },
          onError: controller.addError,
          onDone: controller.close,
        );
      },
    );

    return controller.stream;
  }

  Stream<dynamic> _applyDebounce(Stream<dynamic> source) {
    late StreamController<dynamic> controller;
    Timer? debounceTimer;

    controller = StreamController<dynamic>.broadcast(
      onListen: () {
        source.listen(
          (data) {
            debounceTimer?.cancel();
            debounceTimer = Timer(
              Duration(milliseconds: windowMs),
              () => controller.add(data),
            );
          },
          onError: controller.addError,
          onDone: () {
            debounceTimer?.cancel();
            controller.close();
          },
        );
      },
    );

    return controller.stream;
  }
}

/// Ensures message ordering for channel streams (CH-08)
///
/// Reorders out-of-order messages based on a sequence number field
/// in the message data. Buffers messages that arrive out of order
/// and emits them once the expected sequence is available.
class MessageOrderer {
  /// The key in the message map that contains the sequence number
  final String sequenceKey;

  /// Maximum number of out-of-order messages to buffer
  final int maxBuffer;

  /// Timeout in milliseconds before flushing buffered messages regardless of order
  final int flushTimeoutMs;

  MessageOrderer({
    this.sequenceKey = 'seq',
    this.maxBuffer = 50,
    this.flushTimeoutMs = 5000,
  });

  /// Apply message ordering to a source stream
  ///
  /// Messages with a sequence number field are reordered.
  /// Messages without a sequence number are passed through immediately.
  Stream<dynamic> apply(Stream<dynamic> source) {
    int expectedSeq = 0;
    final buffer = <int, dynamic>{};
    Timer? flushTimer;
    late StreamController<dynamic> controller;

    void emitInOrder() {
      while (buffer.containsKey(expectedSeq)) {
        controller.add(buffer.remove(expectedSeq));
        expectedSeq++;
      }
    }

    void flushAll() {
      if (buffer.isEmpty) return;
      final keys = buffer.keys.toList()..sort();
      for (final key in keys) {
        controller.add(buffer.remove(key));
      }
      if (keys.isNotEmpty) {
        expectedSeq = keys.last + 1;
      }
    }

    void resetFlushTimer() {
      flushTimer?.cancel();
      if (buffer.isNotEmpty) {
        flushTimer = Timer(
          Duration(milliseconds: flushTimeoutMs),
          flushAll,
        );
      }
    }

    controller = StreamController<dynamic>.broadcast(
      onListen: () {
        source.listen(
          (data) {
            // If message has no sequence number, pass through
            if (data is! Map<String, dynamic> ||
                !data.containsKey(sequenceKey)) {
              controller.add(data);
              return;
            }

            final seq = data[sequenceKey] as int?;
            if (seq == null) {
              controller.add(data);
              return;
            }

            if (seq == expectedSeq) {
              controller.add(data);
              expectedSeq++;
              emitInOrder();
            } else if (seq > expectedSeq) {
              buffer[seq] = data;
              // Flush oldest if buffer exceeds limit
              if (buffer.length > maxBuffer) {
                flushAll();
              }
              resetFlushTimer();
            }
            // seq < expectedSeq means duplicate, drop it
          },
          onError: controller.addError,
          onDone: () {
            flushTimer?.cancel();
            flushAll();
            controller.close();
          },
        );
      },
      onCancel: () {
        flushTimer?.cancel();
      },
    );

    return controller.stream;
  }
}
