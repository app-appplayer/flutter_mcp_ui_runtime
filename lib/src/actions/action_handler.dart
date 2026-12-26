import 'dart:async'
    show Completer, Future, FutureOr, Timer, TimeoutException, unawaited;
import 'dart:convert' show jsonDecode;
import 'dart:math' show max, pow;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule, ActionDefinition,
        ActionTypes,
        IdentityPromotion,
        PermissionRules,
        PromotionOutcome;

import '../offline/action_conflict.dart';
import '../offline/action_queue.dart';
import '../offline/conflict_resolver.dart';
import '../offline/held_action.dart';
import '../offline/optimistic_change.dart';
import '../events/event_tree.dart';
import '../renderer/render_context.dart';
import '../resources/resource_set.dart';
import '../state/state_manager.dart' show StateManager;
import '../runtime/runtime_engine.dart' show RuntimeEngine;
import '../assets/asset_ref.dart';
import '../capabilities/media_registry.dart';
import '../capabilities/runtime_capabilities.dart';
import '../utils/mcp_logger.dart';
import '../services/dialog_service.dart';
import '../widgets/dialog/dialog_surface.dart';
import '../widgets/widget_factory.dart'
    show readAction, readBool, readNumber, readString;
import '../services/navigation_service.dart';
import '../core/constants/client_action_types.dart';
import '../client_actions/client_action_handler.dart';
import '../client_resources/client_resource_resolver.dart';
import '../client_actions/host_action.dart';
import '../host/document_scope.dart';
import '../host/host_gate.dart';
import '../host/host_parts.dart';
import '../host/live_runs.dart';
import '../host/built_in/built_in_policy.dart';
import '../plugins/plugin_hooks.dart';
import '../animations/animation_track.dart';
import '../routing/transition_route.dart';
import '../channels/channel_manager.dart';
import '../channels/channel_wiring.dart' show resolveBindings;
import '../models/state_protection.dart';
import '../models/ui_definition.dart' show PermissionsConfig;
import '../permissions/permission_manager.dart';
import '../permissions/trust_level.dart';
import '../entry/entry_session.dart';
import 'action_result.dart';
import 'dispatch_origin.dart';
import 'tool_call_signal.dart';

/// Handles action execution
/// A callback slot as one action.
///
/// `onSuccess` / `onError` take one action or a list of them; a list is a
/// `sequence`. This mirrors `readActions` / `readAction` in
/// `widget_factory.dart`, which every widget-side action slot already uses —
/// the callbacks were the one position still casting straight to a map, so a
/// list form ran nothing and reported nothing.
Map<String, dynamic>? _callbackOf(dynamic raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is List) {
    final actions =
        raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    if (actions.isEmpty) return null;
    if (actions.length == 1) return actions.first;
    return <String, dynamic>{'type': 'sequence', 'actions': actions};
  }
  return null;
}

class ActionHandler {
  final Map<String, ActionExecutor> _executors = {};

  /// Closes the application this runtime shows: the host's `onExit`. Each
  /// runtime has its own, so one opened over another closes itself alone.
  VoidCallback? onExit;

  /// Opens another application from this runtime: the host's `onOpenApp`.
  void Function(String? appId, String? route)? onOpenApp;

  /// Counts every change of a permission's status, across the permission
  /// managers a new declaration replaces, so what shows
  /// `{{permissions.<name>.status}}` can redraw (spec 08 §8.4.5).
  final ValueNotifier<int> permissionStatusRevision = ValueNotifier<int>(0);

  /// The host's capabilities, as the engine holds them.
  RuntimeCapabilities Function() capabilitiesSource =
      () => RuntimeCapabilities.none;

  PermissionPort? _followedPort;

  void _onPermissionPortChanged() => permissionStatusRevision.value++;

  /// The host's permission part. Its change signal is followed from the
  /// first read on, so a status that changes on the host's side redraws
  /// what shows it.
  PermissionPort? get permissionPort {
    final port = capabilitiesSource().permissions;
    if (!identical(port, _followedPort)) {
      _followedPort?.changes.removeListener(_onPermissionPortChanged);
      _followedPort = port;
      port?.changes.addListener(_onPermissionPortChanged);
    }
    return port;
  }

  ClientActionHandler _clientHandler = ClientActionHandler(null);

  /// Describes calls to the host for client actions and channels.
  ClientActionHandler get clientHandler => _clientHandler;

  /// The scope of the application this handler serves.
  DocumentScope get documentScope =>
      _clientHandler.documentScope(channelManager, resources);

  /// Ends the resource subscriptions actions made through the host's part.
  void releaseHeldResources() {
    final executor = _executors['resource'];
    if (executor is ResourceActionExecutor) executor.releaseHeld();
  }

  /// The resources the application declares (03 §3.5.6).
  ResourceSet? resources;

  /// Every resource set of this runtime: the application's, its pages' and
  /// those of what it embeds.
  final ResourceSets resourceSets = ResourceSets();

  /// Server identity the host gave this runtime; carried in every request
  /// to a host part.
  String? get serverId => _clientHandler.serverId;
  set serverId(String? value) => _clientHandler.serverId = value;

  /// The DSL version the application declares, carried in every request.
  String? get dslVersion => _clientHandler.dslVersion;
  set dslVersion(String? value) => _clientHandler.dslVersion = value;

  final Map<String, Function> _toolExecutors = {};

  /// What this runtime has under way (04 §4.15, 08 §8.7).
  final LiveRuns runs = LiveRuns();

  final MCPLogger _logger = MCPLogger('ActionHandler');

  ActionHandler() {
    _registerDefaultExecutors();
  }

  void _registerDefaultExecutors() {
    final toolExecutor = ToolActionExecutor();
    toolExecutor._toolExecutors =
        _toolExecutors; // Connect the tool executors map
    _executors['tool'] = toolExecutor;
    _executors['navigation'] = NavigationActionExecutor();
    _executors['state'] = StateActionExecutor();
    _executors['resource'] = ResourceActionExecutor();
    _executors['dialog'] = DialogActionExecutor();

    final batchExecutor = BatchActionExecutor();
    batchExecutor._actionHandler = this; // Connect the action handler
    _executors['batch'] = batchExecutor;

    final conditionalExecutor = ConditionalActionExecutor();
    conditionalExecutor._actionHandler = this; // Connect the action handler
    _executors['conditional'] = conditionalExecutor;
    _executors['increment'] =
        StateActionExecutor(); // Alias for state increment

    // v1.1 Client action executors
    final clientExecutor = ClientActionExecutorWrapper(_clientHandler);
    for (final actionType in ClientActionTypes.all) {
      _executors[actionType] = clientExecutor;
    }

    // v1.1 Channel action executors. Canonical dispatch uses the bare
    // subsystem key (`_executors['channel']`); the executor resolves the
    // sub-operation from `action['action']`. Dotted-flat
    // keys remain registered as legacy aliases for backward compatibility
    // only.
    final channelExecutor = ChannelActionExecutor();
    _executors['channel'] = channelExecutor;
    _executors['channel.start'] = channelExecutor;
    _executors['channel.stop'] = channelExecutor;
    _executors['channel.toggle'] = channelExecutor;
    _executors['channel.restart'] = channelExecutor;
    _executors['channel.send'] = channelExecutor;

    // v1.1 Animation and cancel executors
    _executors['animation'] = AnimationActionExecutor();
    final cancelExecutor = CancelActionExecutor();
    cancelExecutor._actionHandler = this;
    _executors['cancel'] = cancelExecutor;

    // v1.1 Permission revoke executor
    // Permission actions. Canonical `_executors['permission']` resolves
    // the sub-operation from `action['action']`. Flat legacy
    // `permission.revoke` key remains for backward compatibility.
    final permissionExecutor = PermissionRevokeActionExecutor();
    _executors['permission'] = permissionExecutor;
    _executors['permission.revoke'] = permissionExecutor;

    // v1.1 Parallel/Sequence/Notification executors
    final parallelExecutor = ParallelActionExecutor();
    parallelExecutor._actionHandler = this;
    _executors['parallel'] = parallelExecutor;

    final sequenceExecutor = SequenceActionExecutor();
    sequenceExecutor._actionHandler = this;
    _executors['sequence'] = sequenceExecutor;

    _executors['notification'] = NotificationActionExecutor();

    // v1.4 Sound actions. Core Profile: a served application and a
    // browser-rendered one need to be heard too, and a sound carries none of
    // the user's data. Canonical dotted keys — there is no sub-operation field.
    final soundExecutor = SoundActionExecutor();
    _executors['sound.play'] = soundExecutor;
    _executors['sound.stop'] = soundExecutor;

    // v1.4 media transport — drives a mounted `mediaPlayer` by id
    // so `controls: false` is a design choice rather than a dead end.
    final mediaExecutor = MediaActionExecutor();
    _executors['media.play'] = mediaExecutor;
    _executors['media.pause'] = mediaExecutor;
    _executors['media.toggle'] = mediaExecutor;
    _executors['media.seek'] = mediaExecutor;

    // v1.1 Event bus executor
    _executors['event'] = EventActionExecutor();

    // v1.4 Identity actions. Canonical `_executors['identity']`
    // resolves the sub-operation from `action['action']`; the dotted-flat keys
    // are the forms the spec's own examples use.
    final identityExecutor = IdentityActionExecutor();
    _executors['identity'] = identityExecutor;
    _executors[ActionTypes.identityPromote] = identityExecutor;
    _executors[ActionTypes.identityRelease] = identityExecutor;

    // v1.4.2 payment. Registered unconditionally
    // so that a host without a payment port answers `PAYMENT_UNAVAILABLE`
    // through `onError` instead of the generic unknown-type error —
    // the document learns the runtime cannot take payment, which is a
    // different fact from the action being misspelled.
    _executors[ActionTypes.payment] = PaymentActionExecutor();
    _executors[ActionTypes.location] = LocationActionExecutor();
  }

  /// Register a tool executor function
  void registerToolExecutor(String toolName, Function executor) {
    _toolExecutors[toolName] = executor;
  }

  /// Unregister a tool executor function
  void unregisterToolExecutor(String toolName) {
    _toolExecutors.remove(toolName);
  }

  /// The channel manager the channel actions run on; null until one is set.
  ChannelManager? get channelManager {
    final executor = _executors['channel.start'];
    return executor is ChannelActionExecutor ? executor.channelManager : null;
  }

  /// Set the channel manager for v1.1 channel actions
  void setChannelManager(ChannelManager manager) {
    final executor = _executors['channel.start'];
    if (executor is ChannelActionExecutor) {
      executor.channelManager = manager;
    }
  }

  /// Set the permissions config for v1.1 client actions
  ///
  /// Replaces the default ClientActionHandler (created with null config)
  /// with one that uses the actual permissions from UIDefinition.
  ///
  /// What the host decided — its trust level, grants and stored decisions —
  /// is the host's and is untouched by a new declaration.
  void setPermissionsConfig(PermissionsConfig? config) {
    if (config == null) return;
    final previousServer = _clientHandler.serverId;
    final previousVersion = _clientHandler.dslVersion;
    final previousProtection = _clientHandler.stateProtection;
    _clientHandler = ClientActionHandler(config)
      ..serverId = previousServer
      ..dslVersion = previousVersion
      ..stateProtection = previousProtection;
    permissionStatusRevision.value++;
    final clientExecutor = ClientActionExecutorWrapper(_clientHandler);
    for (final actionType in ClientActionTypes.all) {
      _executors[actionType] = clientExecutor;
    }
  }

  /// The permission manager of the standard policy, where it is the host's
  /// permission part; null for a host with a policy of its own.
  PermissionManager? get permissionManager {
    final port = permissionPort;
    return port is BuiltInPolicy ? port.manager : null;
  }

  /// Failures already handed to the host, so one failure carried up through
  /// a batch or a conditional is reported once.
  final Expando<bool> _reported = Expando<bool>();

