import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../host/host_parts.dart';

/// An image whose bytes the host fetches (spec 06 §6.6): where a host
/// supplies a fetch part, a drawn network asset is loaded through it, and
/// what the host refuses is not loaded any other way.
@immutable
class HostFetchedImage extends ImageProvider<HostFetchedImage> {
  const HostFetchedImage(this.address, this.fetch, {this.serverId});

  final Uri address;
  final FetchPort fetch;
  final String? serverId;

  @override
  Future<HostFetchedImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<HostFetchedImage>(this);

  @override
  ImageStreamCompleter loadImage(
          HostFetchedImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _load(key, decode),
        scale: 1.0,
        debugLabel: key.address.toString(),
      );

  static Future<ui.Codec> _load(
      HostFetchedImage key, ImageDecoderCallback decode) async {
    final bytes = await key.fetch.fetch(key.address, serverId: key.serverId);
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) =>
      other is HostFetchedImage &&
      other.address == address &&
      identical(other.fetch, fetch) &&
      other.serverId == serverId;

  @override
  int get hashCode => Object.hash(address, identityHashCode(fetch), serverId);
}
