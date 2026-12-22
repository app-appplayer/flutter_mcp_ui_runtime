/// The socket a `client.websocket` channel talks through.
///
/// A WebSocket is opened by `dart:io` on a device and by the browser's own
/// `WebSocket` on the web; the channel above is the same on both and reads
/// neither.
library socket_link;

export 'socket_link_io.dart' if (dart.library.js_interop) 'socket_link_web.dart'
    show openSocketLink;

/// An open WebSocket connection.
abstract class SocketLink {
  /// What the peer sends: text as a [String], bytes as a list of bytes. The
  /// stream ends when the connection closes, for whatever reason.
  Stream<dynamic> get messages;

  /// Sends text (a [String]) or bytes (a `List<int>`).
  void add(Object data);

  /// Closes the connection.
  Future<void> close();

  /// The close code, once the connection has closed.
  int? get closeCode;

  /// The close reason, once the connection has closed.
  String? get closeReason;
}