  /// Execute an action. A failure fires the action's `onError` and is also
  /// handed to the host's failure part, handled by the document or not
  /// (spec 06 §6.6.7); the runtime shows nothing.
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) {
    // A widget's own handler: the event passes the widgets around it.
    final mark = EventHandlerMark.of(action, context);
    return mark == null
        ? _runReported(action, context)
        : events.dispatch(mark, action, context);
  }

  /// Passes events to the handlers of the widgets they concern.
  late final EventDispatcher events = EventDispatcher(_runReported);

  Future<ActionResult> _runReported(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    if (runs.isReleased) {
      return ActionResult.error('The runtime is destroyed',
          errorCode: ActionResult.cancelledCode);
    }
    final result = await _execute(action, context);
    if (!result.success &&
        result.errorCode != ActionResult.cancelledCode &&
        result.errorCode != HostErrorCodes.cancelled &&
        _reported[result] != true) {
      _reported[result] = true;
      final type = action['type'];
      final executor = _executors[type];
      // A container's failure is its child's, which was reported there.
      if (executor is! BatchActionExecutor &&
          executor is! ConditionalActionExecutor) {
        context.reportFailure(
          result.error ?? 'Unknown error',
          code: result.errorCode,
          action: type is String ? type : null,
          handledByDocument: action['onError'] != null,
        );
      }
    }
    return result;
  }

  Future<ActionResult> _execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final type = action['type'] as String?;
    if (type == null) {
      return ActionResult.error('Action type is required');
    }

    final executor = _executors[type];

    // A client action that asks for confirmation is confirmed through the
    // host's confirm part (spec 04 §4.12): the window and its words are the
    // host's. The client action handler asks for the actions it performs;
    // the other `client.*` actions are asked for here. With no part to ask
    // through, the action is not performed.
    final asksHere = type.startsWith('client.') &&
        executor != null &&
        executor is! ClientActionExecutorWrapper;
    final requireConfirmation = asksHere &&
        context.resolve<dynamic>(action['requireConfirmation']) == true;
    final confirmMessage = asksHere
        ? context.resolve<dynamic>(action['confirmMessage'])?.toString()
        : null;
    Future<ActionResult?> unconfirmedIn(RenderContext context) async {
      if (!requireConfirmation && confirmMessage == null) return null;
      final asked = _clientHandler.hostAction(
          type,
          {
            ...action,
            'confirmMessage': confirmMessage,
            'requireConfirmation': requireConfirmation,
          },
          context);
      final answer = await HostAction.resultOf(() async {
        await asked.gate.confirm(asked.operation);
        return ActionResult.success();
      });
      return answer.success ? null : answer;
    }

    if (executor == null) {
      _logger.error(
          'Unknown action type: $type - Available: ${_executors.keys.toList()}');
      return ActionResult.error('Unknown action type: $type');
    }

    try {
      // Pass dependencies to executor if needed
      if (executor is ToolActionExecutor) {
        executor._toolExecutors = _toolExecutors;
        executor._actionHandler = this;
      } else if (executor is BatchActionExecutor) {
        executor._actionHandler = this;
      } else if (executor is ConditionalActionExecutor) {
        executor._actionHandler = this;
      } else if (executor is LocationActionExecutor) {
        executor._actionHandler = this;
      } else if (executor is CancelActionExecutor) {
        executor._actionHandler = this;
      } else if (executor is PaymentActionExecutor) {
        executor._actionHandler = this;
      }

      _logger.debug(
          'About to execute action with executor: ${executor.runtimeType}');
      // A client action a host's own executor performs has the handle of
      // every client action (04 §4.15).
      final result = asksHere
          ? await _asGroup(
              this,
              action,
              context,
              (context, _) async =>
                  await unconfirmedIn(context) ??
                  await _perform(type, executor, action, context))
          : await _perform(type, executor, action, context);
      _logger.debug(
          'Executor returned result: ${result.success} - ${result.data}');

      // Handle success/error callbacks: child context exposes
      // the response (or structured error) under the canonical `event` key,
      // making `{{event.<field>}}` resolvable via binding_engine's event.*
      // prefix path.
      //
      // Response shape table:
      //   - Map response   → `event.<key>` per top-level key (event itself = full Map).
      //   - Non-Map (list, scalar, null) → full response exposed as `event.value`;
      //     other `event.*` keys resolve to null.
      if (result.success) {
        // Through the shared slot reader: a callback takes one action or a
        // list of them, and a list is a `sequence`. Casting straight to
        // `Map<String, dynamic>?` dropped the list form — the tool ran, the
        // callback did not, and nothing said so. Every other action slot in the
        // document (lifecycle hooks, watchers, widget slots) already reads
        // through this helper.
        final onSuccess = _callbackOf(action['onSuccess']);
        if (onSuccess != null) {
          // Wrap non-Map responses so `{{event.value}}` resolves per spec.
          final eventData = result.data is Map<String, dynamic>
              ? result.data as Map<String, dynamic>
              : <String, dynamic>{'value': result.data};
          final successContext = context.createChildContext(
            variables: {
              'event': eventData,
            },
          );
          await execute(onSuccess, successContext);
        }
      } else if (result.errorCode != ActionResult.cancelledCode) {
        // A cancelled action reports through its own `onCancel`.
        final onError = _callbackOf(action['onError']);
        if (onError != null) {
          final errorContext = context.createChildContext(
            variables: {
              'event': {
                'code': result.errorCode,
                'message': result.error ?? 'Unknown error',
                'details': result.errorDetails,
              },
            },
          );
          await execute(onError, errorContext);
        }
      }

      return result;
    } catch (e) {
      // Re-throw validation errors (ArgumentError, Exception with validation messages)
      if (e is ArgumentError ||
          (e is Exception && e.toString().contains('required'))) {
        rethrow;
      }
      // Fire plugin onError hook (keys: see PluginHookType.onError)
      final message = e.toString();
      PluginHookManager.instance.fireHookSync(
        PluginHookType.onError,
        data: {
          'source': 'actionHandler',
          'message': message,
          'actionType': type,
        },
      );

      // Catch and wrap other errors (network, tool execution, etc.)
      return ActionResult.error(e.toString());
    }
  }

  /// Holds what waits for the network; null where the host runs without one.
  ActionQueue? offline;

  /// Runs [executor], with what the action says about the network, about a
  /// server that changed meanwhile, and about its change to the state
  /// (15 §15.2 – §15.6).
  Future<ActionResult> _perform(String type, ActionExecutor executor,
      Map<String, dynamic> action, RenderContext context) async {
    final queue = offline;
    final rule = OfflineRule.of(action['offline'], context.resolve<dynamic>);
    final onConflict = _callbackOf(action['onConflict']);
    if (rule == null &&
        onConflict == null &&
        action['optimistic'] is! Map) {
      return executor.execute(action, context);
    }

    final writtenAt = DateTime.now();
    final change = await OptimisticChange.apply(action['optimistic'], context,
        (written, context) {
      final apply = _callbackOf(written);
      return apply == null
          ? Future.value(ActionResult.success())
          : execute(apply, context);
    });

    final policy = rule?.conflictPolicy ??
        (rule == null ? null : queue?.config.onConflict) ??
        ConflictStrategy.manual;
    final toQueue = rule != null && rule.queue && queue != null;
    var held = HeldAction.of(action, context);
    ActionConflict? conflict;

    Future<ActionResult> send() async {
      // As written where it goes at once; what is held goes as it was then.
      var (toRun, scope) = toQueue ? held.runnable : (action, context);
      // Another writer may be there again while this one answers.
      for (var round = 0; ; round++) {
        final result = await executor.execute(toRun, scope);
        conflict = ActionConflict.of(held, result);
        if (conflict == null) return result;
        final next =
            round == 3 ? null : conflict!.answer(policy, writtenAt);
        if (next == null) return conflict!.failure;
        held = next;
        (toRun, scope) = held.runnable;
      }
    }

    ActionResult result;
    if (toQueue) {
      LiveRun? run;
      result = await queue.submit(
        rule,
        group: '$type ${action['tool'] ?? action['uri'] ?? action['url'] ?? ''}',
        send: send,
        entered: (waiting) => run = runs.add(
          context.documentScope,
          id: action['id'] as String? ?? '${action['tool'] ?? type}',
          cancellable: action['cancellable'] == true,
          // What was queued is sent after its page is gone.
          endsWithOwner: false,
          group: context.actionGroup,
          onEnd: (_) => waiting.fail(
              ActionResult.cancelledCode, 'The queued action was cancelled'),
        ),
      );
      run?.done();
    } else {
      result = await send();
    }

    if (!result.success) await change?.undo(result);
    final met = conflict;
    if (met != null &&
        !result.success &&
        result.errorCode == ConflictResolver.conflictCode &&
        policy == ConflictStrategy.manual) {
      final told = {'type': 'conflict', 'conflict': met.toJson()};
      final heard = events.emitOwn('conflict', told, context);
      if (onConflict != null) {
        await execute(onConflict,
            context.createChildContext(variables: {'event': told}));
      }
      if (heard || onConflict != null) {
        // The document has it in hand: no failure is left to report.
        return ActionResult.error(result.error!,
            errorCode: ActionResult.cancelledCode,
            errorDetails: result.errorDetails);
      }
    }
    return result;
  }

  /// Register a custom action executor
  void registerExecutor(String type, ActionExecutor executor) {
    _executors[type] = executor;
  }

  /// Alias for [registerExecutor] for design doc compatibility
  void registerHandler(String type, ActionExecutor executor) {
    registerExecutor(type, executor);
  }

  /// Debug: Get registered tool executors
  Map<String, Function> get toolExecutors => Map.from(_toolExecutors);

  /// Execute a strongly-typed ActionDefinition
  /// Converts to JSON internally for backward compatibility with executors.
  Future<ActionResult> executeDefinition(
    ActionDefinition action,
    RenderContext context,
  ) async {
    return execute(action.toJson(), context);
  }

  /// Register navigation handler globally
  void registerNavigationHandler(
      bool Function(String action, String route, Map<String, dynamic> params)
          handler) {
    _logger.info('ActionHandler: Registering navigation handler');
    navigationHandler = handler;
    _logger.info('ActionHandler: Navigation handler registered');
  }

  /// This runtime's navigation handler (an application shell's route → tab
  /// mapping). Held per handler — one per runtime — so two shells on screen
  /// each handle their own document's navigation; a process-wide slot gave
  /// every runtime the shell registered last.
  bool Function(String action, String route, Map<String, dynamic> params)?
      navigationHandler;

  /// This runtime's navigator key. The engine sets it; navigation, dialogs
  /// and snack bars act on it when the runtime drew a navigator on it (see
  /// [navigatorFor]).
  GlobalKey<NavigatorState>? navigatorKey;
}

/// The navigator an action in [context] acts on.
///
/// 1. Its runtime's own, when the runtime drew one (an application).
/// 2. Otherwise the navigator around the widget that acted — a page renders
///    inside its host's navigator and has none of its own.
/// 3. Otherwise the process-wide [NavigationService] key, for a host that
///    mounts its navigator on that key and acts without a build context.
///
/// The process-wide key alone answered for whichever runtime attached last,
/// so with two documents on screen one document's navigation and dialogs
/// went to the other.
NavigatorState? navigatorFor(RenderContext context) {
  final own = context.actionHandler.navigatorKey?.currentState;
  if (own != null) return own;
  final build = context.buildContext;
  if (build != null && build.mounted) {
    final nearest = Navigator.maybeOf(build);
    if (nearest != null) return nearest;
  }
  return NavigationService().navigatorKey.currentState;
}

/// Base class for action executors
abstract class ActionExecutor {
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  );
}

/// Runs [body] as a group of actions (04 §4.15): a `cancel` that names it, or
/// that ends the group around it, ends every action of it under way, and
/// none that is left begins. The context [body] is given is the group's. One
/// action that waits on the host is run the same way, as a group of itself.
///
/// [body] asks `over` after each action: true where the group was cancelled,
/// or where the action's wait ended with the page the group ran on.
Future<ActionResult> _asGroup(
  ActionHandler handler,
  Map<String, dynamic> action,
  RenderContext context,
  Future<ActionResult> Function(
          RenderContext context, bool Function(ActionResult result) over)
      body,
) async {
  final name = action['type'] as String? ?? 'batch';
  final isAwaited = handler.runs.awaitedIn(context.documentScope);
  final run = handler.runs.add(
    context.documentScope,
    id: action['id'] as String? ?? name,
    cancellable: action['cancellable'] == true,
    // The waits in it end with the page. A group that took its own page away
    // goes on: `[pop, refresh]`.
    endsWithOwner: false,
    group: context.actionGroup,
  );
  final cancelled = ActionResult.error('"$name" was cancelled',
      errorCode: ActionResult.cancelledCode);
  bool over(ActionResult result) =>
      run.isEnded ||
      result.errorCode == ActionResult.cancelledCode && !isAwaited();
  try {
    final result = await Future.any([
      body(context.withActionGroup(run), over),
      run.ended.then((_) => cancelled),
    ]);
    if (!run.isEnded) return result;
    final onCancel = _callbackOf(action['onCancel']);
    if (onCancel != null && isAwaited()) {
      await context.actionHandler.execute(onCancel, context);
    }
    return cancelled;
  } finally {
    run.done();
  }
}

/// Runs [actions] one after another. Null where all ran; else the result that
/// ended them.
Future<ActionResult?> _inOrder(
  ActionHandler handler,
  List<dynamic> actions,
  RenderContext context,
  bool Function(ActionResult result) over, {
  required bool stopOnError,
}) async {
  for (final action in actions) {
    final result =
        await handler.execute(action as Map<String, dynamic>, context);
    if (over(result) || !result.success && stopOnError) return result;
  }
  return null;
}

/// Runs a group all at once.
Future<List<ActionResult>> _atOnce(ActionHandler handler,
        List<dynamic> actions, RenderContext context) =>
    Future.wait([
      for (final action in actions)
        handler.execute(action as Map<String, dynamic>, context),
    ]);

/// Waits for [call] under [limit] and the action's cancellation handle
/// (§4.15), its `id` or [name] where it has none. The wait ends on the first
/// of: the result, the limit, a cancel, the removal of its page. A call that
/// is still running then is left to the host — told through
/// [ToolCallSignal.current] — and its late result is dropped.
Future<_WaitOutcome> _waitInFlight(
  ActionHandler? handler,
  Map<String, dynamic> action,
  RenderContext context,
  String name,
  Future<dynamic> Function(LiveRun? run) call, {
  Duration? limit,
}) async {
  final run = handler?.runs.add(
    context.documentScope,
    id: action['id'] as String? ?? name,
    cancellable: action['cancellable'] == true,
    group: context.actionGroup,
  );
  final done = Completer<_WaitOutcome>();
  Timer? timer;
  if (limit != null) {
    timer = Timer(limit, () {
      if (!done.isCompleted) done.complete(const _WaitOutcome.timedOut());
    });
  }
  run?.ended.then((end) {
    if (!done.isCompleted) done.complete(_WaitOutcome.ended(end));
  });
  final abandoned = Completer<String>();
  Future<dynamic>.sync(() => runWithToolCallSignal(
          abandoned.future, () => call(run)))
      .then((value) {
    if (!done.isCompleted) done.complete(_WaitOutcome.result(value));
  }, onError: (Object e) {
    if (!done.isCompleted) done.complete(_WaitOutcome.failure(e));
  });
  try {
    final outcome = await done.future;
    final reason = switch (outcome.kind) {
      _WaitKind.timedOut => ToolCallSignal.timeout,
      _WaitKind.cancelled => ToolCallSignal.cancelled,
      _WaitKind.detached => ToolCallSignal.pageRemoved,
      _WaitKind.result || _WaitKind.failure => null,
    };
    if (reason != null) abandoned.complete(reason);
    return outcome;
  } finally {
    timer?.cancel();
    run?.done();
  }
}

/// Executes tool actions
class ToolActionExecutor extends ActionExecutor {
  final MCPLogger _logger = MCPLogger('ToolActionExecutor');
  Map<String, Function>? _toolExecutors;
  ActionHandler? _actionHandler;

  /// Waits for [call] under the document's `timeout` (§4.16: omitted →
  /// 30000 ms, 0 → no limit); see [_waitInFlight].
  Future<_WaitOutcome> _wait(
    Map<String, dynamic> action,
    RenderContext context,
    String tool,
    Future<dynamic> Function() call,
  ) async {
    final timeout = (action['timeout'] as num?)?.toInt() ?? 30000;
    return _waitInFlight(
        _actionHandler, action, context, tool, (_) => call(),
        limit: timeout > 0 ? Duration(milliseconds: timeout) : null);
  }

  // Deprecation-notice gates: emit once per process per legacy path to
  // alert tool authors / hosts without flooding logs.
  static bool _warnedEnvelopeUnwrap = false;

  /// Test-only hook for resetting the deprecation latch so unit tests that
  /// assert the warning fires repeatedly can isolate their state. Not part
  /// of the public API surface.
  @visibleForTesting
  static void resetDeprecationWarningsForTesting() {
    _warnedEnvelopeUnwrap = false;
  }

  /// Unwrap the MCP wire shape `{content: [{type: 'text', text: S}], isError}`
  /// into its parsed inner payload. Returns the original [result] unchanged
  /// when it does not match the wire shape.
  ///
  /// MCP servers return `CallToolResult.content` as a list of content items;
  /// most servers emit a single `TextContent` whose `text` is a JSON-encoded
  /// payload. Hosts (e.g. AppPlayer's `ToolDispatcher`) typically strip this
  /// envelope before forwarding to the runtime, but when a host wires
  /// `_onToolCall` to forward the raw `CallToolResult.toJson()` shape, the
  /// runtime must perform the unwrap itself so the downstream
  /// auto-merge logic sees the actual response body. The `isError` bit is
  /// preserved by mapping a true value to an error ActionResult upstream of
  /// auto-merge.
  ///
  /// Returns either:
  ///   - the parsed inner JSON (typically a Map for spec-compliant tools),
  ///   - the original text string when JSON parsing fails (caller logs warn),
  ///   - the original [result] unchanged when the shape does not match.
  dynamic _maybeUnwrapMcpWire(dynamic result, String toolName) {
    if (result is! Map) return result;
    if (!result.containsKey('content')) return result;
    final content = result['content'];
    if (content is! List || content.isEmpty) return result;
    final first = content.first;
    if (first is! Map) return result;
    if (first['type'] != 'text') return result;
    final text = first['text'];
    if (text is! String) return result;

    try {
      return jsonDecode(text);
    } catch (e) {
      _logger.warning(
          'Tool "$toolName" returned MCP wire shape with non-JSON text payload: $e');
      return text;
    }
  }

  /// The failure a tool reported in [body], with the `code`, `message` and
  /// `details` it gave: `event.*` of `onError` (04 §4.2). They stand in the
  /// body or in its `error` object. [errorFirst] reads a text `error` before
  /// `message`.
  static ActionResult _failureIn(Object? body, {bool errorFirst = false}) {
    const unnamed = 'Tool execution failed';
    if (body is! Map) return ActionResult.error(body?.toString() ?? unnamed);
    final error = body['error'];
    final from = error is Map ? error : body;
    final said = error is Map
        ? from['message'] ?? body['message']
        : errorFirst
            ? error ?? body['message']
            : body['message'] ?? error;
    final code = from['code'] ?? body['code'];
    final details = from['details'] ?? body['details'];
    return ActionResult.error(
      (said ?? (errorFirst ? unnamed : body)).toString(),
      errorCode: code is String && code.isNotEmpty ? code : null,
      errorDetails: details is Map
          ? details.map((key, value) => MapEntry('$key', value))
          : null,
    );
  }

  /// The failure of a call that threw. A host names it with a [HostError].
  static ActionResult _failureThrown(Object thrown) => thrown is HostError
      ? ActionResult.error(thrown.message,
          errorCode: thrown.code, errorDetails: thrown.details)
      : ActionResult.error(thrown.toString());

  void _clearLoading(
      RenderContext context, String? binding, String? text, String? indicator) {
    if (binding == null) return;
    context.setValue(binding, false);
    if (text != null) context.setValue('$binding.text', null);
    if (indicator != null) context.setValue('$binding.indicator', null);
  }

