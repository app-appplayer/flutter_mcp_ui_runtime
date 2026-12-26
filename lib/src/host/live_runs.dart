/// How long what a document started goes on, and who ends it.
library live_runs;

import 'dart:async';

import 'document_scope.dart';
import 'host_parts.dart' show PermissionRevoked;

/// Why a run ended before it was done.
enum LiveRunEnd {
  /// A `cancel` action named it (04 §4.15).
  cancelled,

  /// Its page or view was removed.
  detached,

  /// The permission it ran under was revoked (08 §8.7).
  revoked,
}

/// One thing under way: a call to the host, a capture, a channel.
class LiveRun {
  LiveRun._(
    this._runs,
    this.scope, {
    required this.id,
    this.category,
    this.target,
    this.cancellable = false,
    this.endsWithOwner = true,
    this.group,
    void Function(LiveRunEnd end)? onEnd,
  }) : _onEnd = onEnd;

  final LiveRuns _runs;

  /// Where it was started.
  final DocumentScope scope;

  /// What a `cancel` action names it by.
  final String id;

  /// The permission category it runs under; null for none.
  final String? category;

  /// The path or host a decision about it names; null where it has none.
  final String? target;

  /// Whether a `cancel` action may end it.
  final bool cancellable;

  /// Whether it ends when its page or view is removed.
  final bool endsWithOwner;

  /// The group of actions it is one of (04 §4.15): it ends with the group.
  final LiveRun? group;

  final void Function(LiveRunEnd end)? _onEnd;
  final Completer<LiveRunEnd> _ended = Completer<LiveRunEnd>();

  /// Completes when it is ended from outside; never when it is done.
  Future<LiveRunEnd> get ended => _ended.future;

  bool get isEnded => _ended.isCompleted;

  /// Whether it is under way: neither done nor ended.
  bool get isLive => _runs._live.contains(this);

  /// It is done: nothing ends it any more.
  void done() => _runs._live.remove(this);

  bool _end(LiveRunEnd end) {
    if (isEnded) return false;
    done();
    _ended.complete(end);
    _onEnd?.call(end);
    _runs._endWhere((run) => identical(run.group, this), end);
    return true;
  }
}

/// Everything under way in one runtime.
class LiveRuns {
  final Set<Future<void>> _leaving = {};

  /// Notes the [hooks] a definition runs as it leaves the tree, or comes back
  /// to it: the runtime is not released before they are done.
  void leaving(Future<void> hooks) {
    late final Future<void> noted;
    noted = hooks.whenComplete(() => _leaving.remove(noted));
    _leaving.add(noted);
  }

  /// Completes when every hook noted by [leaving] is done; null for none.
  Future<void>? get left =>
      _leaving.isEmpty ? null : Future.wait(_leaving.toList());

  final Set<Future<void> Function()> _mounted = {};

  /// Notes that a definition is in the tree, and how it is [unmount]ed.
  void entered(Future<void> Function() unmount) => _mounted.add(unmount);

  /// It is unmounted, or about to be.
  void exited(Future<void> Function() unmount) => _mounted.remove(unmount);

  /// Unmounts every definition still in the tree, the last mounted first. Its
  /// widget finds it done when it goes.
  ///
  /// What was asked for up to now is not waited for any more.
  void unmountAll() {
    _allEnded++;
    for (final unmount in _mounted.toList().reversed) {
      leaving(unmount());
    }
  }

  /// Whether the runtime let go of what it holds. Nothing acts in it then,
  /// and an answer that is still on its way is dropped.
  bool get isReleased => _released;
  bool _released = false;

  /// Ends everything under way, for good.
  void release() {
    _released = true;
    _mounted.clear();
    _endWhere((_) => true, LiveRunEnd.detached);
  }

  final Expando<int> _ownerEnded = Expando<int>();
  int _allEnded = 0;

  static final Object _endingZone = Object();

  /// Runs the hooks a definition ends with. What they ask for belongs to the
  /// ending itself: it is waited for until the runtime is released.
  static Future<void> whileEnding(Future<void> Function() hooks) =>
      runZoned(hooks, zoneValues: {_endingZone: true});

  /// Tells, whenever it is called, whether what is asked for in [scope] now
  /// is still waited for: its page, view or runtime has not ended since.
  bool Function() awaitedIn(DocumentScope scope) {
    final owner = scope.owner;
    int endings() => owner == null ? 0 : _ownerEnded[owner] ?? 0;
    final own = endings();
    final all = _allEnded;
    final isEnding = Zone.current[_endingZone] == true;
    return () =>
        !_released && own == endings() && (isEnding || all == _allEnded);
  }

  final Set<LiveRun> _live = {};

  /// Enters a run of [scope]. [onEnd] is called in the tick it is ended in.
  LiveRun add(
    DocumentScope scope, {
    required String id,
    String? category,
    String? target,
    bool cancellable = false,
    bool endsWithOwner = true,
    LiveRun? group,
    void Function(LiveRunEnd end)? onEnd,
  }) {
    final run = LiveRun._(this, scope,
        id: id,
        category: category,
        target: target,
        cancellable: cancellable,
        endsWithOwner: endsWithOwner,
        group: group,
        onEnd: onEnd);
    _live.add(run);
    return run;
  }

  /// Ends every cancellable run named [id]; returns how many there were.
  int cancel(String id) => _endWhere(
      (run) => run.cancellable && run.id == id, LiveRunEnd.cancelled);

  /// Ends what the page instance or view [owner] started.
  int endOwnedBy(Object owner) {
    _ownerEnded[owner] = (_ownerEnded[owner] ?? 0) + 1;
    return _endWhere(
        (run) => run.endsWithOwner && identical(run.scope.owner, owner),
        LiveRunEnd.detached);
  }

  /// Ends what runs under [revoked]: in the scope it names, on the target it
  /// names, or on every target where it names none.
  int endRevoked(PermissionRevoked revoked) => _endWhere((run) {
        if (run.category != revoked.permission) return false;
        // An embedded scope has no more than the ones around it (08 §8.8.2).
        var reached = false;
        for (DocumentScope? scope = run.scope;
            scope != null && !reached;
            scope = scope.embedder) {
          final identity = scope.permission.identity;
          reached = identity == null
              ? revoked.forUnnamed
              : identity == revoked.serverId;
        }
        if (!reached) return false;
        return revoked.scope == null ||
            run.target == null ||
            run.target == revoked.scope;
      }, LiveRunEnd.revoked);

  int _endWhere(bool Function(LiveRun run) test, LiveRunEnd end) {
    var count = 0;
    for (final run in _live.where(test).toList()) {
      if (run._end(end)) count++;
    }
    return count;
  }
}
