/// What a channel delivers, kept until someone listens.
library channel_output;

import 'dart:async';

/// The stream of a channel. A transport may deliver the moment it is opened,
/// before the manager that opened it can listen; what comes before the first
/// listener is handed to that listener, in order, with the errors and the
/// end among it.
class ChannelOutput {
  late final StreamController<dynamic> _controller =
      StreamController<dynamic>.broadcast(onListen: _handOver);

  final List<void Function()> _kept = [];

  /// Whether someone has listened.
  bool get isHeard => _heard;
  bool _heard = false;

  bool _finished = false;

  Stream<dynamic> get stream => _controller.stream;

  void add(dynamic data) => _emit(() => _controller.add(data));

  void addError(Object error, [StackTrace? stackTrace]) =>
      _emit(() => _controller.addError(error, stackTrace));

  /// Ends the stream after what it was given: the source is through.
  void finish() {
    if (_finished) return;
    _emit(_controller.close);
    _finished = true;
  }

  /// Ends the stream at once: whoever opened the channel is through.
  Future<void> close() {
    _finished = true;
    _kept.clear();
    return _controller.close();
  }

  void _emit(void Function() event) {
    if (_finished) return;
    if (_heard) {
      event();
    } else {
      _kept.add(event);
    }
  }

  void _handOver() {
    if (_heard) return;
    _heard = true;
    final kept = _kept.toList();
    _kept.clear();
    for (final event in kept) {
      event();
    }
  }
}