  /// Reports a wait that ended before the result: `onTimeout` / `onCancel`
  /// run here, and the result carries `TIMEOUT` / `CANCELLED`. A wait ended
  /// because its page was removed runs no callback — there is no page left
  /// to show it on.
  Future<ActionResult> _endedEarly(Map<String, dynamic> action,
      RenderContext context, String tool, _WaitOutcome outcome) async {
    if (outcome.kind == _WaitKind.timedOut) {
      final timeout = (action['timeout'] as num?)?.toInt() ?? 30000;
      final onTimeout = _callbackOf(action['onTimeout']);
      if (onTimeout != null) {
        await DispatchOrigin.run(DispatchOrigin.timer,
            () => context.actionHandler.execute(onTimeout, context));
      }
      return ActionResult.error('Tool execution timed out after ${timeout}ms',
          errorCode: ActionResult.timeoutCode);
    }
    if (outcome.kind == _WaitKind.cancelled) {
      final onCancel = _callbackOf(action['onCancel']);
      if (onCancel != null) {
        await context.actionHandler.execute(onCancel, context);
      }
    }
    _logger.debug('Tool "$tool" wait ended: ${outcome.kind.name}');
    return ActionResult.error('Tool "$tool" was cancelled',
        errorCode: ActionResult.cancelledCode);
  }

  /// Runs a `tool` action against the subtree's ambient origin.
  ///
  /// Params resolve in the embedded scope, exactly as they would locally, and
  /// the result takes the same unwrap path — a call is not a different
  /// kind of thing because it crossed an origin, only a differently-addressed
  /// one.
  Future<ActionResult> _executeThroughOrigin(
    Map<String, dynamic> action,
    RenderContext context,
    String tool,
    Map<String, dynamic> origin,
    Future<dynamic> Function(Map<String, dynamic> origin, String tool,
            Map<String, dynamic> params)
        callOrigin,
  ) async {
    final rawParams = action['params'];
    final params = <String, dynamic>{};
    if (rawParams is Map) {
      rawParams.forEach((key, value) {
        params['$key'] = context.resolve(value);
      });
    }
    final outcome = await _wait(
        action, context, tool, () => callOrigin(origin, tool, params));
    switch (outcome.kind) {
      case _WaitKind.result:
        final value = outcome.value;
        final body = _maybeUnwrapMcpWire(value, tool);
        if (value is Map &&
            value['isError'] == true &&
            value['content'] is List) {
          return _failureIn(identical(body, value) ? null : body);
        }
        return ActionResult.success(data: body);
      case _WaitKind.failure:
        _logger
            .error('Tool "$tool" on origin $origin failed: ${outcome.value}');
        final thrown = outcome.value;
        return thrown is HostError
            ? _failureThrown(thrown)
            : ActionResult.error('tool "$tool" failed on origin: $thrown');
      case _WaitKind.timedOut:
      case _WaitKind.cancelled:
      case _WaitKind.detached:
        return _endedEarly(action, context, tool, outcome);
    }
  }

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final tool = action['tool'] as String?;
    if (tool == null) {
      _logger.error('Tool action error: Tool name is required');
      return ActionResult.error('Tool name is required');
    }

    _logger.debug('Executing tool action: $tool with action: $action');

    // A subtree embedded by `view` runs against the origin it was resolved
    // from, so its tool calls belong to that device.
    // Taking the app's own path here is what made a composed screen render
    // correctly and do nothing: the call reached a session with no client for
    // it. A scoped subtree with no host bridge is reported rather than
    // redirected — running another device's tool name against the app's own
    // server is worse than failing.
    final origin = context.origin;
    if (origin != null) {
      final callOrigin = context.originToolCaller;
      if (callOrigin == null) {
        _logger.error('Tool "$tool" is scoped to origin $origin but the host '
            'wired no origin tool caller');
        return ActionResult.error(
            'tool "$tool": this host cannot call tools on another origin');
      }
      return _executeThroughOrigin(action, context, tool, origin, callOrigin);
    }

    // Try to find specific tool executor, fallback to 'default' handler
    final toolExecutor = _toolExecutors?[tool] ?? _toolExecutors?['default'];
    if (toolExecutor == null) {
      // An empty map is a different failure from a missing name: no executor
      // has been registered at all, which is what an application-level
      // `onInit` hits when the host passes `onToolCall` only to `buildUI`.
      // Reported apart because "not found" reads as a host that forgot to
      // register, and sends the reader looking in the wrong place.
      final none = _toolExecutors == null || _toolExecutors!.isEmpty;
      final message = none
          ? 'Tool executor not found: $tool — no executor is registered at '
              'all. If this call came from a definition-level `onInit`, that '
              'hook runs during initialize(): pass `onToolCall` to '
              '`initialize`, because passing it only to `buildUI` registers '
              'after the hook has already run.'
          : 'Tool executor not found: $tool, '
              'available: ${_toolExecutors?.keys}';
      _logger.error(message);
      return ActionResult.error(message);
    }

    _logger.debug('Found tool executor for: $tool');
    _logger.debug('About to extract params from action');

    // Backward compatibility removed: using 'args' will cause an error
    if (action.containsKey('args')) {
      throw ArgumentError(
          'Use "params" instead of deprecated "args" for tool actions');
    }

    Map<String, dynamic> params;
    try {
      // MCP UI DSL v1.0 always uses 'params'
      final rawParams = action['params'];
      if (rawParams == null) {
        params = {};
      } else if (rawParams is Map<String, dynamic>) {
        params = rawParams;
      } else if (rawParams is Map) {
        // Convert Map<dynamic, dynamic> to Map<String, dynamic>
        params = Map<String, dynamic>.from(rawParams);
      } else {
        params = {};
      }
      _logger.debug('Successfully extracted params');
      _logger.debug('Params: $params');
    } catch (e, stack) {
      _logger.error('Error extracting params', e, stack);
      return ActionResult.error('Error extracting params: $e');
    }

    // Resolve parameter values.
    //
    // No guard around this: `resolve` is called without a type argument, so
    // the one throw inside it (converting null to a non-nullable type) cannot
    // fire, and every hostile shape a document can express — unknown client,
    // permission and theme bindings, malformed expressions, a call on a
    // scalar, deep lists, missing i18n keys — was measured and answers null.
    final resolvedParams = <String, dynamic>{};
    params.forEach((key, value) {
      resolvedParams[key] = context.resolve(value);
    });

    // Handle loading state - accepts string binding or map with binding+text+indicator
    final loadingRaw = action['loading'];
    String? loadingBinding;
    String? loadingText;
    String? loadingIndicator;
    if (loadingRaw is String) {
      // Simple string binding path
      loadingBinding = loadingRaw;
    } else if (loadingRaw is Map<String, dynamic>) {
      loadingBinding = loadingRaw['binding'] as String?;
      loadingText = loadingRaw['text'] as String?;
      loadingIndicator = loadingRaw['indicator'] as String?;
    }
    if (loadingBinding != null) {
      context.setValue(loadingBinding, true);
      if (loadingText != null) {
        context.setValue('$loadingBinding.text', loadingText);
      }
      if (loadingIndicator != null) {
        context.setValue('$loadingBinding.indicator', loadingIndicator);
      }
    }

    try {
      dynamic result;

      Future<dynamic> call() async {
        if (_toolExecutors?[tool] == null &&
            _toolExecutors?['default'] != null) {
          _logger.debug(
              'Calling default tool executor with tool=$tool, params=$resolvedParams');
          return await toolExecutor(tool, resolvedParams);
        } else {
          _logger.debug(
              'Calling specific tool executor with params=$resolvedParams');
          return await toolExecutor(resolvedParams);
        }
      }

      // Handle retry strategy
      final retryConfig = action['retry'] as Map<String, dynamic>?;
      final maxAttempts = retryConfig?['maxAttempts'] as int? ?? 1;
      final retryDelay = retryConfig?['delay'] as int? ?? 1000;
      final backoff = retryConfig?['backoff'] as String? ?? 'exponential';
      final multiplier =
          (retryConfig?['multiplier'] as num?)?.toDouble() ?? 2.0;
      final maxDelay = retryConfig?['maxDelay'] as int?;
      final retryOn =
          (retryConfig?['retryOn'] as List<dynamic>?)?.cast<String>();

      int attempt = 0;
      dynamic lastError;

      while (attempt < maxAttempts) {
        final outcome = await _wait(action, context, tool, call);
        if (outcome.kind == _WaitKind.result) {
          result = outcome.value;
          lastError = null;
          break;
        }
        if (outcome.kind != _WaitKind.failure) {
          // Out of time or cancelled. The call may still be running on the
          // host, so it is never issued again from here.
          _clearLoading(context, loadingBinding, loadingText, loadingIndicator);
          return await _endedEarly(action, context, tool, outcome);
        }
        final e = outcome.value;
        lastError = e;
        attempt++;

        // Only retry if retryOn is not specified or the error code matches
        if (retryOn != null && retryOn.isNotEmpty) {
          final errorCode = e.toString();
          final shouldRetry = retryOn.any((code) => errorCode.contains(code));
          if (!shouldRetry) {
            break;
          }
        }

        if (attempt < maxAttempts) {
          // Calculate retry delay with backoff
          int currentDelay = retryDelay;
          if (backoff == 'exponential') {
            currentDelay = (retryDelay * pow(multiplier, attempt - 1)).toInt();
          } else if (backoff == 'linear') {
            currentDelay = retryDelay * attempt;
          }
          if (maxDelay != null && currentDelay > maxDelay) {
            currentDelay = maxDelay;
          }
          await Future.delayed(Duration(milliseconds: currentDelay));
        }
      }

      if (lastError != null) {
        if (loadingBinding != null) {
          context.setValue(loadingBinding, false);
          if (loadingText != null) {
            context.setValue('$loadingBinding.text', null);
          }
          if (loadingIndicator != null) {
            context.setValue('$loadingBinding.indicator', null);
          }
        }
        return _failureThrown(lastError as Object);
      }

      _logger.debug('Tool executor returned: $result');

      // Tool response handling.
      //
      // The runtime accepts response shapes in this order of preference:
      //
      //   1. MCP wire shape `{content: [{type: 'text', text: <json>}],
      //      isError: <bool>}` — the raw shape an MCP server returns when a
      //      host forwards `CallToolResult.toJson()` verbatim. The runtime
      //      parses the inner text as JSON, maps `isError: true` to an
      //      ActionResult.error, and treats the parsed body as the response
      //      for the remaining steps. Spec-compliant.
      //
      //   2. Plain Map (canonical) — top-level keys auto-merge
      //      into page state via `stateManager.mergeState`. Spec-compliant.
      //
      //   3. Envelope `{success: <bool>, result, message?, error?}` — LEGACY,
      //      not in spec. Retained for backward compatibility with hosts /
      //      tool implementations that wrap responses (older AppPlayer
      //      ToolDispatcher fold, vibe self-host wrapping). The inner
      //      `result` is treated as the response body for auto-merge.
      //      DEPRECATED: slated for removal. Tool authors should
      //      return the response body directly and signal failure via the
      //      MCP wire `isError` flag (CallToolResult.isError).
      //
      // The `tools.<toolName>.result` namespaced mirror written below is
      // also a LEGACY convenience binding outside the spec. DEPRECATED:
      // slated for removal. Authors should use explicit
      // `bindResult` or rely on auto-merged top-level keys.

      // Step 1: detect and unwrap the MCP wire shape, capturing isError.
      bool? mcpWireIsError;
      if (result is Map && result.containsKey('content')) {
        final unwrapped = _maybeUnwrapMcpWire(result, tool);
        // The wire shape is what could be unwrapped, and what says it is an
        // error: a failure needs no text to be one.
        if (identical(unwrapped, result) &&
            result['isError'] == true &&
            result['content'] is List) {
          mcpWireIsError = true;
          result = null;
        } else if (!identical(unwrapped, result)) {
          mcpWireIsError = result['isError'] as bool? ?? false;
          result = unwrapped;
        }
      }

      // Step 2: if wire shape said isError, return error without auto-merge.
      if (mcpWireIsError == true) {
        if (loadingBinding != null) {
          context.setValue(loadingBinding, false);
          if (loadingText != null) {
            context.setValue('$loadingBinding.text', null);
          }
          if (loadingIndicator != null) {
            context.setValue('$loadingBinding.indicator', null);
          }
        }
        return _failureIn(result);
      }

      // Step 3: legacy envelope shape — backward-compatible unwrap.
      if (result is Map<String, dynamic> && result.containsKey('success')) {
        if (!_warnedEnvelopeUnwrap) {
          _warnedEnvelopeUnwrap = true;
          _logger.warning(
              'Tool "$tool" returned legacy envelope shape `{success, result, message}`. '
              'This shape is DEPRECATED and slated for removal. '
              'Return the response body directly and signal failure via the MCP '
              '`isError` flag (CallToolResult.isError).');
        }
        final isSuccess = result['success'] as bool? ?? false;
        final resultData = result['result'];

        // LEGACY mirror: namespaced `tools.<tool>.result`. See deprecation
        // note above. Behavior preserved for one release.
        if (isSuccess) {
          // The mirror is still written; what moved is the warning. It used to
          // fire here, on every successful tool call, which told authors who
          // never read the namespace about a deprecation they cannot act on
          // and told the ones who do read it nothing. `BindingEngine` reports
          // it at the read instead — that is where the dependency is, and
          // where removing the mirror would actually break something.
          context.setValue('tools.$tool.result', resultData);
        }

        // Explicit bindResult overrides auto-merge path
        final bindResult = action['bindResult'] as String?;
        if (bindResult != null) {
          context.setValue(bindResult, resultData);
        } else if (isSuccess && resultData is Map<String, dynamic>) {
          // Top-level keys of the response auto-merge into
          // page state. For envelope responses the response body is the
          // envelope's inner `result` field.
          context.stateManager.mergeState(resultData);
        }

        if (loadingBinding != null) {
          context.setValue(loadingBinding, false);
          if (loadingText != null) {
            context.setValue('$loadingBinding.text', null);
          }
          if (loadingIndicator != null) {
            context.setValue('$loadingBinding.indicator', null);
          }
        }

        if (isSuccess) {
          return ActionResult.success(data: resultData);
        } else {
          return _failureIn(result, errorFirst: true);
        }
      }

      // Step 4: plain canonical response.
      //
      // LEGACY mirror: namespaced `tools.<tool>.result`. See deprecation
      // note above. Behavior preserved for one release.
      // Warned at the read, not here — see the note on the other mirror write.
      context.setValue('tools.$tool.result', result);

      // Explicit bindResult overrides auto-merge path
      final bindResult = action['bindResult'] as String?;
      if (bindResult != null) {
        context.setValue(bindResult, result);
      } else if (result is Map<String, dynamic>) {
        // Top-level keys auto-merge into page state.
        context.stateManager.mergeState(result);
      } else if (result is Map) {
        // Accept Map<dynamic, dynamic> from JSON decoders that produce a
        // non-typed map (e.g. jsonDecode result). Normalize then merge.
        context.stateManager.mergeState(Map<String, dynamic>.from(result));
      }

      if (loadingBinding != null) {
        context.setValue(loadingBinding, false);
        if (loadingText != null) {
          context.setValue('$loadingBinding.text', null);
        }
        if (loadingIndicator != null) {
          context.setValue('$loadingBinding.indicator', null);
        }
      }

      return ActionResult.success(data: result);
    } catch (e) {
      if (loadingBinding != null) {
        context.setValue(loadingBinding, false);
        if (loadingText != null) {
          context.setValue('$loadingBinding.text', null);
        }
        if (loadingIndicator != null) {
          context.setValue('$loadingBinding.indicator', null);
        }
      }
      _logger.error('Tool executor error: $e');
      return ActionResult.error(e.toString());
    }
  }
}

/// Executes navigation actions
///
/// This executor handles navigation actions from UI components like buttons.
/// It supports three levels of navigation handlers:
/// 1. Context-specific handler (highest priority)
/// 2. Renderer-specific handler
/// 3. Global handler (lowest priority, used by ApplicationShell)
///
/// When used with ApplicationShell, the global handler converts route-based
/// navigation to index-based navigation for drawer/tab/bottom navigation.
class NavigationActionExecutor extends ActionExecutor {
  static bool Function(
          String action, String route, Map<String, dynamic> params)?
      _globalNavigationHandler;

  // Get navigator key from NavigationService
  static GlobalKey<NavigatorState> get navigatorKey =>
      NavigationService().navigatorKey;

