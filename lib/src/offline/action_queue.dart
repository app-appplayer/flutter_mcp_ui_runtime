/// The actions that wait for the network (15 §15.2 – §15.4).
library action_queue;

import 'dart:async';
import 'dart:math' as math;

import '../actions/action_result.dart';
import '../host/host_parts.dart' show HostErrorCodes;
import 'conflict_resolver.dart';

/// The codes an action ends with when the queue lets go of it (15 §15.3).
abstract final class QueueErrorCodes {
  static const String full = 'QUEUE_FULL';
  static const String evicted = 'QUEUE_EVICTED';
  static const String expired = 'QUEUE_EXPIRED';
}

enum QueueClass { high, normal, low }

enum QueueOverflow { dropOldest, rejectNewest, error }

enum DispatchStrategy { sequential, parallel, smart }

/// `application.sync` (15 §15.2.3).
class SyncConfig {
  const SyncConfig({
    this.maxSize = 0,
    this.overflow = QueueOverflow.dropOldest,
    this.strategy = DispatchStrategy.sequential,
    this.onConflict = ConflictStrategy.lastWriteWins,
  });

  factory SyncConfig.fromJson(Object? json) {
    final sync = json is Map ? json : const {};
    final queue = sync['queue'] is Map ? sync['queue'] as Map : const {};
    final maxSize = queue['maxSize'];
    return SyncConfig(
      maxSize: maxSize is num && maxSize > 0 ? maxSize.toInt() : 0,
      overflow: QueueOverflow.values.asNameMap()[queue['overflow']] ??
          QueueOverflow.dropOldest,
      strategy: DispatchStrategy.values.asNameMap()[queue['strategy']] ??
          DispatchStrategy.sequential,
      onConflict: ConflictStrategy.values.asNameMap()[sync['onConflict']] ??
          ConflictStrategy.lastWriteWins,
    );
  }

  /// The most that waits; 0 for no limit.
  final int maxSize;
  final QueueOverflow overflow;
  final DispatchStrategy strategy;
  final ConflictStrategy onConflict;
}

/// An action's `offline` (15 §15.2.1), its values resolved.
class OfflineRule {
  const OfflineRule({
    this.queue = false,
    this.priority = QueueClass.normal,
    this.maxRetries = 3,
    this.ttl,
    this.conflictPolicy,
  });

  static OfflineRule? of(Object? written, Object? Function(Object?) resolve) {
    if (written is! Map) return null;
    final maxRetries = resolve(written['maxRetries']);
    final ttl = resolve(written['ttl']);
    return OfflineRule(
      queue: resolve(written['queue']) == true,
      priority: QueueClass.values.asNameMap()[resolve(written['priority'])] ??
          QueueClass.normal,
      maxRetries: maxRetries is num ? math.max(1, maxRetries.toInt()) : 3,
      ttl: ttl is num && ttl > 0
          ? Duration(milliseconds: (ttl * 1000).round())
          : null,
      conflictPolicy: ConflictStrategy.values
          .asNameMap()[resolve(written['conflictPolicy'])],
    );
  }

  final bool queue;
  final QueueClass priority;

  /// How many times it is sent before it has failed.
  final int maxRetries;
  final Duration? ttl;
  final ConflictStrategy? conflictPolicy;
}

/// An action that waits.
class WaitingAction {
  WaitingAction._(this._queue, this.rule, this.group, this._send);

  final ActionQueue _queue;
  final OfflineRule rule;

  /// What it is sent to, for the `smart` strategy.
  final String group;
  final Future<ActionResult> Function() _send;
  final Completer<ActionResult> _result = Completer<ActionResult>();
  Timer? _expiry;
  int _sent = 0;
  bool _underWay = false;

  /// Ends it with a failure, unless it has ended.
  void fail(String code, String message) =>
      _queue._end(this, ActionResult.error(message, errorCode: code));
}

/// Holds actions while the network is away and sends them when it is back.
///
/// It lives as long as the runtime. An action keeps the values it had when it
/// was queued, and its `onSuccess` / `onError` run when it is sent.
class ActionQueue {
  ActionQueue({required bool Function() isOffline, this.onChanged})
      : _isOffline = isOffline;

  final bool Function() _isOffline;

  /// Called when what waits, or the status, has changed.
  final void Function()? onChanged;

  SyncConfig config = const SyncConfig();

  final List<WaitingAction> _waiting = [];
  bool _sending = false;
  bool _failed = false;
  bool _released = false;

  int get length => _waiting.length;
  bool get isSending => _sending;

  /// When the queue was last sent without a failure, in UTC.
  DateTime? get lastSyncAt => _lastSyncAt;
  DateTime? _lastSyncAt;

  /// `sync.status` (15 §15.1).
  String get status => _isOffline()
      ? 'offline'
      : _sending
          ? 'syncing'
          : _failed
              ? 'error'
              : 'online';

