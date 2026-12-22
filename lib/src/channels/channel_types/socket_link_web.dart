import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'socket_link.dart';

/// Opens a WebSocket connection to [url]; fails when it cannot be made.
///
/// A browser sets the handshake headers itself, so [headers] are not sent.
Future<SocketLink> openSocketLink(
  String url, {
  List<String>? protocols,
  Map<String, String>? headers,
}) {
  final socket = protocols == null || protocols.isEmpty
      ? web.WebSocket(url)
      : web.WebSocket(
          url, protocols.map((protocol) => protocol.toJS).toList().toJS);
  socket.binaryType = 'arraybuffer';
  return _BrowserSocketLink(socket, url).opened;
}

class _BrowserSocketLink implements SocketLink {
  _BrowserSocketLink(this._socket, String url) {
    _listeners = [
      _socket.onOpen.listen((_) {
        if (!_opened.isCompleted) _opened.complete(this);
      }),
      _socket.onMessage.listen((event) {
        final data = event.data;
        if (data == null) return;
        if (data.typeofEquals('string')) {
          _messages.add((data as JSString).toDart);
        } else if (data.instanceOfString('ArrayBuffer')) {
          _messages.add((data as JSArrayBuffer).toDart.asUint8List());
        }
      }),
      // A connection that cannot be made closes without ever opening; the
      // browser says no more about why than the close code.
      _socket.onClose.listen((event) {
        closeCode = event.code;
        closeReason = event.reason;
        if (!_opened.isCompleted) {
          _opened.completeError(StateError(
              'WebSocket connection to $url failed (close code ${event.code})'));
        }
        _release();
      }),
    ];
  }

  final web.WebSocket _socket;
  final Completer<SocketLink> _opened = Completer<SocketLink>();
  final StreamController<dynamic> _messages = StreamController<dynamic>();
  final Completer<void> _closed = Completer<void>();
  late final List<StreamSubscription<dynamic>> _listeners;

  Future<SocketLink> get opened => _opened.future;

  void _release() {
    for (final listener in _listeners) {
      listener.cancel();
    }
    if (!_messages.isClosed) _messages.close();
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Stream<dynamic> get messages => _messages.stream;

  @override
  void add(Object data) {
    if (data is String) {
      _socket.send(data.toJS);
    } else if (data is List<int>) {
      _socket.send(Uint8List.fromList(data).toJS);
    } else {
      _socket.send(data.toString().toJS);
    }
  }

  @override
  Future<void> close() {
    if (_closed.isCompleted) return _closed.future;
    _socket.close();
    return _closed.future;
  }

  @override
  int? closeCode;

  @override
  String? closeReason;
}