  /// Sets the global navigation handler
  /// This is typically used by ApplicationShell to handle navigation
  /// from buttons and other UI components
  static void setGlobalNavigationHandler(
      bool Function(String action, String route, Map<String, dynamic> params)?
          handler) {
    MCPLogger('NavigationActionExecutor')
        .info('Setting global navigation handler: ${handler != null}');
    _globalNavigationHandler = handler;
    MCPLogger('NavigationActionExecutor')
        .info('Global handler is now: ${_globalNavigationHandler != null}');
  }

  static void clearGlobalNavigationHandler() {
    _globalNavigationHandler = null;
  }

  static VoidCallback? _onExitCallback;

  /// What closes the application [handler]'s runtime shows: the runtime's
  /// own `onExit`, else the one registered for the process. Null where the
  /// host gave neither, and no close button is drawn.
  static VoidCallback? exitOf(ActionHandler handler) =>
      handler.onExit ?? _onExitCallback;

  /// Registers an onExit callback for every runtime of the process that was
  /// given none of its own (`buildUI(onExit:)`).
  static void setOnExitCallback(VoidCallback callback) {
    _onExitCallback = callback;
  }

  /// Clears any previously registered onExit callback. Primarily used by
  /// tests to isolate state across cases.
  static void clearOnExitCallback() {
    _onExitCallback = null;
  }

  /// Returns true if an onExit callback is registered.
  static bool get hasOnExit => _onExitCallback != null;

  /// Invokes the onExit callback if registered.
  static void invokeOnExit() {
    _onExitCallback?.call();
  }

  /// Host-provided handler for the `openApp` navigation sub-action.
  /// When the runtime is embedded inside a launcher —
  /// e.g. a dashboard slot that lives outside the hosted app's own
  /// `Navigator` — the built-in `Navigator.pushNamedAndRemoveUntil`
  /// cannot reach the launcher's route table. Hosts inject a callback
  /// that performs the actual transition (`context.push('/app/$id')`
  /// in go_router terms). `appId` defaults to the caller-provided
  /// `appId` field; `route` is the DSL-requested initial route.
  static void Function(String? appId, String? route)? _onOpenAppCallback;

  static void setOnOpenAppCallback(
      void Function(String? appId, String? route)? callback) {
    _onOpenAppCallback = callback;
  }

  static void clearOnOpenAppCallback() {
    _onOpenAppCallback = null;
  }

  /// Host-provided handler for the `openUrl` navigation sub-action.
  /// Opening a URL leaves the runtime entirely — it is the
  /// host's browser, mail client, or dialer that performs it — so the
  /// runtime enforces the URL scheme policy and delegates the act.
  ///
  /// Returning `false` (or throwing) means the host could not open it; that
  /// reaches the action's `onError`. A runtime with no callback registered
  /// reports failure rather than succeeding silently: "pressed it and nothing
  /// happened" is indistinguishable from a broken document.
  static Future<bool> Function(String url, String target)? _onOpenUrlCallback;

  static void setOnOpenUrlCallback(
      Future<bool> Function(String url, String target)? callback) {
    _onOpenUrlCallback = callback;
  }

  static void clearOnOpenUrlCallback() {
    _onOpenUrlCallback = null;
  }

  /// Returns true if a host can open external URLs.
  static bool get hasOnOpenUrl => _onOpenUrlCallback != null;

  /// Performs `{"type":"navigation","action":"openUrl"}`.
  ///
  /// The binding is resolved before the policy check: a policy
  /// applied to `"{{link}}"` checks a literal, not the value that will open.
  Future<ActionResult> _openUrl(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final url = context.resolve<String?>(action['url']);
    if (url == null || url.isEmpty) {
      return ActionResult.error('openUrl requires a url');
    }

    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      // A relative value is an error, not a route — routes are `push`.
      return ActionResult.error('openUrl requires an absolute URL: $url');
    }
    if (_blockedUrlSchemes.contains(uri.scheme.toLowerCase())) {
      return ActionResult.error('openUrl refused scheme "${uri.scheme}"');
    }

    final target = context.resolve<String?>(action['target']) ?? 'new';

    // The host opens it (spec 06 §6.6): through its links part, or the
    // callback it registered.
    final links = context.capabilities.links;
    final opener = _onOpenUrlCallback;
    final host = HostAction(
      context.hostGate,
      HostOperation(
        'navigation.openUrl',
        scope: context.documentScope,
        target: HostTarget(uri: uri),
        params: {'url': url, 'target': target},
        surface: context.liveBuildContext,
        wait: context.actionGroup,
      ),
    );
    return host.through<Object>(links ?? opener, 'Host could not open $url',
        (_, request) async {
      if (links != null) {
        await links.open(request, target: target);
        return ActionResult.success();
      }
      return await opener!(url, target)
          ? ActionResult.success()
          : host.failed('Host could not open $url');
    });
  }

  /// Schemes a document may never open.
  ///
  /// `javascript:` executes in whatever context opens it, and `data:` and
  /// `file:` let a document hand the host content it authored as though the
  /// host had fetched it. None of the three is a destination.
  static const Set<String> _blockedUrlSchemes = {
    'javascript',
    'data',
    'file',
    'blob',
    'vbscript',
  };

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final actionType = action['action'] as String? ?? 'push';
    final route = action['route'] as String?;
    final params = action['params'] as Map<String, dynamic>?;
    final index = action['index'] as int?;

    // Route is only required for push and replace actions
    if (route == null && ['push', 'replace'].contains(actionType)) {
      return ActionResult.error(
          'Route is required for $actionType navigation action');
    }

    // For demo purposes, just log the navigation action
    if (kDebugMode) {
      MCPLogger('NavigationActionExecutor').debug(
          'Navigation action: $actionType to $route with params: $params');
    }

    // openApp / exitApp must always be routed to the
    // host callback when one is registered. These actions cross the
    // runtime boundary (dashboard -> full app, app -> launcher) and the
    // host is the only layer that knows how to perform the transition.
    // This check runs before the per-app navigation handler below so that
    // an ApplicationShell handler registered for push/replace cannot
    // reject openApp/exitApp by returning false.
    final openApp = context.actionHandler.onOpenApp ?? _onOpenAppCallback;
    if (actionType == 'openApp' && openApp != null) {
      final appId = action['appId'] as String?;
      MCPLogger('NavigationActionExecutor')
          .debug('openApp: delegating to host callback');
      openApp(appId, route);
      return ActionResult.success();
    }
    final exit = exitOf(context.actionHandler);
    if (actionType == 'exitApp' && exit != null) {
      exit();
      return ActionResult.success();
    }

    // `openUrl` leaves the application, so it is never a route change:
    // no stack entry, no page lifecycle. Handled before the navigation
    // handlers below so a host handler registered for push/replace cannot
    // swallow it.
    if (actionType == 'openUrl') {
      return _openUrl(action, context);
    }

    // Then try custom navigation handlers
    var handler = context.navigationHandler;
    MCPLogger('NavigationActionExecutor')
        .debug('Context handler: ${handler != null}');
    if (handler == null && context.renderer.navigationHandler != null) {
      handler = context.renderer.navigationHandler;
      MCPLogger('NavigationActionExecutor')
          .debug('Using renderer handler: ${handler != null}');
    }
    handler ??= context.actionHandler.navigationHandler;
    if (handler == null) {
      handler = _globalNavigationHandler;
      MCPLogger('NavigationActionExecutor')
          .debug('Using global handler: ${handler != null}');
    }

    // If a custom handler is available it gets first refusal.
    //
    // `false` means "not mine" — the shell's handler says so in its own
    // comment, returning false for any route its tab strip does not carry.
    // Reading that as a rejection ended navigation there: a page declared in
    // `routes` but not pinned to a tab could not be reached from a button, a
    // scan, or a deep link, and the author got nothing on screen and nothing
    // in the log. Fall through to the navigator instead, which is what the
    // handler expected to happen.
    if (handler != null) {
      final navParams = Map<String, dynamic>.from(params ?? {});
      if (index != null) {
        navParams['index'] = index;
      }
      if (handler(actionType, route ?? '', navParams)) {
        return ActionResult.success();
      }
    }

    // A move from inside an embedded definition belongs to that definition
    // (02 §2.13.1): its view takes what it can, and what it cannot is
    // reported — never performed on the embedder's navigator, which moved the
    // screen around the view instead. `pop` from where the view started is
    // the one move that leaves it.
    if (context.embedPath.isNotEmpty && actionType != 'pop') {
      return ActionResult.error('navigation.$actionType: "${route ?? ''}" is '
          'not a route of the embedded definition');
    }

    // Otherwise, use the global navigator key for actual navigation
    MCPLogger('NavigationActionExecutor')
        .debug('Getting navigatorKey from NavigationService');
    MCPLogger('NavigationActionExecutor').debug('NavigatorKey: $navigatorKey');
    MCPLogger('NavigationActionExecutor')
        .debug('NavigatorKey hashCode: ${navigatorKey.hashCode}');

    final navigatorState = navigatorFor(context);
    MCPLogger('NavigationActionExecutor')
        .debug('Navigator currentState: $navigatorState');

    if (navigatorState == null) {
      MCPLogger('NavigationActionExecutor')
          .debug('Navigator state is null - navigation not possible');
      MCPLogger('NavigationActionExecutor')
          .debug('NavigationService instance: ${NavigationService.instance}');
      MCPLogger('NavigationActionExecutor').debug(
          'NavigationService navigatorKey: ${NavigationService.instance.navigatorKey}');
      MCPLogger('NavigationActionExecutor').debug(
          'NavigationService navigatorKey hashCode: ${NavigationService.instance.navigatorKey.hashCode}');
      // The rule for an action: perform it, or report that it was
      // not performed. This answered SUCCESS for a navigation that never
      // happened — the source comment said "to avoid breaking the app" — so a
      // document could not tell "navigated" from "there was nowhere to go",
      // and a typo in `action` was indistinguishable from a working route on
      // any headless host. An ActionResult.error breaks nothing: it is the
      // channel the document's own `onError` already reads.
      return ActionResult.error(
          'navigation.$actionType: no navigator is attached to this host');
    }

    // The action's own `transition` stands in for the route's (16 §16.3).
    final declared = context.resolve<Object?>(action['transition']);
    final transition = RouteTransition.read(declared is Map
        ? {
            for (final entry in declared.entries)
              entry.key: context.resolve<Object?>(entry.value),
          }
        : null);
    final routes = context.routes;
    Future<Object?> moving(Future<Object?> Function() push) =>
        routes == null ? push() : routes.withTransition(transition, push);

    try {
      switch (actionType) {
        case 'push':
          await moving(() =>
              navigatorState.pushNamed(route!, arguments: params));
          break;
        case 'replace':
          await moving(() =>
              navigatorState.pushReplacementNamed(route!, arguments: params));
          break;
        case 'pop':
          navigatorState.pop(params);
          break;
        case 'popToRoot':
          navigatorState.popUntil((route) => route.isFirst);
          break;
        case 'pushAndClear':
          // Push new route and remove all previous routes from the stack
          await moving(() => navigatorState.pushNamedAndRemoveUntil(
                route!,
                (route) => false,
                arguments: params,
              ));
          break;
        case 'openApp':
          // Transition from dashboard rendering mode to full
          // application rendering. When a host callback is registered the
          // launcher handles the transition (e.g. push /app/:id via
          // go_router). Otherwise fall back to the internal Navigator for
          // in-runtime dashboards.
          // The host callback was already taken at the top of this method,
          // and nothing between there and here can register one (the fields
          // are static and the path has no await). So reaching this case
          // means there is no callback: the in-runtime dashboard transition
          // is the only thing left to do.
          final appRoute = route ?? '/';
          final appParams = Map<String, dynamic>.from(params ?? {});
          MCPLogger('NavigationActionExecutor')
              .debug('openApp: transitioning to app route: $appRoute');
          await moving(() => navigatorState.pushNamedAndRemoveUntil(
                appRoute,
                (route) => false,
                arguments: appParams,
              ));
          break;
        case 'exitApp':
          // Same: an exit callback would have been called and returned above,
          // so there is nothing to call here.
          break;
        case 'setIndex': // Index-based navigation for tabs/bottom nav
          // setIndex requires a navigation handler (e.g., ApplicationShell)
          // and an index parameter per spec
          if (index == null) {
            return ActionResult.error('setIndex requires an index parameter');
          }
          return ActionResult.error(
              'setIndex requires a navigation handler (e.g., ApplicationShell)');

        default:
          return ActionResult.error('Unknown navigation action: $actionType');
      }

      MCPLogger('NavigationActionExecutor')
          .debug('Navigation completed: $actionType to $route');
      return ActionResult.success();
    } catch (e) {
      MCPLogger('NavigationActionExecutor').error('Navigation error: $e');
      return ActionResult.error('Navigation failed: $e');
    }
  }
}

/// Executes state actions
///
/// All mutations tag the resulting [StateChangeEvent] with source = `'action'`
/// ("User-triggered via a `state` action"). Hosts watching the
/// state change stream can therefore distinguish author-driven mutations
/// from tool-merge / subscription / system updates.
class StateActionExecutor extends ActionExecutor {
  /// What the application's `security.state` answers to a write at
  /// [binding] (07 §7.4.1); null where it goes through. A document that
  /// declares a version before 1.5 writes as it always has.
  static ActionResult? _heldState(String binding, RenderContext context) {
    final document = context.documentScope;
    final protection = document.stateProtection;
    if (identical(protection, StateProtection.none)) return null;
    if (!DslRule.protectedState.holds(document.dslVersion)) return null;
    if (protection.isReadOnly(binding)) {
      return ActionResult.error(
        'State path "$binding" is read-only: the application lists it under '
        '`security.state.readOnlyPaths`',
        errorCode: 'READ_ONLY_BINDING',
      );
    }
    if (!protection.isProtected(binding)) return null;
    final part = context.capabilities.permissions;
    if (part is! ProtectedStatePort) {
      return ActionResult.error(
        'State path "$binding" is protected and the host provides no part '
        'that holds a trust level',
        errorCode: HostErrorCodes.unsupported,
      );
    }
    if ((part as ProtectedStatePort)
        .admitsProtectedState(document.permission)) {
      return null;
    }
    return ActionResult.error(
      'State path "$binding" is protected and needs elevated trust',
      errorCode: HostErrorCodes.permissionDenied,
    );
  }

  /// How far `increment` and `decrement` go.
  static num _amountOf(Map<String, dynamic> action, RenderContext context) {
    final amount =
        context.resolve<dynamic>(action['amount'] ?? action['value']);
    return switch (amount) {
      null => 1,
      num() => amount,
      _ => num.parse('$amount'),
    };
  }

  // Source classification for `state` actions.
  static const String _source = 'action';

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final actionType = action['action'] as String? ?? 'set';
    final binding = action['binding'] as String? ?? action['path'] as String?;

    if (binding == null) {
      // Reported, not thrown. The exception used to travel out of
      // `ActionHandler.execute` into whatever tapped the button, so a document
      // that forgot `binding` took the page down — the harshest possible
      // answer to a typo, and not one the DSL asks for.
      return ActionResult.error('state.$actionType requires `binding`');
    }

    // `entry.*` and `identity.*` are read-only. They describe how the
    // viewer arrived and who they are; a document that could assign them could
    // draw itself a steward affordance it was never granted. Rejecting here
    // rather than silently dropping the write keeps the failure visible to the
    // author instead of surfacing later as a binding that never changed.
    if (EntryStateKeys.isReadOnly(binding)) {
      return ActionResult.error(
        'State path "$binding" is read-only (MCP UI DSL 8.9.2)',
        errorCode: 'READ_ONLY_BINDING',
      );
    }
    final refused = _heldState(binding, context);
    if (refused != null) return refused;

