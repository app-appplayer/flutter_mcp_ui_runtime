import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import '../../renderer/render_context.dart';
import '../asset_picture.dart';
import '../widget_factory.dart';

/// `lightbox` (10 §10.21) — full-screen pictures to zoom and swipe through.
class LightboxWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    final images = [
      for (final image in listOf(properties['images'], context) ?? const [])
        if (stringOf(image, context) case final String source) source,
    ];
    if (images.isEmpty) return const SizedBox.shrink();

    final onIndexChanged = actionOf(properties['onIndexChanged'], context);
    final onClose = actionOf(properties['onClose'], context);
    final background =
        parseColor(context.resolve(properties['backgroundColor']), context) ??
            Colors.black;
    return applyCommonWrappers(
      _Lightbox(
        pictures: [
          for (final source in images)
            assetPicture(source, context,
                missing: ColoredBox(color: Colors.grey.shade800)),
        ],
        initialIndex: (intOf(properties['initialIndex'], context) ?? 0)
            .clamp(0, images.length - 1),
        allowZoom: boolOf(properties['allowZoom'], context) ?? true,
        allowSwipe: boolOf(properties['allowSwipe'], context) ?? true,
        maxZoom: numberOf(properties['maxZoom'], context) ?? 4,
        background: background,
        closeWord: context.wordOrNull('action.close'),
        onIndexChanged: onIndexChanged == null
            ? null
            : (index) => context.actionHandler.execute(
                  onIndexChanged,
                  context.createChildContext(variables: {
                    'event': {'index': index},
                  }),
                ),
        onClose: onClose == null
            ? null
            : () => context.actionHandler.execute(onClose, context),
      ),
      properties,
      context,
    );
  }
}

class _Lightbox extends StatefulWidget {
  const _Lightbox({
    required this.pictures,
    required this.initialIndex,
    required this.allowZoom,
    required this.allowSwipe,
    required this.maxZoom,
    required this.background,
    this.closeWord,
    this.onIndexChanged,
    this.onClose,
  });

  final List<Widget> pictures;
  final int initialIndex;
  final bool allowZoom;
  final bool allowSwipe;
  final double maxZoom;
  final Color background;
  final String? closeWord;
  final ValueChanged<int>? onIndexChanged;
  final VoidCallback? onClose;

  @override
  State<_Lightbox> createState() => _LightboxState();
}

class _LightboxState extends State<_Lightbox> {
  late final PageController _pages =
      PageController(initialPage: widget.initialIndex);
  bool _zoomed = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onClose = widget.onClose;
    final pages = PageView.builder(
      controller: _pages,
      // A drag on a zoomed picture moves the picture.
      physics: widget.allowSwipe && !_zoomed
          ? const PageScrollPhysics()
          : const NeverScrollableScrollPhysics(),
      itemCount: widget.pictures.length,
      onPageChanged: (index) {
        if (_zoomed) setState(() => _zoomed = false);
        widget.onIndexChanged?.call(index);
      },
      itemBuilder: (_, index) => widget.allowZoom
          ? _Zoomable(
              maxScale: widget.maxZoom,
              onZoomed: (zoomed) {
                if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
              },
              child: Center(child: widget.pictures[index]),
            )
          : Center(child: widget.pictures[index]),
    );
    final surface = ColoredBox(color: widget.background, child: pages);
    if (onClose == null) return surface;
    final onBackground =
        ThemeData.estimateBrightnessForColor(widget.background) ==
                Brightness.dark
            ? Colors.white
            : Colors.black;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): onClose,
      },
      child: Focus(
        autofocus: true,
        child: Stack(
          children: [
            Positioned.fill(child: surface),
            PositionedDirectional(
              top: 0,
              end: 0,
              child: SafeArea(
                child: IconButton(
                  icon: const Icon(Icons.close),
                  color: onBackground,
                  tooltip: widget.closeWord,
                  onPressed: onClose,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A picture zoomed by pinching or by a double tap.
class _Zoomable extends StatefulWidget {
  const _Zoomable({
    required this.maxScale,
    required this.onZoomed,
    required this.child,
  });

  final double maxScale;
  final ValueChanged<bool> onZoomed;
  final Widget child;

  @override
  State<_Zoomable> createState() => _ZoomableState();
}

class _ZoomableState extends State<_Zoomable> {
  final TransformationController _view = TransformationController();
  Offset _tapped = Offset.zero;

  bool get _isZoomed => _view.value.getMaxScaleOnAxis() > 1.01;

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  void _toggle() {
    if (_isZoomed) {
      _view.value = Matrix4.identity();
    } else {
      final scale = widget.maxScale < 2 ? widget.maxScale : 2.0;
      _view.value = Matrix4.identity()
        ..translateByDouble(
            _tapped.dx * (1 - scale), _tapped.dy * (1 - scale), 0, 1)
        ..scaleByDouble(scale, scale, 1, 1);
    }
    widget.onZoomed(_isZoomed);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onDoubleTapDown: (details) => _tapped = details.localPosition,
        onDoubleTap: _toggle,
        child: InteractiveViewer(
          transformationController: _view,
          maxScale: widget.maxScale,
          minScale: 1,
          onInteractionEnd: (_) => widget.onZoomed(_isZoomed),
          child: widget.child,
        ),
      );
}
