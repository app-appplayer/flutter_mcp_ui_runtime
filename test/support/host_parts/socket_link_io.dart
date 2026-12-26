import 'dart:io';

import 'socket_link.dart';

/// Opens a WebSocket connection to [url]; fails when it cannot be made.
Future<SocketLink> openSocketLink(
  String url, {
  List<String>? protocols,
  Map<String, String>? headers,
}) async =>
    _IoSocketLink(
      await WebSocket.connect(url, protocols: protocols, headers: headers),
    );

class _IoSocketLink implements SocketLink {
  _IoSocketLink(this._socket);

  final WebSocket _socket;

  @override
  Stream<dynamic> get messages => _socket;

  @override
  void add(Object data) => _socket.add(data);

  @override
  Future<void> close() => _socket.close();

  @override
  int? get closeCode => _socket.closeCode;

  @override
  String? get closeReason => _socket.closeReason;
}