    try {
      switch (actionType) {
        case 'set':
          final value = context.resolve(action['value']);
          context.setValue(binding, value, source: _source);
          break;

        case 'increment':
          final amount = _amountOf(action, context);
          final current = context.getValue(binding) as num? ?? 0;
          context.setValue(binding, current + amount, source: _source);
          break;

        case 'decrement':
          final amount = _amountOf(action, context);
          final current = context.getValue(binding) as num? ?? 0;
          context.setValue(binding, current - amount, source: _source);
          break;

        case 'toggle':
          final current = context.getValue(binding) as bool? ?? false;
          context.setValue(binding, !current, source: _source);
          break;

        case 'append':
        case 'push': // Alias for append (ActionSpecRegistry compatibility)
          final value = context.resolve(action['value']);
          final current = context.getValue(binding) as List? ?? [];
          if (value is List) {
            context.setValue(binding, [...current, ...value], source: _source);
          } else {
            context.setValue(binding, [...current, value], source: _source);
          }
          break;

        case 'pop': // Remove last element from list (ActionSpecRegistry compatibility)
          final currentList = context.getValue(binding) as List?;
          if (currentList != null && currentList.isNotEmpty) {
            final newList = List.from(currentList)..removeLast();
            context.setValue(binding, newList, source: _source);
          }
          break;

        case 'remove':
          // Support both value-based and index-based removal
          final index = context.resolve(action['index']);
          if (index != null) {
            // Index-based removal
            final indexNum =
                index is int ? index : int.tryParse(index.toString());
            if (indexNum != null) {
              final current = context.getValue(binding) as List? ?? [];
              if (indexNum >= 0 && indexNum < current.length) {
                final newList = List.from(current);
                newList.removeAt(indexNum);
                context.setValue(binding, newList, source: _source);
              }
            }
          } else {
            // Value-based removal
            final value = context.resolve(action['value']);
            final current = context.getValue(binding) as List? ?? [];
            final newList = List.from(current);
            final removeIndex = newList.indexOf(value);
            if (removeIndex != -1) {
              newList.removeAt(removeIndex);
            }
            context.setValue(binding, newList, source: _source);
          }
          break;

        case 'removeAt':
          // Support both 'index' and 'value' key names
          final index = (action['index'] ?? action['value']) as int?;
          if (index == null) {
            return ActionResult.error('Index is required for removeAt action');
          }
          final current = context.getValue(binding) as List? ?? [];
          if (index >= 0 && index < current.length) {
            final newList = List.from(current);
            newList.removeAt(index);
            context.setValue(binding, newList, source: _source);
          }
          break;

        default:
          return ActionResult.error('Unknown state action: $actionType');
      }

      return ActionResult.success();
    } catch (e) {
      return ActionResult.error(e.toString());
    }
  }
}

/// Executes resource actions
class ResourceActionExecutor extends ActionExecutor {
  /// Subscriptions that end with the page that made them (04 §4.5).
  final Map<Object, LiveRun> _tied = {};

  /// Tells the engine where the resource action on [uri] ran, so that what
  /// the host reads for it is written there (04 §4.5).
  void _notePlace(String uri, String binding, RenderContext context) {
    final engine = context.engine;
    if (engine is RuntimeEngine) {
      engine.noteResourcePlace(uri, binding, context.stateManager);
      engine.noteResourceVersion(uri, context.documentScope.dslVersion);
    }
  }

  /// Notes the subscription [key]: with `autoUnsubscribe`, [release] runs
  /// when the page or view that declared it is removed. The last subscribe
  /// to a uri says how long it lives.
  void _keep(Object key, Map<String, dynamic> action, RenderContext context,
      FutureOr<void> Function() release) {
    _letGo(key);
    if (readBool(action['autoUnsubscribe'], context) != true) return;
    _tied[key] = context.actionHandler.runs.add(
      context.documentScope,
      id: 'resource:$key',
      onEnd: (_) async {
        _tied.remove(key);
        try {
          await release();
        } catch (e, stack) {
          _logger.error('Unsubscribe of $key failed', e, stack);
        }
      },
    );
  }

  /// The subscription [key] is over, or another takes its place.
  void _letGo(Object key) => _tied.remove(key)?.done();

  /// Live origin subscriptions, per scope, keyed by origin and uri.
  ///
  /// Held on the executor rather than the engine: the engine's registry is the
  /// app's own, and mixing the two would have an unsubscribe on one origin tear
  /// down another's watch of the same uri — two devices commonly serve the same
  /// resource name.
  ///
  /// Per scope (its [StateManager]) as well: two embedded views of the same
  /// definition — the outgoing and the incoming one when the tile is rebuilt,
  /// or the same device shown twice — each hold their own watch. Keyed by
  /// origin and uri alone, the incoming view's subscribe replaced the outgoing
  /// one's watch and the outgoing view's `onUnmount` then cancelled the
  /// incoming one's, so the tile stopped updating with nothing reported.
  static final Expando<Map<String, void Function()>> _originSubscriptions =
      Expando<Map<String, void Function()>>('originSubscriptions');

  static Map<String, void Function()> _subscriptionsOf(RenderContext context) =>
      _originSubscriptions[context.stateManager] ??=
          <String, void Function()>{};

  static String _originKey(Map<String, dynamic> origin, String uri) =>
      '${origin['connection']}|$uri';

  Future<ActionResult> _resourceThroughOrigin(
    Map<String, dynamic> action,
    RenderContext context,
    String actionType,
    String uri,
    Map<String, dynamic> origin,
  ) async {
    final key = _originKey(origin, uri);

    final subscriptions = _subscriptionsOf(context);
    if (actionType == 'unsubscribe') {
      _letGo((subscriptions, key));
      subscriptions.remove(key)?.call();
      return ActionResult.success();
    }

    if (actionType == 'read') {
      // One shot, no watch left behind. Routed here for the same reason
      // subscribe is: reading through the app's own path returns the
      // embedder's resource under the embedded definition's uri, which is a
      // wrong answer rather than a missing one.
      final binding = action['binding'] as String? ?? uri;
      final read = context.originResourceReader;
      if (read == null) {
        _logger.error('Resource "$uri" is scoped to origin $origin but the '
            'host wired no origin resource reader');
        return ActionResult.error(
            'resource "$uri": this host cannot read from another origin');
      }
      try {
        final value = await read(origin, uri);
        context.setValue(binding, value);
        return ActionResult.success(data: value);
      } catch (e) {
        _logger.error('Read "$uri" on origin $origin failed: $e');
        return ActionResult.error('read "$uri" failed on origin: $e');
      }
    }

    final binding = action['binding'] as String?;
    if (binding == null) {
      return ActionResult.error('Binding is required for subscribe action');
    }
    final watch = context.originResourceWatcher;
    if (watch == null) {
      _logger.error('Resource "$uri" is scoped to origin $origin but the host '
          'wired no origin resource watcher');
      return ActionResult.error(
          'resource "$uri": this host cannot watch another origin');
    }

    // Re-subscribing the same uri replaces the previous watch rather than
    // stacking a second one, which would double every update.
    subscriptions.remove(key)?.call();
    try {
      final dispose = await watch(origin, uri, (contents) {
        context.setValue(binding, contents);
      });
      subscriptions[key] = dispose;
      _keep((subscriptions, key), action, context,
          () => subscriptions.remove(key)?.call());
      return ActionResult.success();
    } catch (e) {
      _logger.error('Subscribe to "$uri" on origin $origin failed: $e');
      final onSubscriptionError = _callbackOf(action['onSubscriptionError']);
      if (onSubscriptionError != null) {
        await context.actionHandler.execute(
          onSubscriptionError,
          context.createChildContext(variables: {
            'event': {'uri': uri, 'binding': binding, 'message': '$e'},
            'error': '$e',
          }),
        );
      }
      return ActionResult.error('subscribe "$uri" failed on origin: $e');
    }
  }

  /// The subscriptions actions hold through the host's [ResourcePort], by
  /// the state they write to and the resource.
  final Map<(StateManager, String), HeldResource> _held = {};

  /// Ends every subscription an action made through the host's part.
  void releaseHeld() {
    for (final held in _held.values.toList()) {
      held.close();
    }
    _held.clear();
  }

  Future<ActionResult> _resourceThroughPort(
    Map<String, dynamic> action,
    RenderContext context,
    String actionType,
    String uri,
    ResourcePort port,
  ) async {
    final origin = context.origin;
    final address = ResourceAddress(uri,
        serverId: context.documentScope.serverId,
        origin: origin == null ? null : Map<String, Object?>.from(origin));
    // Where the action ran is where its values are written (03 §3.4).
    final state = context.stateManager;
    final key = (state.application, address.key);

    if (actionType == 'unsubscribe') {
      _letGo(key);
      _held.remove(key)?.close();
      return ActionResult.success();
    }

    if (actionType == 'read') {
      final binding = action['binding'] as String? ?? uri;
      try {
        final value = await HeldResource.readOnce(port, address);
        state.write(binding, value, source: 'subscription');
        return ActionResult.success(data: value);
      } catch (thrown) {
        return _failed(thrown);
      }
    }

    final binding = action['binding'] as String?;
    if (binding == null) {
      return ActionResult.error('Binding is required for subscribe action');
    }
    // Subscribing to the same resource again takes the place of the
    // subscription before it.
    _held.remove(key)?.close();
    final version = context.documentScope.dslVersion;
    final engine = context.engine;
    var first = true;
    final held = HeldResource(port, address, (value) {
      state.write(binding, value, source: 'subscription');
      // The first value is the subscription's own read, not a change.
      if (!first && engine is RuntimeEngine) {
        engine.countResourceChange(uri, version);
      }
      first = false;
    });
    try {
      await held.open();
      _held[key] = held;
      _keep(key, action, context, () {
        if (identical(_held[key], held)) _held.remove(key);
        held.close();
      });
      return ActionResult.success();
    } catch (thrown, stack) {
      _logger.error('Resource subscribe failed for $uri', thrown, stack);
      final failure =
          _failed(thrown, 'Resource subscription failed for $uri: $thrown');
      final onSubscriptionError = _callbackOf(action['onSubscriptionError']);
      if (onSubscriptionError != null) {
        await context.actionHandler.execute(
          onSubscriptionError,
          context.createChildContext(variables: {
            'event': {
              'uri': uri,
              'binding': binding,
              'code': failure.errorCode,
              'message': thrown.toString(),
            },
          }),
        );
      }
      return failure;
    }
  }

  /// A `client://` address (08 §8.3): the host's side of the wire, wherever
  /// the document came from. A traversal is refused before anyone is asked.
  /// A `read` is taken whole by a host that registered the scheme's root
  /// (`client://file`) among its client actions, and otherwise read through
  /// the host's parts. Null where no part covers it and the host's resource
  /// handler is to answer.
  Future<ActionResult?> _clientResource(
    Map<String, dynamic> action,
    RenderContext context,
    String actionType,
    String uri,
  ) async {
    final parsed = ClientResourceSchemes.parse(uri);
    if (parsed == null) {
      return ActionResult.error('Path traversal not allowed: $uri',
          errorCode: 'INVALID_PATH');
    }
    if (actionType != 'read') return null;

    final binding = action['binding'] as String? ?? uri;
    ActionResult landed(Object? value) {
      context.setValue(binding, value);
      return ActionResult.success(data: value);
    }

    final capabilities = context.capabilities;
    final scope = context.documentScope;
    final root = 'client://${parsed.scheme}';
    final host = HostAction(
      context.hostGate,
      HostOperation(
        root,
        scope: scope,
        category: root == ClientResourceSchemes.file ||
                root == ClientResourceSchemes.workspace
            ? ClientPermissions.fileRead
            : null,
        target: HostTarget(path: parsed.path),
        params: {'uri': uri},
        surface: context.liveBuildContext,
        wait: context.actionGroup,
      ),
    );

    String? directory(String name) =>
        capabilities.deviceFacts?.fact(name, scope.permission)?.toString();
    HostRequest? asked;
    final resolver = ClientResourceResolver(
      files: capabilities.files,
      storage: capabilities.storage,
      scope: scope,
      userInitiated: host.operation.userInitiated,
      context: context.liveBuildContext,
      awaited: () => asked?.isAwaited ?? true,
    )
      ..workingDirectory = directory('workingDirectory')
      ..tempDirectory = directory('tempDirectory');
    final covered = switch (root) {
      ClientResourceSchemes.file => resolver.files != null,
      ClientResourceSchemes.workspace =>
        resolver.files != null && resolver.workingDirectory != null,
      ClientResourceSchemes.temp =>
        resolver.files != null && resolver.tempDirectory != null,
      ClientResourceSchemes.cache => resolver.storage != null,
      ClientResourceSchemes.asset => true,
      _ => false,
    };
    final handled =
        context.onResourceRead != null || context.onResourceSubscribe != null;

    // The host's resource handler is asked where no part covers the address,
    // and for an asset the app's own bundle does not hold.
    var isForHandler = false;
    final result = await host.through<ClientResourceResolver>(
        covered || handled ? resolver : null, uri, (resolver, request) async {
      asked = request;
      if (!covered) {
        isForHandler = true;
        return ActionResult.success();
      }
      final read = await resolver.resolve(uri);
      if (!read.success) {
        isForHandler = root == ClientResourceSchemes.asset && handled;
        final message = read.error ?? 'Failed to read $uri';
        return read.errorCode == null
            ? host.failed(message)
            : ActionResult.error(message, errorCode: read.errorCode);
      }
      // The payload lands as any resource's does (04 §4.5): JSON as its
      // value, other text as text, and binary as `{blob, mimeType}`.
      return ActionResult.success(
          data: read.isBinary
              ? <String, dynamic>{
                  'blob': read.content,
                  'mimeType': read.mimeType,
                }
              : read.mimeType == 'application/json'
                  ? read.jsonContent
                  : read.content);
    });
    if (isForHandler) return null;
    return result.success ? landed(result.data) : result;
  }

  static final _logger = MCPLogger('ResourceActionExecutor');

