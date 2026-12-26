/// WebSocket channel for MCP UI DSL v1.1
///
/// Bidirectional WebSocket communication channel.
library websocket_channel;

import 'dart:async';
import 'dart:convert';

import '../channel_manager.dart';
import '../channel_output.dart';
import '../../host/host_closing.dart';
import '../../host/host_parts.dart';

/// Channel that provides WebSocket bidirectional communication
class WebSocketChannel implements Channel {
  /// WebSocket URL
  final String url;

  /// Sub-protocols
  final List<String>? protocols;

  /// Custom headers
  final Map<String, String>? headers;

  /// Whether to automatically reconnect on disconnect
  final bool autoReconnect;

  /// Maximum reconnection attempts
  final int maxReconnectAttempts;

  /// Reconnection delay in milliseconds
  final int reconnectDelay;

  /// Heartbeat interval in milliseconds (null to disable)
  final int? heartbeatInterval;

  /// Heartbeat timeout in milliseconds before considering connection lost
  final int? heartbeatTimeout;

  /// Heartbeat message to send (defaults to 'ping')
  final String? heartbeatMessage;

  HostSocket? _socket;
  ChannelOutput? _output;
  bool _isActive = false;
  int _reconnectCount = 0;
  Timer? _reconnectTimer;
  Timer? _heartbeatTimer;
  Timer? _heartbeatTimeoutTimer;

  /// Opens one socket through the host. A reconnection calls it again.
  final Future<HostSocket> Function() open;

  WebSocketChannel({
    required this.url,
    required this.open,
    this.protocols,
    this.headers,
    this.autoReconnect = true,
    this.maxReconnectAttempts = 5,
    this.reconnectDelay = 1000,
    this.heartbeatInterval,
    this.heartbeatTimeout,
    this.heartbeatMessage,
  });

  /// Called when the connection is made, is lost, or is given up on:
  /// [isActive] and [isRetrying] have the new state.
  void Function()? onStateChanged;

  @override
  Future<void> start() async {
    if (_isActive) return;

    _output = ChannelOutput();
    _reconnectCount = 0;

    await _connect(first: true);
  }

  @override
  Future<void> stop() async {
    _run++;
    _isActive = false;
    _isRetrying = false;
    _stopHeartbeat();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final socket = _socket;
    _socket = null;
    final output = _output;
    _output = null;

    // The stream ends whether or not the socket closes cleanly.
    try {
      if (socket != null) await hostClosed(socket.close());
    } finally {
      await output?.close();
    }
  }

  @override
  Stream<dynamic> get stream => _output?.stream ?? const Stream.empty();

  @override
  bool get isActive => _isActive;

  /// Counts the stops: what a run began and finds the count moved belongs
  /// to a run that is over.
  int _run = 0;

  /// Whether a connection that was lost, or could not be made, is being
  /// tried again: from the moment the next attempt is scheduled until it
  /// succeeds or the channel gives up.
  bool get isRetrying => _isRetrying;
  bool _isRetrying = false;

  /// Send data through the WebSocket
  void send(dynamic data) {
    if (_socket == null || !_isActive) {
      throw StateError('WebSocket is not connected');
    }

    if (data is Map || data is List) {
      _socket!.add(jsonEncode(data));
    } else {
      _socket!.add(data.toString());
    }
  }

  /// Connect to the WebSocket server.
  ///
  /// A connection that cannot be made is retried when [autoReconnect] is on,
  /// and the channel stays inactive until one is made. With it off there is
  /// nothing more to wait for, so the [first] connection fails the start.
  Future<void> _connect({bool first = false}) async {
    final run = _run;
    try {
      final socket = await open();
      // Stopped while the socket was being opened: the socket that arrives
      // belongs to a run that is over, and is closed unused.
      if (run != _run) {
        await hostClosed(socket.close());
        return;
      }
      _socket = socket;

      _isActive = true;
      _isRetrying = false;
      _reconnectCount = 0;
      _startHeartbeat();

      _notice({
        'type': 'connected',
        'url': url,
        'timestamp': DateTime.now().toIso8601String(),
      });

      socket.messages.listen(
        (data) {
          // A socket that was let go has nothing more to say here.
          if (!identical(_socket, socket)) return;
          _resetHeartbeatTimeout();
          dynamic parsed = data;
          if (data is String) {
            try {
              parsed = jsonDecode(data);
            } catch (_) {
              // Keep as string if not valid JSON
            }
          }

          _output?.add({
            'type': 'message',
            'data': parsed,
            'timestamp': DateTime.now().toIso8601String(),
          });
        },
        // A host's socket may report a failure as an error of its stream or
        // as its end with a close code; either way the connection is over.
        onError: (Object error) => _failed(socket, error),
        onDone: () => _lost(socket, error: _abnormal(socket)),
      );
      onStateChanged?.call();
    } catch (e) {
      // A failure to open for a run that was stopped meanwhile is nobody's.
      if (run != _run) return;
      // What the host declined is not retried.
      final refused = e is HostError && e.isRefusal;
      if (first && (refused || !autoReconnect)) {
        await _output?.close();
        _output = null;
        rethrow;
      }
      // A reconnection the host declines has no caller to throw to: it runs
      // from a timer. It ends the retries and is reported on the stream,
      // where the channel's errors are listened for.
      if (refused) {
        _isRetrying = false;
        _output?.addError(e);
        return;
      }
      _output?.addError(e);
      _tryAgain();
    }
  }

