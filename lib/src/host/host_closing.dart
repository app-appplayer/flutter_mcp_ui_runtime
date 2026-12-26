/// How long the runtime waits for the host to close what it opened.
library host_closing;

import 'dart:async';

/// The time a host's close is waited for.
const Duration hostCloseLimit = Duration(seconds: 5);

/// Completes with [closing], or once [hostCloseLimit] has passed.
///
/// A close may depend on a peer that never answers. The run it belongs to is
/// over whether or not it completes, and the run that follows waits for it,
/// so the wait has an end. A failure that comes in time is passed on; one
/// that comes later is nobody's.
Future<void> hostClosed(Future<void> closing) => closing
    .then<void>((_) {})
    .timeout(hostCloseLimit, onTimeout: () {});

/// One [hostCloseLimit] for all the steps of a release.
///
/// Each step may wait for something that never answers. Were each given the
/// time on its own, they would add up; here they share it, and a step whose
/// turn comes after it is still begun, so what it asks for is asked.
class ReleaseTime {
  ReleaseTime() {
    _timer = Timer(hostCloseLimit, _over.complete);
  }

  late final Timer _timer;
  final Completer<void> _over = Completer<void>();

  bool get isOver => _over.isCompleted;

  /// Completes with [step], or once the time is over. A failure that comes
  /// later than that is nobody's.
  Future<void> wait(Future<void> step) => Future.any<void>([
        step.then<void>((_) {}),
        // One turn of the event loop for a step begun after the time.
        _over.future.then((_) => Future<void>(() {})),
      ]);

  /// The release is done.
  void end() => _timer.cancel();
}