  /// A read waits for its answer under its cancellation handle (04 §4.15).
  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) =>
      action['action'] == 'read'
          ? _asGroup(context.actionHandler, action, context,
              (context, _) => _run(action, context))
          : _run(action, context);

  Future<ActionResult> _run(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    // Check if this is an HTTP-style resource action
    final method = action['method'] as String?;
    // Use 'binding' as primary key, fall back to 'target' for backward compatibility
    final target = action['binding'] as String? ?? action['target'] as String?;
    final resourceName = action['resource'] as String?;

    if (method != null && target != null) {
      // HTTP-style resource action
      _logger.debug('HTTP-style resource action: $method $target');

      // Call resource handler if available
      if (context.resourceHandler != null) {
        final data = action['data'];
        final result = await context.resourceHandler!(
            resourceName ?? 'default', method, target, data);

        // Bind result if specified
        final bindResult = action['bindResult'] as String?;
        if (bindResult != null) {
          context.setValue(bindResult, result);
        }

        return ActionResult.success(data: result);
      } else {
        return ActionResult.error('No resource handler configured');
      }
    }

    // Otherwise, handle subscription-style resource actions
    final actionType = action['action'] as String?;
    // `uri` is a string field like any other: a page that subscribes to
    // its own identifier writes `state://rider/{{rider}}`, and the runtime must
    // subscribe to the resolved address, not the template.
    final uri = context.resolve<String?>(action['uri']);

    _logger.debug(
        'ResourceActionExecutor called with action: $actionType, uri: $uri');

    if (actionType == null) {
      return ActionResult.error('Action is required for resource action');
    }

    // Read a declared resource again (03 §3.5.6): it is named, not addressed.
    if (actionType == 'refresh') {
      final name = context.resolve<dynamic>(action['name']);
      final declared = context.resources;
      if (name is! String || declared == null || !declared.declares(name)) {
        return ActionResult.error(
            'resource.refresh: no declared resource "$name"',
            errorCode: HostErrorCodes.notFound);
      }
      try {
        await declared.refresh(name);
        return ActionResult.success();
      } catch (thrown) {
        return _failed(thrown);
      }
    }

    if (uri == null) {
      return ActionResult.error('URI is required for resource action');
    }

    if (uri.startsWith('client://')) {
      final answered = await _clientResource(action, context, actionType, uri);
      if (answered != null) return answered;
    }

    // A subtree embedded by `view` watches its OWN origin's resources, not the
    // app's. Routed before the local path because the local
    // one silently succeeds against the wrong server: it registers a
    // subscription the app's own session will never receive updates for, and
    // the reading renders empty forever.
    // A host that supplies the resource part is asked through it, for the
    // document's own server and for another origin alike: the runtime
    // reads and writes at `binding` itself.
    final port = context.capabilities.resources;
    if (port != null &&
        const <String>{'subscribe', 'unsubscribe', 'read'}
            .contains(actionType)) {
      return _resourceThroughPort(action, context, actionType, uri, port);
    }

    final resourceOrigin = context.origin;
    if (resourceOrigin != null &&
        const <String>{'subscribe', 'unsubscribe', 'read'}
            .contains(actionType)) {
      return _resourceThroughOrigin(
          action, context, actionType, uri, resourceOrigin);
    }

    try {
      switch (actionType) {
        case 'subscribe':
          final binding = action['binding'] as String?;
          if (binding == null) {
            return ActionResult.error(
                'Binding is required for subscribe action');
          }

          // Register the subscription in the runtime engine
          if (context.engine != null) {
            context.engine.registerResourceSubscription(uri, binding);
            _notePlace(uri, binding, context);
          }

          // Call the resource subscribe handler. If the host throws (e.g.
          // connection refused, server returned an error), dispatch the
          // author-provided `onSubscriptionError` action and
          // bubble the failure up as an ActionResult.error.
          _logger.debug(
              'Checking onResourceSubscribe handler: ${context.onResourceSubscribe != null}');
          if (context.onResourceSubscribe != null) {
            try {
              _logger.debug(
                  'Calling onResourceSubscribe handler for $uri -> $binding');
              await context.onResourceSubscribe!(uri, binding);
              _logger.debug('onResourceSubscribe handler completed');
              _keep(uri, action, context, () async {
                context.engine?.unregisterResourceSubscription(uri);
                await context.onResourceUnsubscribe?.call(uri);
              });
            } catch (subscribeError, stack) {
              _logger.error(
                  'Resource subscribe failed for $uri', subscribeError, stack);
              // Roll back the registration since the host did not actually
              // start the subscription.
              if (context.engine != null) {
                context.engine.unregisterResourceSubscription(uri);
              }
              final onSubscriptionError =
                  _callbackOf(action['onSubscriptionError']);
              if (onSubscriptionError != null) {
                final errorContext = context.createChildContext(
                  variables: {
                    'event': {
                      'uri': uri,
                      'binding': binding,
                      'code': _failed(subscribeError).errorCode,
                      'message': subscribeError.toString(),
                    },
                  },
                );
                await context.actionHandler
                    .execute(onSubscriptionError, errorContext);
              }
              return _failed(subscribeError,
                  'Resource subscription failed for $uri: $subscribeError');
            }
          } else {
            // Reported, not logged and forgotten: a document that subscribes on a
            // host with no handler was told it had succeeded and then waited
            // for data nobody had asked for.
            _logger.warning('No resource subscribe handler configured');
            return _noWay(
                'resource.subscribe: this host has no resource subscribe handler');
          }
          break;

        case 'unsubscribe':
          _logger.debug('Processing unsubscribe for URI: $uri');
          _letGo(uri);

          // Unregister the subscription in the runtime engine
          if (context.engine != null) {
            context.engine.unregisterResourceSubscription(uri);
          }

          // Call the resource unsubscribe handler
          _logger.debug(
              'Checking onResourceUnsubscribe handler: ${context.onResourceUnsubscribe != null}');
          if (context.onResourceUnsubscribe != null) {
            _logger.debug('Calling onResourceUnsubscribe handler for $uri');
            await context.onResourceUnsubscribe!(uri);
            _logger.debug('onResourceUnsubscribe handler completed');
          } else {
            // Reported, not logged and forgotten: a document that unsubscribes on a
            // host with no handler was told it had succeeded and then waited
            // for data nobody had asked for.
            _logger.warning('No resource unsubscribe handler configured');
            return _noWay(
                'resource.unsubscribe: this host has no resource unsubscribe handler');
          }
          break;

        case 'read': // One-shot fetch — store result at binding
          final binding = action['binding'] as String? ?? uri;
          _logger.debug(
              'Processing read (one-shot) for URI: $uri -> binding: $binding');
          _notePlace(uri, binding, context);
          // Prefer the dedicated host callback when registered. Falls back
          // to `onResourceSubscribe` for hosts that register no read
          // callback.
          if (context.onResourceRead != null) {
            await context.onResourceRead!(uri, binding);
          } else if (context.onResourceSubscribe != null) {
            await context.onResourceSubscribe!(uri, binding);
            // The payload stays as it arrived (04 §4.5). A document below
            // the version of `resourcePayloadOnly` (01 §1.7.5.1) keeps the
            // first item of an array.
            final result = context.getValue(binding);
            if (!DslRule.resourcePayloadOnly
                    .holds(context.documentScope.dslVersion) &&
                result is List &&
                result.isNotEmpty) {
              context.setValue(binding, result.first);
            }
          } else {
            // Reported, not logged and forgotten: a document that reads on a
            // host with no handler was told it had succeeded and then waited
            // for data nobody had asked for.
            _logger.warning('No resource read handler configured');
            return _noWay(
                'resource.read: this host has no resource read handler');
          }
          break;

        case 'list': // Directory query — store list at binding
          final binding = action['binding'] as String? ?? uri;
          _logger.debug(
              'Processing list (collection) for URI: $uri -> binding: $binding');
          _notePlace(uri, binding, context);
          // Prefer the dedicated host callback when registered. Falls back
          // to `onResourceSubscribe`.
          if (context.onResourceList != null) {
            await context.onResourceList!(uri, binding);
          } else if (context.onResourceSubscribe != null) {
            await context.onResourceSubscribe!(uri, binding);
            // Ensure the binding holds a List even when the subscribe
            // callback wrote a scalar.
            final result = context.getValue(binding);
            if (result != null && result is! List) {
              context.setValue(binding, [result]);
            }
          } else {
            // Reported, not logged and forgotten: a document that lists on a
            // host with no handler was told it had succeeded and then waited
            // for data nobody had asked for.
            _logger.warning('No resource list handler configured');
            return _noWay(
                'resource.list: this host has no resource list handler');
          }
          break;

        default:
          return ActionResult.error('Unknown resource action: $actionType');
      }

      return ActionResult.success();
    } catch (e) {
      return _failed(e);
    }
  }

  /// The host has no way to do it (04 §4.5).
  static ActionResult _noWay(String message) =>
      ActionResult.error(message, errorCode: HostErrorCodes.unsupported);

  /// What the host threw: its own code where it names one with a
  /// [HostError], `FAILED` otherwise.
  static ActionResult _failed(Object thrown, [String? message]) =>
      thrown is HostError
          ? ActionResult.error(message ?? thrown.message,
              errorCode: thrown.code, errorDetails: thrown.details)
          : ActionResult.error(message ?? thrown.toString(),
              errorCode: HostErrorCodes.failed);
}

/// Executes batch actions
class BatchActionExecutor extends ActionExecutor {
  ActionHandler? _actionHandler;

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    if (_actionHandler == null) {
      return ActionResult.error('Action handler not configured');
    }

    final actions = action['actions'] as List<dynamic>?;
    if (actions == null) {
      return ActionResult.error('Actions list is required for batch');
    }
    // An empty list is a batch with nothing to do, which is what a document
    // that builds its actions from a filtered list produces. Treating that as
    // an authoring error made a correct document fail on an empty input; a
    // *missing* list is still an error, because that is a typo.
    if (actions.isEmpty) {
      return ActionResult.success();
    }

    // `parallel` is the older way to write `sequential: false` (§4.7.1).
    final parallel = !(readBool(action['sequential'], context) ??
        !(readBool(action['parallel'], context) ?? false));
    final stopOnError = readBool(action['stopOnError'], context) ?? false;

    final handler = _actionHandler!;
    try {
      return await _asGroup(handler, action, context, (context, over) async {
        if (parallel) {
          final results = await _atOnce(handler, actions, context);
          for (final result in results) {
            if (over(result)) return result;
          }
          if (stopOnError && results.any((result) => !result.success)) {
            return ActionResult.error('One or more actions failed');
          }
          return ActionResult.success();
        }
        return await _inOrder(handler, actions, context, over,
                stopOnError: stopOnError) ??
            ActionResult.success();
      });
    } catch (e) {
      return ActionResult.error(e.toString());
    }
  }
}

/// Executes conditional actions
class ConditionalActionExecutor extends ActionExecutor {
  ActionHandler? _actionHandler;

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    if (_actionHandler == null) {
      return ActionResult.error('Action handler not configured');
    }

    final condition = action['condition'] as String?;
    if (condition == null) {
      return ActionResult.error('Condition is required for conditional action');
    }

    try {
      // Evaluate condition
      final conditionResult = context.resolve<bool>(condition);

      if (conditionResult) {
        final thenAction = _callbackOf(action['then']);
        if (thenAction != null) {
          return await _actionHandler!.execute(thenAction, context);
        }
      } else {
        final elseAction = _callbackOf(action['else']);
        if (elseAction != null) {
          return await _actionHandler!.execute(elseAction, context);
        }
      }

      return ActionResult.success();
    } catch (e) {
      return ActionResult.error(e.toString());
    }
  }
}

/// Executes dialog actions
class DialogActionExecutor extends ActionExecutor {
  static final _logger = MCPLogger('DialogActionExecutor');

  /// One per executor — one per runtime. A process-wide service made "one
  /// dialog at a time" span every runtime on screen: a dialog open in one
  /// document refused the next one in another.
  final _dialogService = DialogService();

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext opener,
  ) async {
    // A dialog stands over the page, not in what opened it: a tap in it does
    // not reach the button that opened it.
    final context = opener.withEventNode(null);
    final dialog = action['dialog'] as Map<String, dynamic>?;

    if (dialog == null) {
      return ActionResult.error('Dialog configuration is required');
    }

    final dialogType =
        _canonicalDialogType(dialog['type'] as String? ?? 'alert');
    const surfaces = DialogSurfaces();
    final p = <String, dynamic>{...dialog, DialogSurfaces.raised: true};
    // `isDismissible` is the sheet's own name for it.
    final dismissible = surfaces.boolOf(
            (dialogType == 'bottomSheet' ? dialog['isDismissible'] : null) ??
                dialog['dismissible'],
            context) ??
        true;

    _dialogService.navigatorResolver = () => navigatorFor(context);

    // One dialog at a time: the service refuses a second one and answers
    // null, the answer a dismissed dialog gives. Two taps in quick
    // succession, or a batch declaring two dialogs, would leave the document
    // believing the person had been asked.
    if (_dialogService.isShowing && dialogType != 'snackBar') {
      return ActionResult.error(
        'dialog.$dialogType: another dialog is already open, so this one was '
        'not shown',
      );
    }

    final exit = DialogExit(() => navigatorFor(context)?.pop());

    /// The surface follows state while it is open, as a page does.
    Widget live(
      BuildContext shown,
      Widget Function(RenderContext context) draw,
    ) {
      exit.route ??= ModalRoute.of(shown);
      return ListenableBuilder(
        listenable: context.stateManager,
        builder: (at, _) => draw(context.withBuildContext(at)),
      );
    }

    Future<void> run(Object? raw) async {
      final action = _callbackOf(context.resolve<Object?>(raw));
      if (action != null) await context.actionHandler.execute(action, context);
    }

    try {
      bool? result;

      switch (dialogType) {
        case 'alert':
        case 'simple':
          // With nothing to choose from it says what it has to say.
          final options = context.resolve<Object?>(dialog['options']);
          final chooses = dialogType == 'simple' &&
              ((options is List && options.isNotEmpty) ||
                  dialog['children'] is List);
          await _dialogService.present<void>(
            (shown) => live(
              shown,
              (at) => chooses
                  ? surfaces.simple(p, at, exit: exit)
                  : surfaces.alert(p, at, exit: exit),
            ),
            barrierDismissible: dismissible,
          );
          result = true;
          break;

        case 'bottomSheet':
          if (!DialogSurfaces.hasContent(p)) break;
          result = await _dialogService.presentSheet<bool>(
            (shown) => live(shown, (at) => surfaces.sheetBody(p, at)),
            isDismissible: dismissible,
            enableDrag: surfaces.boolOf(dialog['enableDrag'], context) ?? true,
            backgroundColor: surfaces.parseColor(
                context.resolve(dialog['color'] ?? dialog['backgroundColor']),
                context),
            elevation: surfaces.dimensionOf(dialog['elevation'], context),
            shape: DialogSurfaces.shapeOf(dialog['shape'], context,
                radius: 16, topOnly: true),
            clipBehavior: dialog['clipBehavior'] == null
                ? null
                : DialogSurfaces.clipOf(dialog['clipBehavior'], context),
            constraints:
                surfaces.constraintsOf(dialog['constraints'], context),
          );
          await run(dialog['onClosing']);
          await exit.route?.completed;
          break;

        case 'custom':
          if (!DialogSurfaces.hasContent(p)) break;
          result = await _dialogService.present<bool>(
            (shown) => live(shown, (at) => surfaces.custom(p, at)),
            barrierDismissible: dismissible,
          );
          break;

        case 'snackBar':
          final navigatorContext = navigatorFor(context)?.context;
          if (navigatorContext != null) {
            surfaces.showBar(
                ScaffoldMessenger.of(navigatorContext), p, context);
          }
          result = true;
          break;

        default:
          return ActionResult.error('Unknown dialog type: $dialogType');
      }

      // A bar tells of its end itself, once it has gone.
      if (dialogType != 'snackBar' && !exit.chosen) {
        await run(dialog['onClose']);
      }

      // `onDismiss` belongs to the action: nothing was answered.
      if (result == null) await run(action['onDismiss']);

      return ActionResult.success(data: result);
    } catch (e) {
      _logger.error('Error showing dialog: $e');
      return ActionResult.error(e.toString());
    }
  }

  /// Maps canonical dialog widget type names to internal
  /// short-form keys used by the switch above.
  String _canonicalDialogType(String raw) {
    switch (raw) {
      case 'alertDialog':
      case 'alert':
        return 'alert';
      case 'simpleDialog':
      case 'simple':
        return 'simple';
      case 'customDialog':
      case 'custom':
        return 'custom';
      case 'bottomSheet':
        return 'bottomSheet';
      case 'snackBar':
        return 'snackBar';
      default:
        return raw;
    }
  }
}

/// Wrapper executor for v1.1 client actions
class ClientActionExecutorWrapper extends ActionExecutor {
  final ClientActionHandler _clientHandler;

  ClientActionExecutorWrapper(this._clientHandler);

  /// The handler client actions are executed by.
  ClientActionHandler get clientHandler => _clientHandler;

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final type = action['type'];
    // Every client action waits for the host, and the host may ask a person
    // first (04 §4.15).
    final result = type is String
        ? await _cancellable(type, action, context)
        : await _clientHandler.execute(action, context);

    // `bindResult` works here too, as it does for `tool` actions.
    //
    // It did not, and the gap was invisible from the DSL: a document could
    // read a file, take a clipboard value or fetch a stored key and then had
    // no way to put the answer on screen. Every other action that returns
    // something binds it, so the omission read as a broken binding rather than
    // a missing feature.
    //
    // Only on success: binding an error's null over a previous value would
    // erase what the user is looking at.
    final bindResult = action['bindResult'] as String?;
    if (bindResult != null && result.success) {
      context.setValue(bindResult, result.data);
    }
    return result;
  }

  /// Runs the action under its cancellation handle (§4.15). Its `timeout` is the host's to keep: it runs from the call to
  /// the host, not from a confirmation a person is still reading.
  Future<ActionResult> _cancellable(
    String type,
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final outcome = await _waitInFlight(context.actionHandler, action, context,
        type, (run) => _clientHandler.execute(action, context, wait: run));
    switch (outcome.kind) {
      case _WaitKind.result:
        final result = outcome.value as ActionResult;
        final onTimeout = _callbackOf(action['onTimeout']);
        if (result.errorCode == ActionResult.timeoutCode &&
            onTimeout != null) {
          await DispatchOrigin.run(DispatchOrigin.timer,
              () => context.actionHandler.execute(onTimeout, context));
        }
        return result;
      case _WaitKind.failure:
        // ignore: only_throw_errors
        throw outcome.value as Object;
      case _WaitKind.cancelled:
        final onCancel = _callbackOf(action['onCancel']);
        if (onCancel != null) {
          await context.actionHandler.execute(onCancel, context);
        }
      case _WaitKind.timedOut:
      case _WaitKind.detached:
        break;
    }
    return ActionResult.error('"$type" was cancelled',
        errorCode: ActionResult.cancelledCode);
  }
}