  /// Says [notice] of the connection in-band. The first connection is the
  /// start's own answer and has nobody to tell yet.
  void _notice(Map<String, dynamic> notice) {
    final output = _output;
    if (output != null && output.isHeard) output.add(notice);
  }

  /// Ends the connection of [socket] for [error] and closes the socket, so
  /// it is not left behind the one that replaces it.
  void _failed(HostSocket socket, Object error) {
    if (!identical(_socket, socket)) return;
    _lost(socket, error: error);
    socket.close().then<void>((_) {}, onError: (Object _) {});
  }

  /// The failure a close code names: a connection cut without a close frame
  /// (1006) or ended for one of the protocol's own failures. A normal close
  /// is none, and the codes from 3000 on are the application's to read. A
  /// connection that will be tried again has not failed yet.
  Object? _abnormal(HostSocket socket) {
    final code = socket.closeCode;
    if (_mayRetry || code == null) return null;
    final failed = code == 1002 || code == 1003 || (code >= 1006 && code < 3000);
    if (!failed) return null;
    final reason = socket.closeReason;
    return 'The connection was closed with code $code'
        '${reason == null || reason.isEmpty ? '' : ': $reason'}';
  }

  /// Lets go of [socket], whose connection ended — closed by its peer, or
  /// silent past the heartbeat — says so in-band, and tries again where the
  /// document asked for that. A socket already let go ends nothing more.
  void _lost(HostSocket socket, {Object? error}) {
    if (!identical(_socket, socket)) return;
    _socket = null;
    _isActive = false;
    _stopHeartbeat();
    if (error != null) _output?.addError(error);
    _notice({
      'type': 'disconnected',
      'url': url,
      'code': socket.closeCode,
      'reason': socket.closeReason,
      'timestamp': DateTime.now().toIso8601String(),
    });
    _tryAgain();
    onStateChanged?.call();
  }

  bool get _mayRetry =>
      autoReconnect && _reconnectCount < maxReconnectAttempts;

  /// Schedules the next attempt, or gives up once they are used.
  void _tryAgain() {
    _isRetrying = _mayRetry;
    if (_isRetrying) _scheduleReconnect();
  }

  /// Start periodic heartbeat pings
  void _startHeartbeat() {
    if (heartbeatInterval == null || heartbeatInterval! <= 0) return;

    _heartbeatTimer = Timer.periodic(
      Duration(milliseconds: heartbeatInterval!),
      (_) {
        final socket = _socket;
        if (_isActive && socket != null) {
          final msg = heartbeatMessage ?? 'ping';
          socket.add(msg);

          // Set timeout for heartbeat response
          if (heartbeatTimeout != null && heartbeatTimeout! > 0) {
            // Counted from the first ping nothing answered: a later ping
            // does not give a silent peer more time.
            _heartbeatTimeoutTimer ??= Timer(
              Duration(milliseconds: heartbeatTimeout!),
              () {
                // The peer is gone.
                _failed(socket, 'Heartbeat timeout');
              },
            );
          }
        }
      },
    );
  }

  /// Stop heartbeat timers
  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _heartbeatTimeoutTimer?.cancel();
    _heartbeatTimeoutTimer = null;
  }

  /// Reset the heartbeat timeout (called when any data is received)
  void _resetHeartbeatTimeout() {
    _heartbeatTimeoutTimer?.cancel();
    _heartbeatTimeoutTimer = null;
  }

  /// Schedule a reconnection attempt
  void _scheduleReconnect() {
    _reconnectCount++;
    final delay = reconnectDelay * _reconnectCount;

    _reconnectTimer = Timer(
      Duration(milliseconds: delay),
      () async {
        _notice({
          'type': 'reconnecting',
          'attempt': _reconnectCount,
          'maxAttempts': maxReconnectAttempts,
          'timestamp': DateTime.now().toIso8601String(),
        });

        await _connect();
      },
    );
  }
}
