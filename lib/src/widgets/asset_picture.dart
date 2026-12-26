import 'package:flutter/material.dart';

import '../assets/asset_ref.dart';
import '../assets/asset_resolver.dart';
import '../host/host_parts.dart' show HostErrorCodes;
import '../renderer/render_context.dart';
import 'capability_absent.dart' show ToldFailure;

/// The picture [source] names, for a widget that draws a whole picture and
/// declares no fallback of its own: any `AssetRef` form, raster or vector
/// (MCP UI DSL 06 §6.12).
///
/// What cannot be drawn is [missing]; the reason goes to the host.
Widget assetPicture(
  String source,
  RenderContext context, {
  required Widget missing,
  BoxFit fit = BoxFit.contain,
}) {
  Widget failed(Object? error) {
    final named =
        source.length <= 200 ? source : '${source.substring(0, 60)}…';
    return ToldFailure(
      key: ValueKey('image-failure:$source'),
      message: 'The image "$named" could not be shown'
          '${error == null ? '' : ': $error'}',
      code: error == null ? HostErrorCodes.unsupported : HostErrorCodes.failed,
      action: 'image',
      handledByDocument: false,
      error: error,
      renderContext: context,
      child: missing,
    );
  }

  final ref = source.isEmpty ? null : AssetRef.parse(source);
  if (ref != null && AssetResolver.isVector(ref)) {
    final vector = context.assetResolver.vectorWidgetFor(ref,
        fit: fit, errorBuilder: failed);
    if (vector != null) return vector;
  }
  final provider =
      ref == null ? null : context.assetResolver.imageProviderFor(ref);
  if (provider == null) return source.isEmpty ? missing : failed(null);
  return Image(
    image: provider,
    fit: fit,
    errorBuilder: (_, error, __) => failed(error),
  );
}