/// Executes v1.1 channel actions (start, stop, toggle)
class ChannelActionExecutor extends ActionExecutor {
  static final _logger = MCPLogger('ChannelActionExecutor');

  static ActionResult _refused(String channel, ChannelRefused refused) =>
      ActionResult.error(
        refused.message,
        errorCode: refused.code,
        errorDetails: <String, dynamic>{'channel': channel},
      );

  /// External channel manager reference, set by runtime engine
  ChannelManager? channelManager;

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final type = action['type'] as String?;
    final channelName =
        resolveBindings(action['channel'], context)?.toString();

    if (type == null) {
      return ActionResult.error('Channel action type is required');
    }

    // Resolve the sub-operation. Canonical: bare form
    // `{type: 'channel', action: 'start'}`. Also accepted are the
    // dotted legacy `action: 'channel.start'` and the v1.1 flat
    // `type: 'channel.start'` forms — normalized to bare for dispatch.
    String op;
    if (type == 'channel') {
      final sub = action['action'] as String?;
      if (sub == null || sub.isEmpty) {
        return ActionResult.error(
            'Channel action requires an `action` sub-operation');
      }
      op = sub.startsWith('channel.') ? sub.substring('channel.'.length) : sub;
    } else if (type.startsWith('channel.')) {
      // Legacy flat shape: `{type: 'channel.start', ...}`.
      op = type.substring('channel.'.length);
    } else {
      return ActionResult.error('Unknown channel type: $type');
    }

    if (channelName == null || channelName.isEmpty) {
      return ActionResult.error('Channel name is required for channel.$op');
    }

    // An embedded definition acts on its own channels, and on one of the
    // document around it where it declares none of that name.
    final manager = context.channels?.holderOf(channelName) ?? channelManager;
    if (manager == null) {
      _logger.warning('No ChannelManager available for channel.$op');
      return ActionResult.error('ChannelManager not configured');
    }

    if (!manager.hasChannel(channelName)) {
      // Reported, not skipped. The log line existed, but the *document* was
      // told the action succeeded: `channel.start` on a channel that was
      // never declared left a page waiting for data that could not arrive,
      // with `onError` never firing because nothing failed. There is a
      // result shape for this, and a host that wants to shrug can ignore it.
      _logger.warning('Channel not found: $channelName');
      return ActionResult.error(
        'Channel "$channelName" is not declared, so channel.$op has nothing '
        'to act on.',
        errorCode: 'NOT_FOUND',
        errorDetails: <String, dynamic>{'channel': channelName, 'action': op},
      );
    }

    try {
      switch (op) {
        case 'start':
          return await _start(manager, channelName, action, context);

        case 'stop':
          await manager.stopChannel(channelName);
          _logger.debug('Channel stopped: $channelName');
          return ActionResult.success();

        case 'toggle':
          // A toggle that stops ends the run under the callbacks of the
          // action that started it and starts none, so it attaches none
          // of its own (08 §8.6.4). A toggle that starts is a start.
          if (manager.isRunning(channelName)) {
            await manager.stopChannel(channelName);
            _logger.debug('Channel toggled off: $channelName');
            return ActionResult.success();
          }
          return await _start(manager, channelName, action, context);

        case 'restart':
          try {
            await manager.stopChannel(channelName);
          } on Object catch (error) {
            // The run is over whether or not its transport closed cleanly.
            _logger.warning('Channel $channelName did not close: $error');
          }
          return await _start(manager, channelName, action, context);

        case 'send':
          // What is sent is the action's `payload` (08 §8.6.3); `data` is
          // the same field under the name earlier documents wrote.
          final data = resolveBindings(
              action.containsKey('payload') ? action['payload'] : action['data'],
              context);
          _logger.debug('Channel send to $channelName: $data');
          await manager.sendToChannel(channelName, data);
          return ActionResult.success();

        default:
          return ActionResult.error('Unknown channel sub-action: $op');
      }
    } catch (e) {
      _logger.error('Channel action error: $e');
      // The failure carries the code the host named, or the one of a
      // failure it did not name (08 §8.2.5): `FAILED` for a document that
      // declares 1.5, none for an earlier one.
      return ActionResult.error(
        e is HostError ? e.message : 'Channel action failed: $e',
        // What a channel of this type cannot do is told apart from what
        // failed, as the channel's own `onError` tells it.
        errorCode: e is HostError
            ? e.code
            : e is UnsupportedError
                ? HostErrorCodes.unsupported
                : manager.holds(DslRule.failureCodes, channelName)
                    ? HostErrorCodes.failed
                    : null,
        errorDetails: <String, dynamic>{'channel': channelName},
      );
    }
  }

  /// Starts [channelName] for [action]. The callbacks [action] wrote are
  /// those of the run it starts (08 §8.6.4): a channel that is running
  /// keeps the run it has, with the callbacks of the action that started
  /// it, and the start changes nothing.
  Future<ActionResult> _start(
    ChannelManager manager,
    String channelName,
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final starts = !manager.isRunning(channelName);
    if (starts) {
      // Kept with the run, which may outlive the widget it was started from.
      final from = context.documentScope;
      manager.startsFrom(channelName,
          scope: from, surface: context.liveBuildContext);
      manager.startsWith(
        channelName,
        action,
        // Where the action ran: its list item, its embedded view, its page.
        scope: (callback, variables) => DispatchOrigin.run(
            DispatchOrigin.runtime,
            () => context.actionHandler.execute(
                callback,
                context.createChildContext(variables: variables)
                  ..documentScope = from)),
      );
      final id = resolveBindings(action['id'], context);
      if (id is String && id.isNotEmpty) manager.nameRun(channelName, id);
    }
    final run = manager.runOf(channelName);
    final refused = await manager.startChannel(channelName);
    if (refused != null) return _refused(channelName, refused);
    if (starts && manager.runOf(channelName) == run) {
      manager.startedWith(channelName, action);
    }
    _logger.debug('Channel started: $channelName');
    return ActionResult.success();
  }
}

/// Executes multiple actions in parallel (v1.1)
class ParallelActionExecutor extends ActionExecutor {
  ActionHandler? _actionHandler;

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    if (_actionHandler == null) {
      return ActionResult.error('Action handler not configured');
    }

    final actions = action['actions'] as List<dynamic>?;
    if (actions == null || actions.isEmpty) {
      return ActionResult.error('Actions list is required for parallel');
    }

    final handler = _actionHandler!;
    try {
      return await _asGroup(handler, action, context, (context, over) async {
        final results = await _atOnce(handler, actions, context);
        for (final result in results) {
          if (over(result)) return result;
        }
        final hasError = results.any((result) => !result.success);

        // Execute onAnyError callback if any action errored
        if (hasError) {
          final onAnyError = _callbackOf(action['onAnyError']);
          if (onAnyError != null) await handler.execute(onAnyError, context);
        }

        // Execute onAllComplete callback after all parallel actions complete
        final onAllComplete = _callbackOf(action['onAllComplete']);
        if (onAllComplete != null) {
          await handler.execute(onAllComplete, context);
        }

        return hasError
            ? ActionResult.error('One or more parallel actions failed')
            : ActionResult.success();
      });
    } catch (e) {
      return ActionResult.error(e.toString());
    }
  }
}

/// Executes multiple actions sequentially with ordering guarantees (v1.1)
class SequenceActionExecutor extends ActionExecutor {
  ActionHandler? _actionHandler;

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    if (_actionHandler == null) {
      return ActionResult.error('Action handler not configured');
    }

    final actions = action['actions'] as List<dynamic>?;
    if (actions == null || actions.isEmpty) {
      return ActionResult.error('Actions list is required for sequence');
    }

    // Default stopOnError to true for sequence (Spec v1.0 L2976)
    final stopOnError = action['stopOnError'] as bool? ?? true;

    final handler = _actionHandler!;
    try {
      return await _asGroup(handler, action, context, (context, over) async {
        final ended = await _inOrder(handler, actions, context, over,
            stopOnError: stopOnError);
        if (ended != null) return ended;

        // Execute onComplete callback after all sequential actions complete
        final onComplete = _callbackOf(action['onComplete']);
        if (onComplete != null) await handler.execute(onComplete, context);

        return ActionResult.success();
      });
    } catch (e) {
      return ActionResult.error(e.toString());
    }
  }
}

/// Executes notification actions (v1.1)
/// `sound.play` / `sound.stop`.
///
/// The runtime resolves the binding and the scheme and hands the host
/// a reference; producing the sound is the host's power. With no [SoundPort]
/// wired the action does NOT quietly succeed — it reports, because a beep that
/// silently does nothing is indistinguishable from a device with the volume
/// down, and the author has no way to learn which one they shipped.
class SoundActionExecutor extends ActionExecutor {
  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final type = action['type'] as String?;
    final port = context.capabilities.sound;

    if (type == 'sound.stop') {
      if (port == null) {
        return ActionResult.error(
            const CapabilityUnavailable(RuntimeCapability.sound).toString());
      }
      await port.stop(id: context.resolve<String?>(action['id']));
      return ActionResult.success();
    }

    final rawSource = action['source'];
    final resolved =
        rawSource is String ? context.resolve<String>(rawSource) : rawSource;
    final ref = AssetRef.parse(resolved);
    if (ref == null) {
      return ActionResult.error('sound.play requires a source (AssetRef)');
    }

    final loop = context.resolve<bool>(action['loop'] ?? false);
    final id = context.resolve<String?>(action['id']);
    if (loop && (id == null || id.isEmpty)) {
      // An unnamed loop cannot be stopped, so it is a document error
      // rather than a sound that plays until the app closes.
      return ActionResult.error('a looping sound.play requires an id');
    }

    if (port == null) {
      // The handler fires this action's `onError` for any error result, with
      // `event.code` / `event.message` — the shape every other action already
      // uses. Firing our own would be a second spelling of the same event.
      const failure = CapabilityUnavailable(RuntimeCapability.sound);
      return ActionResult.error(failure.toString(),
          errorCode: 'CAPABILITY_UNAVAILABLE');
    }

    try {
      await port.play(SoundRequest(
        source: ref,
        // A bundled beep is the normal case. The same reader that makes a
        // `bundle://` image appear is what lets it be heard.
        readBytes: () => context.assetResolver.bytesFor(ref),
        volume: (context.resolve<num?>(action['volume']) ?? 1.0).toDouble(),
        id: id,
        loop: loop,
      ));
      return ActionResult.success();
    } catch (e) {
      // A host refusal — a browser before the first gesture, a muted device, a
      // policy — is an error the document can see, never a rendering.
      return ActionResult.error(e.toString(), errorCode: 'SOUND_REFUSED');
    }
  }
}

/// `media.play` / `media.pause` / `media.toggle` / `media.seek`.
class MediaActionExecutor extends ActionExecutor {
  /// How long an action waits for a mounted player whose session is still
  /// opening. Past it the action fails rather than hanging the document.
  @visibleForTesting
  static Duration openWait = const Duration(seconds: 15);

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final type = action['type'] as String?;
    final id = context.resolve<String?>(action['id']);
    if (id == null || id.isEmpty) {
      return ActionResult.error('$type requires the target player id');
    }

    final registry = context.mediaRegistry;
    var session = registry?[id];
    final opening = session == null ? registry?.openingFor(id) : null;
    if (opening != null) {
      // The player is on screen and its session is not open yet. A document
      // cannot know when the host finishes opening, so the action waits for
      // it instead of finding nothing (spec 04 §4.9: it acts on a mounted
      // player).
      final outcome = await opening.outcome.timeout(openWait,
          onTimeout: () => MediaOpenOutcome.failed(
              TimeoutException('mediaPlayer "$id" did not open', openWait)));
      if (outcome.error != null) {
        return ActionResult.error(
          'mediaPlayer "$id" could not open: ${outcome.error}',
          errorCode: 'MEDIA_FAILED',
          errorDetails: <String, dynamic>{'id': id},
        );
      }
      session = outcome.session;
    }
    if (session == null) {
      // Naming a player that is not mounted and doing nothing would look
      // exactly like a player that is there and refusing.
      return ActionResult.error(
        'no mounted mediaPlayer with id "$id"',
        errorCode: 'MEDIA_TARGET_NOT_FOUND',
        errorDetails: <String, dynamic>{
          'id': id,
          'mounted': registry?.mountedIds.toList() ?? const <String>[],
        },
      );
    }

    try {
      switch (type) {
        case 'media.play':
          await session.play();
        case 'media.pause':
          await session.pause();
        case 'media.toggle':
          final playing = await session.playing.first.timeout(
              const Duration(milliseconds: 200),
              onTimeout: () => false);
          await (playing ? session.pause() : session.play());
        case 'media.seek':
          final seconds = context.resolve<num?>(action['position']);
          if (seconds == null) {
            return ActionResult.error('media.seek requires `position` seconds');
          }
          await session.seek(Duration(milliseconds: (seconds * 1000).round()));
        default:
          return ActionResult.error('unknown media action: $type');
      }
      return ActionResult.success();
    } catch (e) {
      return ActionResult.error(e.toString(), errorCode: 'MEDIA_FAILED');
    }
  }
}

class NotificationActionExecutor extends ActionExecutor {
  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final message = context.resolve<Object?>(action['message']);
    if (message == null || message == '') {
      return ActionResult.error('Message is required for notification action');
    }
    // A value that is no text shows nothing the document meant to say.
    if (message is! String) {
      return ActionResult.error(
          'The message of a notification resolves to $message, not to text');
    }

    final severity = readString(action['severity'], context) ?? 'info';
    final duration = readNumber(action['duration'], context)?.round() ?? 3000;
    final position = readString(action['position'], context) ?? 'bottom';
    // `actionButton` is an older name of `action`.
    final button =
        context.resolve<Object?>(action['action'] ?? action['actionButton']);

    try {
      final buildContext = context.buildContext;
      if (buildContext != null && buildContext.mounted) {
        SnackBarAction? snackBarAction;
        if (button is Map) {
          // `click` is an older name of `onTap`.
          final onTap =
              readAction(button['onTap'] ?? button['click'], context);
          snackBarAction = SnackBarAction(
            // An action the document left unlabelled has no label (spec 12
            // §12.11).
            label: readString(button['label'], context) ?? '',
            onPressed: () {
              if (onTap != null) context.handleAction(onTap);
            },
          );
        }

        final height = MediaQuery.sizeOf(buildContext).height;
        // A bar rises from the bottom edge; the others float this far above.
        final double? above = switch (position) {
          'top' => height - 150,
          'center' => (height - 48) / 2,
          _ => null,
        };
        final snackBar = SnackBar(
          content: Text(message),
          duration: Duration(milliseconds: duration),
          backgroundColor: _severityColor(severity),
          behavior: above == null
              ? SnackBarBehavior.fixed
              : SnackBarBehavior.floating,
          margin: above == null
              ? null
              : EdgeInsets.only(
                  bottom: max(0, above), left: 16, right: 16),
          action: snackBarAction,
        );
        ScaffoldMessenger.of(buildContext).showSnackBar(snackBar);
      }
      return ActionResult.success();
    } catch (e) {
      return ActionResult.error(e.toString());
    }
  }

  Color? _severityColor(String severity) {
    switch (severity) {
      case 'success':
        return const Color(0xFF4CAF50);
      case 'warning':
        return const Color(0xFFFF9800);
      case 'error':
        return const Color(0xFFF44336);
      case 'info':
      default:
        return null;
    }
  }
}

/// Executes animation actions (v1.1)
class AnimationActionExecutor extends ActionExecutor {
  static final _logger = MCPLogger('AnimationActionExecutor');

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final animAction = action['action'] as String? ?? 'play';
    final target = action['target'] as String?;

    if (target == null || target.isEmpty) {
      return ActionResult.error('Target is required for animation action');
    }

    _logger.debug('Animation action: $animAction on target: $target');

    // The declared form (16 §16.2) drives the widget itself.
    if (action['property'] != null ||
        action['animation'] != null ||
        action['animations'] != null) {
      return _play(action, context.resolve<String?>(target) ?? target, context);
    }

