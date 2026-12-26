/// A channel whose events are a stream of the host.
library host_stream_channel;

import 'dart:async';

import '../../host/host_closing.dart';
import '../../host/host_parts.dart';
import '../channel_manager.dart';
import '../channel_output.dart';

/// Opens a [HostStream], delivers its events as [eventOf] reads them, and
/// closes it.
class HostStreamChannel<T> implements Channel {
  HostStreamChannel({required this.open});

  /// Starts the stream through the host.
  final Future<HostStream<T>> Function() open;

  /// [event] as this channel delivers it.
  Object? eventOf(T event) => event;

  ChannelOutput? _output;
  HostStream<T>? _source;
  StreamSubscription<T>? _subscription;
  bool _isActive = false;

  @override
  Future<void> start() async {
    if (_output != null) return;

    // The stream is there to listen to from the moment the start is asked
    // for; the events follow once the host has begun them.
    final output = _output = ChannelOutput();
    try {
      final source = await open();
      // Stopped while the host was opening it: nobody is left to end it.
      if (!identical(_output, output)) {
        await hostClosed(source.close());
        return;
      }
      _source = source;
      _subscription = source.events.listen(
        (event) => output.add(eventOf(event)),
        onError: output.addError,
        onDone: output.finish,
      );
      await source.ready;
      if (identical(_output, output)) _isActive = true;
    } catch (_) {
      if (identical(_output, output)) await stop();
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    _isActive = false;
    final output = _output;
    final source = _source;
    final subscription = _subscription;
    _output = null;
    _source = null;
    _subscription = null;
    try {
      await hostClosed(Future.wait([
        if (subscription != null) subscription.cancel(),
        if (source != null) source.close(),
      ]));
    } finally {
      await output?.close();
    }
  }

  @override
  Stream<dynamic> get stream => _output?.stream ?? const Stream.empty();

  @override
  bool get isActive => _isActive;
}
