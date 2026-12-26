import 'package:flutter/material.dart';

import '../../assets/asset_ref.dart';
import '../../renderer/render_context.dart';
import '../capability_absent.dart';
import '../widget_factory.dart';
import 'platform/pdf_view.dart';

/// Test seams for the platform split.
///
/// `platform/pdf_view.dart` resolves to a stub anywhere but a browser, so off
/// the web this factory could only ever take its "no renderer here" branch.
/// What sits below that branch is not browser code: which source forms are
/// displayable at all, and the open-parameter fragment — the
/// page the reader lands on, the zoom, whether the toolbar is there. None of
/// it was verified on any platform.
@visibleForTesting
bool? debugPdfSupported;

@visibleForTesting
Widget Function({
  required String source,
  required double? height,
  Key? key,
})? debugBuildPdfView;

/// Factory for `pdfViewer`.
///
/// `src` is an `AssetRef`, so the same document works from a bundle, a URL, a
/// picked file (`fileInput` writes a `data:` URI), or a server resource.
///
/// Where the platform has no PDF renderer, the slot stays empty and the
/// inability is reported — the unresolvable-asset rule applied to a widget:
/// `onError` fires so the document can respond, and the host's failure part
/// is told.
class PdfViewerFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // PDF rendering is a platform power. With a host surface wired this draws
    // the real thing; without one it reports the absence rather than drawing
    // something that looks like a rendered document.
    final surface = context.capabilities.pdfBuilder;
    if (surface != null) {
      return applyCommonWrappers(
        Builder(
          builder: (ctx) =>
              surface(ctx, properties, surfaceEventsFor(properties, context),
                  surfaceAssetsFor(context)) ??
              const SizedBox.shrink(),
        ),
        properties,
        context,
      );
    }

    final raw = context.resolve<dynamic>(properties['src']);
    final ref = AssetRef.parse(raw);
    final height = context.resolve<num?>(properties['height'])?.toDouble();
    final onError = actionOf(properties['onError'], context);

    // PDF open parameters — the standard fragment every browser viewer reads,
    // which is how page, zoom and chrome stay addressable from the DSL rather
    // than belonging to the viewer.
    // One-way: the fragment carries page/zoom *into* the embedded viewer and
    // the viewer reports nothing back, so there is no change to write to
    // state. `resolve` covers both declared branches.
    final page = context.resolve<num?>(properties['page'])?.toInt();
    final zoom = context.resolve<num?>(properties['zoom'])?.toDouble();
    final showToolbar = context.resolve<bool?>(properties['showToolbar']) ?? true;
    final showPageNav = context.resolve<bool?>(properties['showPageNav']) ?? true;
    final showZoom = context.resolve<bool?>(properties['showZoom']) ?? true;
    final fit = context.resolve<String?>(properties['fit']) ?? 'width';

    // A document that cannot be shown leaves its slot empty at the declared
    // height. Why goes to `onError` and to the host's failure part, not to
    // the layout (spec 12 §12.11).
    Widget undrawn(String message) => Undrawn(
          message: message,
          action: 'pdfViewer',
          renderContext: context,
          onError: onError,
          height: height ?? 240,
        );

    if (ref == null) return undrawn('pdfViewer: no src');

    if (!(debugPdfSupported ?? pdfViewSupported)) {
      return undrawn(
          'pdfViewer: this runtime has no PDF renderer on this platform');
    }

    // The browser fetches the document itself, so it needs a URL it can
    // resolve: a network URL or an inline data: URI. Bundle- and origin-served
    // documents are read by the host and handed over as data:.
    final source = switch (ref.form) {
      AssetForm.network || AssetForm.data => ref.uri,
      _ => null,
    };

    if (source == null) {
      return undrawn(
          'pdfViewer: ${ref.form.name} sources need the host to supply bytes');
    }

    return (debugBuildPdfView ?? buildPdfView)(
      source: _withOpenParameters(
        source,
        page: page,
        zoom: zoom,
        fit: fit,
        showToolbar: showToolbar,
        showPageNav: showPageNav,
        showZoom: showZoom,
      ),
      height: height ?? 480,
    );
  }
}

/// Appends the PDF open-parameter fragment (Adobe's `#page=`, `#zoom=`, …),
/// which every browser viewer honours.
String _withOpenParameters(
  String source, {
  int? page,
  double? zoom,
  required String fit,
  required bool showToolbar,
  required bool showPageNav,
  required bool showZoom,
}) {
  final parts = <String>[
    if (page != null) 'page=$page',
    if (zoom != null)
      'zoom=${(zoom * 100).round()}'
    else if (fit == 'width')
      'view=FitH'
    else if (fit == 'height')
      'view=FitV'
    else
      'view=Fit',
    if (!showToolbar) 'toolbar=0',
    if (!showPageNav) 'navpanes=0',
    // No dedicated open parameter for the zoom control; hiding it means
    // pinning the view so the control has nothing to change.
    if (!showZoom && zoom == null) 'view=Fit',
  ];
  if (parts.isEmpty) return source;
  // A data: URI carries no fragment slot, so parameters are dropped rather
  // than corrupting the payload.
  if (source.startsWith('data:')) return source;
  final base = source.split('#').first;
  return '$base#${parts.join('&')}';
}