    // Animation actions are resolved at the widget level via animation controllers
    // Store the animation command in state for the target widget to pick up
    context.setValue('_animations.$target.action', animAction);
    if (action['duration'] != null) {
      context.setValue('_animations.$target.duration', action['duration']);
    }
    if (action['curve'] != null) {
      context.setValue('_animations.$target.curve', action['curve']);
    }

    return ActionResult.success();
  }

  static ActionResult _play(
    Map<String, dynamic> action,
    String target,
    RenderContext context,
  ) {
    final tracks = animationTracksOf(action, context);
    if (tracks.isEmpty) {
      return ActionResult.error(
          'The animation on "$target" names nothing to animate');
    }
    final widget = context.animations?.targetOf(target);
    if (widget == null) {
      return ActionResult.error(
        'No widget with the id "$target" is on screen',
        errorCode: 'ANIMATION_TARGET_NOT_FOUND',
      );
    }
    for (final track in tracks) {
      if (!widget.canDrive(track.property)) {
        return ActionResult.error(
            '"${track.property}" of "$target" cannot be animated');
      }
    }
    final onComplete =
        _callbackOf(context.resolve<Object?>(action['onComplete']));
    widget.play(
      tracks,
      onComplete: onComplete == null
          ? null
          : () => unawaited(context.actionHandler.execute(onComplete, context)),
    );
    return ActionResult.success();
  }
}

/// Executes cancel actions (v1.1) - cancels a running action by target ID
class CancelActionExecutor extends ActionExecutor {
  static final _logger = MCPLogger('CancelActionExecutor');
  ActionHandler? _actionHandler;

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final target = action['target'] as String?;

    if (target == null || target.isEmpty) {
      return ActionResult.error('Target is required for cancel action');
    }

    _logger.debug('Cancelling action: $target');

    final ended = _actionHandler?.runs.cancel(target) ?? 0;
    _logger.debug('Cancelled $ended running action(s) for $target');

    // Execute onCancel callback if provided
    final onCancel = _callbackOf(action['onCancel']);
    if (onCancel != null) {
      try {
        await context.handleAction(onCancel);
      } catch (e) {
        _logger.error('Error executing onCancel callback: $e');
      }
    }

    return ActionResult.success();
  }
}

/// Executes identity promotion and release.
///
/// Neither operation takes a credential nor returns one — the result says
/// only whether the transition occurred. A host that wired no promotion
/// handler makes both unsupported rather than failing, so a document written
/// against 8.9 degrades to its guest rendering (8.9.6).
class IdentityActionExecutor extends ActionExecutor {
  static final _logger = MCPLogger('IdentityActionExecutor');

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final type = action['type'] as String?;
    final String op;
    if (type == 'identity') {
      final sub = action['action'] as String?;
      if (sub == null || sub.isEmpty) {
        return ActionResult.error(
            'Identity action requires an `action` sub-operation');
      }
      op =
          sub.startsWith('identity.') ? sub.substring('identity.'.length) : sub;
    } else if (type == ActionTypes.identityPromote) {
      op = 'promote';
    } else if (type == ActionTypes.identityRelease) {
      op = 'release';
    } else {
      return ActionResult.error('Unknown identity action: $type');
    }

    final session = _sessionOf(context);
    if (session == null) {
      // No host support: unsupported, not an error the document must handle.
      _logger.debug('identity.$op ignored — no entry session on this runtime');
      return ActionResult.success(data: <String, dynamic>{
        'outcome': PromotionOutcome.unavailable.wireName,
        'supported': false,
        'changed': false,
      });
    }

    switch (op) {
      case 'promote':
        return _report(await session.promote(), session);
      case 'release':
        return _report(await session.release(), session);
      default:
        return ActionResult.error('Unknown identity action: identity.$op');
    }
  }

  /// Report a transition. `outcome` distinguishes a decline (ask again is
  /// reasonable) from an unavailable host (it is not) — collapsing both into
  /// "nothing happened" leaves a document unable to phrase either.
  ActionResult _report(IdentityPromotion result, EntrySession session) {
    return ActionResult.success(data: <String, dynamic>{
      'outcome': result.outcome.wireName,
      'supported': result.outcome != PromotionOutcome.unavailable,
      'changed': result.changed,
      'state': session.identity.state.wireName,
    });
  }

  /// The engine is typed dynamic on RenderContext to avoid a circular import,
  /// so the lookup is guarded rather than cast.
  EntrySession? _sessionOf(RenderContext context) {
    try {
      final session = context.engine?.entrySession;
      return session is EntrySession ? session : null;
    } catch (_) {
      return null;
    }
  }
}

/// Executes permission revoke actions (v1.1)
class PermissionRevokeActionExecutor extends ActionExecutor {
  static final _logger = MCPLogger('PermissionRevokeActionExecutor');

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    // Validate the sub-operation. Canonical:
    // `{type: 'permission', action: 'revoke', permissions: [...]}`.
    // Legacy: `{type: 'permission.revoke', permissions: [...]}`.
    final type = action['type'] as String?;
    final String op;
    if (type == 'permission') {
      final sub = action['action'] as String?;
      if (sub == null || sub.isEmpty) {
        return ActionResult.error(
            'Permission action requires an `action` sub-operation');
      }
      op = sub.startsWith('permission.')
          ? sub.substring('permission.'.length)
          : sub;
    } else if (type == 'permission.revoke') {
      op = 'revoke';
    } else {
      return ActionResult.error('Unknown permission type: $type');
    }
    if (op != 'revoke') {
      return ActionResult.error('Unknown permission sub-action: $op');
    }

    // Support plural 'permissions' (List) with fallback to singular 'permission'
    final List<String> permissions;
    final rawPermissions = action['permissions'];
    if (rawPermissions is List) {
      permissions = rawPermissions.cast<String>();
    } else {
      final permission = action['permission'] as String?;
      if (permission == null || permission.isEmpty) {
        return ActionResult.error(
            'Permission type is required for revoke action');
      }
      permissions = [permission];
    }

    if (permissions.isEmpty) {
      return ActionResult.error(
          'Permission type is required for revoke action');
    }

    // The grant itself is withdrawn first (spec 08 §8.7): stored grants are
    // cleared, running actions under it end refused, and channels that run
    // under it stop. The state write below then redraws what shows a status.
    // Revoking is the host's (06 §6.6.3): with no part to carry it out the
    // action fails, and nothing is marked revoked that nobody revoked.
    final scope = context.documentScope;
    final revoked = await HostAction(
      context.hostGate,
      HostOperation('permission',
          scope: scope, params: action, surface: context.liveBuildContext),
    ).through(context.capabilities.permissions, 'permission',
        (port, request) async {
      await port.revoke(request, permissions);
      return ActionResult.success();
    });
    if (!revoked.success) return revoked;
    final identity = scope.permission.identity;
    for (final permission in permissions) {
      _logger.debug('Revoked permission: $permission');
      // A host whose part tells of no revocations has it take effect too.
      context.actionHandler.runs.endRevoked(PermissionRevoked(
        PermissionRules.canonicalName(permission),
        serverId: identity,
        forUnnamed: identity == null,
      ));
      // Update permission state binding
      context.setValue('permissions.$permission.status', 'revoked');
    }

    return ActionResult.success();
  }
}

/// Executes event bus actions (v1.1) - emits events via EventBus
class EventActionExecutor extends ActionExecutor {
  static final _logger = MCPLogger('EventActionExecutor');

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final eventAction = action['action'] as String? ?? 'emit';
    final event = (action['event'] ?? action['name']) as String?;

    if (event == null || event.isEmpty) {
      return ActionResult.error('Event name is required for event action');
    }

    if (eventAction == 'emit') {
      final data = context.resolve<dynamic>(action['data']);
      _logger.debug('Emitting event: $event');
      // Store event data in state for listeners to pick up
      context.setValue('_events.$event.data', data);
      context.setValue(
          '_events.$event.timestamp', DateTime.now().toIso8601String());
      context.actionHandler.events.emit(event, data, context,
          bubble: readBool(action['bubble'], context) ?? false);
      return ActionResult.success();
    }

    return ActionResult.error('Unknown event action: $eventAction');
  }
}

/// Executes `{"type": "payment"}`.
///
/// Everything this class does is bookkeeping around a host call: resolve the
/// two declared fields, refuse where it must refuse, hand them over,
/// and map the outcome onto the result envelope. It never builds a URL, never
/// opens anything, and never decides that a payment happened.
/// `{"type": "location"}` — where this device is, once.
///
/// Single-shot by construction. There is no continuous form to implement,
/// because the DSL defines none: a document that could follow someone is
/// a different power from one that can ask where they are.
class LocationActionExecutor extends ActionExecutor {
  static final _logger = MCPLogger('LocationActionExecutor');

  ActionHandler? _actionHandler;

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final sub = action['action'] as String? ?? 'current';
    if (sub != 'current') {
      return ActionResult.error('Unknown location action: $sub');
    }

    // Only a person's act may ask. A lifecycle hook, a timer, a watcher or a
    // channel event asking would read the position of someone who did nothing.
    final origin = DispatchOrigin.current;
    if (origin != DispatchOrigin.act) {
      return ActionResult.error(
        'location answers only to an act; this dispatch came from '
        '${origin.name}',
        errorCode: 'LOCATION_UNAVAILABLE',
      );
    }

    // A widget that is no longer mounted is a document no longer being shown.
    final buildContext = context.buildContext;
    if (buildContext != null && !buildContext.mounted) {
      return ActionResult.error(
        'location is not available while the document is not rendered',
        errorCode: 'LOCATION_UNAVAILABLE',
      );
    }

    // An untrusted document renders and nothing more. Reading where the
    // person is is not rendering.
    final pm = _actionHandler?.permissionManager;
    if (pm != null && pm.trustLevel == TrustLevel.untrusted) {
      return ActionResult.error(
        'location is not available at trust level "untrusted"',
        errorCode: 'LOCATION_UNAVAILABLE',
      );
    }

    // Unknown spellings resolve to `coarse` rather than failing: the ceiling
    // is a safety property, and the safe reading of a value nobody recognises
    // is the narrower one.
    final precision = LocationPrecision.fromWire(
      context.resolve<String?>(action['precision']),
    );

    final port = context.capabilities.location;
    if (port == null) {
      // Reported, never a silent no-op.
      return ActionResult.error(
        const CapabilityUnavailable(RuntimeCapability.location,
                detail: 'this runtime does not claim the Location Profile')
            .toString(),
        errorCode: 'LOCATION_UNAVAILABLE',
      );
    }

    Object answer;
    try {
      answer = await port.locate(precision);
    } catch (e) {
      // Nothing was learned, so nothing is claimed.
      _logger.error('Location port threw: $e');
      answer = LocationFailure.unavailable;
    }

    if (answer is LocationFix) {
      // The ceiling is enforced here as well as in the host: a port that
      // answered finer than it was asked must not have that reach the
      // document, and the runtime is the last place that can tell.
      if (precision == LocationPrecision.coarse &&
          answer.precision == LocationPrecision.fine) {
        _logger.error('Location port answered finer than asked; refusing');
        return ActionResult.error(
          'the host answered with finer precision than the document asked for',
          errorCode: 'LOCATION_UNAVAILABLE',
        );
      }
      return ActionResult.success(data: {
        'latitude': answer.latitude,
        'longitude': answer.longitude,
        'accuracyMeters': answer.accuracyMeters,
        'precision': answer.precision.name,
        'at': answer.at.toUtc().toIso8601String(),
      });
    }

    if (answer == LocationFailure.denied) {
      // A refusal is an answer. The runtime does not re-ask.
      return ActionResult.error(
        'the person declined to share their location',
        errorCode: 'LOCATION_DENIED',
      );
    }
    return ActionResult.error(
      'a position could not be obtained',
      errorCode: 'LOCATION_UNAVAILABLE',
    );
  }
}

class PaymentActionExecutor extends ActionExecutor {
  static final _logger = MCPLogger('PaymentActionExecutor');

  ActionHandler? _actionHandler;

  @override
  Future<ActionResult> execute(
    Map<String, dynamic> action,
    RenderContext context,
  ) async {
    final sub = action['action'] as String? ?? 'checkout';
    if (sub != 'checkout') {
      return ActionResult.error('Unknown payment action: $sub');
    }

    // An untrusted document renders and nothing more. It names the seller, so
    // letting it through is letting it collect for a stranger. The level is
    // `basic` until the host sets another, whether or not the document
    // declares a permissions block; the manager is absent only where a host
    // replaced every client executor.
    final pm = _actionHandler?.permissionManager;
    if (pm != null && pm.trustLevel == TrustLevel.untrusted) {
      return ActionResult.error(
        'payment is not available at trust level "untrusted"',
        errorCode: 'PAYMENT_UNAVAILABLE',
      );
    }

    final itemId = context.resolve<String?>(action['itemId']);
    if (itemId == null || itemId.isEmpty) {
      return ActionResult.error('payment requires an itemId');
    }

    // Absent is a declaration, not a gap: a document served by a
    // device does not name who is paid, and the host resolves that party by
    // verifying the device. An empty string is the same statement as absent —
    // a binding that resolved to nothing must not become a party named "".
    final sellerValue = context.resolve<String?>(action['seller']);
    final seller =
        (sellerValue == null || sellerValue.isEmpty) ? null : sellerValue;

    // Carried only where the item is customer-priced, which the
    // surface knows and the runtime does not. What the runtime can refuse is a
    // value that is not a price at all.
    final amountValue = context.resolve<Object?>(action['amount']);
    num? amount;
    if (amountValue != null) {
      amount = amountValue is num ? amountValue : num.tryParse('$amountValue');
      if (amount == null) {
        return ActionResult.error(
            'payment amount is not a number: $amountValue');
      }
      if (amount <= 0) {
        return ActionResult.error('payment amount must be greater than zero');
      }
    }

    final port = context.capabilities.payment;
    if (port == null) {
      // Reported, never a silent no-op. A payment button that does
      // nothing is indistinguishable from a broken document.
      return ActionResult.error(
        const CapabilityUnavailable(RuntimeCapability.payment,
                detail: 'this runtime does not claim the Payment Profile')
            .toString(),
        errorCode: 'PAYMENT_UNAVAILABLE',
      );
    }

    PaymentOutcome outcome;
    try {
      outcome = await port.checkout(
        PaymentRequest(itemId: itemId, seller: seller, amount: amount),
      );
    } catch (e) {
      // The host may have presented the surface before failing, so this cannot
      // claim the payment did not happen. `unknown` is the honest answer.
      _logger.error('Payment port threw: $e');
      outcome = PaymentOutcome.unknown;
    }

    switch (outcome) {
      case PaymentOutcome.success:
        // Returning from the surface, not a settlement. Whatever
        // `onSuccess` releases is confirmed server-side by whoever releases it.
        return ActionResult.success(data: {'status': 'success'});
      case PaymentOutcome.cancel:
        return ActionResult.error(
          'Payment cancelled',
          errorCode: 'PAYMENT_CANCELLED',
        );
      case PaymentOutcome.unavailable:
        return ActionResult.error(
          'Host could not present the payment surface',
          errorCode: 'PAYMENT_UNAVAILABLE',
        );
      case PaymentOutcome.unknown:
        return ActionResult.error(
          'Payment outcome unknown',
          errorCode: 'PAYMENT_UNKNOWN',
        );
      case PaymentOutcome.deliveryFailed:
        // Not a payment failure: the surface completed. The authority the
        // order bought did not reach the device, and saying "unknown" here
        // would send the person to re-pay.
        return ActionResult.error(
          'Payment completed but the device did not receive it',
          errorCode: 'PAYMENT_DELIVERY_FAILED',
        );
    }
  }
}

enum _WaitKind { result, failure, timedOut, cancelled, detached }

class _WaitOutcome {
  const _WaitOutcome._(this.kind, [this.value]);
  const _WaitOutcome.timedOut() : this._(_WaitKind.timedOut);
  _WaitOutcome.result(dynamic value) : this._(_WaitKind.result, value);
  _WaitOutcome.failure(Object error) : this._(_WaitKind.failure, error);
  _WaitOutcome.ended(LiveRunEnd end)
      : this._(end == LiveRunEnd.cancelled
            ? _WaitKind.cancelled
            : _WaitKind.detached);

  final _WaitKind kind;
  final dynamic value;
}
