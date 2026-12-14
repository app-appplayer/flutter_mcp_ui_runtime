import 'dart:async';

import 'runtime_capabilities.dart';

/// How a player's open ended, as seen by an action waiting on it.
///
/// A value rather than a failed future: an open nobody is waiting on must not
/// surface as an unhandled error.
class MediaOpenOutcome {
  const MediaOpenOutcome._(this.session, this.error);

  /// The open succeeded.
  const MediaOpenOutcome.opened(MediaSession session) : this._(session, null);

  /// The open failed, or the player cannot open on this host.
  const MediaOpenOutcome.failed(Object error) : this._(null, error);

  /// The player left before its open finished.
  const MediaOpenOutcome.abandoned() : this._(null, null);

  final MediaSession? session;
  final Object? error;
}

/// A player's open in progress, settled exactly once by the widget.
class MediaOpening {
  MediaOpening._(this._registry, this.id);

  final MediaRegistry _registry;

  /// The player id this open belongs to.
  final String id;

  final Completer<MediaOpenOutcome> _outcome = Completer<MediaOpenOutcome>();

  /// Resolves when the open settles.
  Future<MediaOpenOutcome> get outcome => _outcome.future;

  bool get isSettled => _outcome.isCompleted;

  /// The session is open: it becomes the mounted session for [id].
  void opened(MediaSession session) {
    if (_outcome.isCompleted) return;
    _registry._settleOpened(this, session);
    _outcome.complete(MediaOpenOutcome.opened(session));
  }

  /// The open failed. Kept until the player leaves, so every later action
  /// on it reports the same failure instead of "not found".
  void failed(Object error) {
    if (_outcome.isCompleted) return;
    _outcome.complete(MediaOpenOutcome.failed(error));
  }

  /// The player left before the open finished.
  void abandoned() {
    _registry._forget(this);
    if (_outcome.isCompleted) return;
    _outcome.complete(const MediaOpenOutcome.abandoned());
  }
}

/// The players currently mounted, addressed by the `id` their document gave
/// them.
///
/// A registry rather than a lookup through the widget tree: `media.play` runs
/// from an action handler that has no element to search from, and walking the
/// tree would find a widget without finding the session behind it — the session
/// is what can actually be told to play.
///
/// A player is mounted from its first frame, but its session exists only once
/// the host has opened it. [beginOpening] records that window, so an action
/// arriving inside it can wait for the session instead of finding nothing.
class MediaRegistry {
  final Map<String, MediaSession> _mounted = <String, MediaSession>{};
  final Map<String, MediaOpening> _opening = <String, MediaOpening>{};

  /// Ids with an open session. Diagnostics, and what a "not found" report is
  /// measured against.
  Iterable<String> get mountedIds => List.unmodifiable(_mounted.keys);

  /// A player with [id] has mounted and its session is being opened.
  MediaOpening beginOpening(String id) {
    final opening = MediaOpening._(this, id);
    _opening[id] = opening;
    return opening;
  }

  /// The open in progress, or failed, for [id]; null when there is none.
  MediaOpening? openingFor(String id) => _opening[id];

  void register(String id, MediaSession session) => _mounted[id] = session;

  /// Removed on dispose. A stale entry would accept `media.play` and drive a
  /// player nobody can see — worse than reporting the id as absent.
  void unregister(String id, MediaSession session) {
    if (identical(_mounted[id], session)) _mounted.remove(id);
  }

  MediaSession? operator [](String id) => _mounted[id];

  void _settleOpened(MediaOpening opening, MediaSession session) {
    _forget(opening);
    register(opening.id, session);
  }

  void _forget(MediaOpening opening) {
    if (identical(_opening[opening.id], opening)) _opening.remove(opening.id);
  }
}
