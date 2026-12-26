import 'package:flutter/material.dart';

import '../../assets/asset_ref.dart';
import '../../assets/asset_resolver.dart';
import '../../renderer/render_context.dart';
import '../../host/host_parts.dart';
import '../capability_absent.dart';
import '../widget_factory.dart';

/// Factory for Image widgets
class ImageWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Canonical `src`; legacy aliases `source`, `backgroundImage`.
    final src = context.resolve<String>(properties['src'] ??
        properties['source'] ??
        properties['backgroundImage'] ??
        '');
    final width = dimensionOf(properties['width'], context);
    final height = dimensionOf(properties['height'], context);
    final fit = _parseBoxFit(readEnum(properties['fit'], context));
    final alignment = alignmentOf(properties['alignment'], context) ?? Alignment.center;
    final placeholder = stringOf(properties['placeholder'], context);
    final errorWidget = stringOf(properties['errorWidget'], context);
    final fallback = properties['fallback'] as Map<String, dynamic>?;
    final fallbackUrl = context.resolve<String?>(properties['fallbackUrl']);
    final fallbackBehavior =
        stringOf(properties['fallbackBehavior'], context) ?? 'placeholder';
    final loading = properties['loading'] as Map<String, dynamic>?;

    Widget image;

    // Build loading placeholder widget
    Widget buildLoadingWidget(double? w, double? h) {
      if (loading != null) {
        return context.renderer.renderWidget(loading, context);
      }
      return _buildPlaceholder(placeholder, w, h);
    }

    // What stands in the picture's place, with the failure told to the host.
    Widget failed(String source, Object? error, Widget inPlace) => ToldFailure(
          key: ValueKey('image-failure:$source'),
          message: 'The image "${_named(source)}" could not be shown'
              '${error == null ? '' : ': $error'}',
          code: error == null
              ? HostErrorCodes.unsupported
              : HostErrorCodes.failed,
          action: 'image',
          handledByDocument:
              fallback != null || fallbackUrl != null || errorWidget != null,
          error: error,
          renderContext: context,
          child: inPlace,
        );

    // Build error/fallback widget
    Widget buildFallbackWidget(double? w, double? h) {
      if (fallback != null) {
        return context.renderer.renderWidget(fallback, context);
      }
      if (fallbackUrl != null && fallbackUrl.isNotEmpty) {
        return Image(
          image: context.imageAt(fallbackUrl) ?? NetworkImage(fallbackUrl),
          width: w,
          height: h,
          fit: fit,
          alignment: alignment,
          errorBuilder: (ctx, err, st) =>
              failed(fallbackUrl, err, _buildErrorWidget(errorWidget, w, h)),
        );
      }
      if (fallbackBehavior == 'hide') {
        return const SizedBox.shrink();
      }
      return _buildErrorWidget(errorWidget, w, h);
    }

    // Every AssetRef slot resolves through one path. The per-factory
    // scheme chain that used to live here supported only the forms a
    // synchronous loader can build, so `data:` rendered a placeholder naming
    // the runtime's limitation and `bundle://` / `client://` fell through to
    // the fallback despite being declared by the spec.
    final ref = src.isEmpty ? null : AssetRef.parse(src);

    // A vector is drawn by a picture widget, not an `ImageProvider`. Same
    // reference, same fallback contract — only the painter differs.
    if (ref != null && AssetResolver.isVector(ref)) {
      final vector = context.assetResolver.vectorWidgetFor(
        ref,
        width: width,
        height: height,
        fit: fit,
        alignment: alignment,
        loadingBuilder: () => buildLoadingWidget(width, height),
        errorBuilder: (error) =>
            failed(src, error, buildFallbackWidget(width, height)),
      );
      if (vector != null) {
        return applyCommonWrappers(vector, properties, context);
      }
    }

    final provider =
        ref == null ? null : context.assetResolver.imageProviderFor(ref);

    if (provider == null) {
      // Unsupported scheme, malformed reference, or no source: take the
      // declared fallback rather than rendering an implementation
      // detail where the author asked for a picture.
      image = buildFallbackWidget(width, height);
      // An empty source names no picture: a binding not loaded yet.
      if (src.isNotEmpty) image = failed(src, null, image);
    } else {
      image = Image(
        image: provider,
        width: width,
        height: height,
        fit: fit,
        alignment: alignment,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          // A pending read is not a failure — show the loading
          // state, not the fallback.
          if (wasSynchronouslyLoaded || frame != null) return child;
          return buildLoadingWidget(width, height);
        },
        errorBuilder: (context, error, stackTrace) {
          return failed(src, error, buildFallbackWidget(width, height));
        },
      );
    }

    return applyCommonWrappers(image, properties, context);
  }

  /// A source as a message names it: inline bytes are not repeated in it.
  static String _named(String source) =>
      source.length <= 200 ? source : '${source.substring(0, 60)}…';

  Widget _buildPlaceholder(String? text, double? width, double? height) {
    return Builder(builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      return Container(
        width: width,
        height: height,
        color: cs.surfaceContainerHighest,
        child: Center(
          child: text != null
              ? Text(text,
                  style: TextStyle(color: cs.onSurface.withValues(alpha: 0.6)))
              : Icon(Icons.image,
                  color: cs.onSurface.withValues(alpha: 0.6)),
        ),
      );
    });
  }

  Widget _buildErrorWidget(String? text, double? width, double? height) {
    return Builder(builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      return Container(
        width: width,
        height: height,
        color: cs.errorContainer,
        child: Center(
          // A picture may be smaller than the mark that stands for it.
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Icon(Icons.error, color: cs.error),
                ),
                if (text != null)
                  Text(text,
                      style:
                          TextStyle(color: cs.onErrorContainer, fontSize: 12)),
              ],
            ),
          ),
        ),
      );
    });
  }

  BoxFit _parseBoxFit(String? value) {
    switch (value) {
      case 'fill':
        return BoxFit.fill;
      case 'contain':
        return BoxFit.contain;
      case 'cover':
        return BoxFit.cover;
      case 'fitWidth':
        return BoxFit.fitWidth;
      case 'fitHeight':
        return BoxFit.fitHeight;
      case 'none':
        return BoxFit.none;
      case 'scaleDown':
        return BoxFit.scaleDown;
      default:
        return BoxFit.contain;
    }
  }

}