  /// Sends an action now, or when the network is back. One that comes while
  /// others wait goes behind them. [entered] is told of one that waits.
  Future<ActionResult> submit(
    OfflineRule rule, {
    required String group,
    required Future<ActionResult> Function() send,
    void Function(WaitingAction waiting)? entered,
  }) async {
    if (!_isOffline() && _waiting.isEmpty) {
      final result = await send();
      // The network went away under it.
      if (result.success || !_isOffline() || !_worthAnother(result)) {
        return result;
      }
    }
    if (_released) return _gone;
    if (config.maxSize > 0 && _waiting.length >= config.maxSize) {
      final oldest = config.overflow != QueueOverflow.dropOldest
          ? null
          : _waiting.where((entry) => !entry._underWay).firstOrNull;
      if (oldest == null) {
        return ActionResult.error(
            'The offline queue holds ${config.maxSize} actions already',
            errorCode: QueueErrorCodes.full);
      }
      oldest.fail(QueueErrorCodes.evicted,
          'The action left the offline queue for a newer one');
    }
    final entry = WaitingAction._(this, rule, group, send);
    _waiting.add(entry);
    final ttl = rule.ttl;
    if (ttl != null) {
      entry._expiry = Timer(ttl, () {
        if (entry._underWay) return;
        entry.fail(QueueErrorCodes.expired,
            'The action waited longer than its ttl of ${ttl.inSeconds}s');
      });
    }
    entered?.call(entry);
    onChanged?.call();
    unawaited(flush());
    return entry._result.future;
  }

  static final ActionResult _gone = ActionResult.error(
      'The runtime is destroyed',
      errorCode: ActionResult.cancelledCode);

  bool get _mayNotSend => _released || _isOffline();

  /// Sends what waits, where there is a network.
  Future<void> flush() async {
    if (_sending || _waiting.isEmpty || _mayNotSend) return;
    _sending = true;
    _failed = false;
    onChanged?.call();
    try {
      while (_waiting.isNotEmpty && !_mayNotSend) {
        await Future.wait(_next().map((group) async {
          for (final entry in group) {
            if (_mayNotSend) return;
            await _dispatch(entry);
          }
        }));
      }
    } finally {
      _sending = false;
      if (_waiting.isEmpty && !_failed) _lastSyncAt = DateTime.now().toUtc();
      if (!_released) onChanged?.call();
    }
  }

  /// What is sent next: the lists side by side, each in its order.
  List<List<WaitingAction>> _next() {
    final ordered = [
      for (final priority in QueueClass.values)
        ..._waiting.where((entry) => entry.rule.priority == priority),
    ];
    switch (config.strategy) {
      case DispatchStrategy.sequential:
        return [
          [ordered.first]
        ];
      case DispatchStrategy.parallel:
        return [
          for (final entry in ordered) [entry]
        ];
      case DispatchStrategy.smart:
        final groups = <String, List<WaitingAction>>{};
        for (final entry in ordered) {
          (groups[entry.group] ??= []).add(entry);
        }
        return groups.values.toList();
    }
  }

  /// Sends [entry] until it is done, has failed, or the network is away.
  Future<void> _dispatch(WaitingAction entry) async {
    while (!entry._result.isCompleted && !_mayNotSend) {
      entry._underWay = true;
      ActionResult result;
      try {
        result = await entry._send();
      } catch (e) {
        result = ActionResult.error('$e');
      }
      entry._underWay = false;
      if (entry._result.isCompleted) return;
      if (!result.success) {
        // Not a failure of the action: it waits for the network again.
        if (_isOffline() && _worthAnother(result)) return;
        if (_worthAnother(result) && ++entry._sent < entry.rule.maxRetries) {
          await _pause(entry._sent);
          continue;
        }
        if (result.errorCode != ActionResult.cancelledCode) _failed = true;
      }
      _end(entry, result);
    }
  }

  /// Whether sending it again may turn out otherwise: not after a decision
  /// or an answer about the action itself.
  static bool _worthAnother(ActionResult result) => !const {
        HostErrorCodes.unsupported,
        HostErrorCodes.permissionDenied,
        HostErrorCodes.cancelled,
        HostErrorCodes.notFound,
        HostErrorCodes.invalidParams,
        ActionResult.cancelledCode,
        ConflictResolver.conflictCode,
      }.contains(result.errorCode);

  Completer<void>? _pausing;
  Timer? _pauseTimer;

  /// 1, 2, 4 … seconds after the first, second, third failure; 30 at most.
  Future<void> _pause(int failures) {
    final seconds = math.min(30, 1 << math.min(failures - 1, 5));
    final pausing = _pausing ??= Completer<void>();
    _pauseTimer ??= Timer(Duration(seconds: seconds), _resume);
    return pausing.future;
  }

  void _resume() {
    _pauseTimer?.cancel();
    _pauseTimer = null;
    final pausing = _pausing;
    _pausing = null;
    pausing?.complete();
  }

  void _end(WaitingAction entry, ActionResult result) {
    if (entry._result.isCompleted) return;
    entry._expiry?.cancel();
    _waiting.remove(entry);
    entry._result.complete(result);
    if (!_released) onChanged?.call();
  }

  /// The network came or went.
  void networkChanged() {
    if (_mayNotSend) {
      _resume();
    } else {
      unawaited(flush());
    }
  }

  /// Ends what waits, for good.
  void release() {
    _released = true;
    for (final entry in _waiting.toList()) {
      _end(entry, _gone);
    }
    _resume();
  }
}
