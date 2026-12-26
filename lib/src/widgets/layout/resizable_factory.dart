import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../../utils/binding_path.dart';
import '../widget_factory.dart';

/// Factory for `resizable`.
///
/// Sizes one box against whatever surrounds it. `splitter` is the other shape
/// — a fixed area divided between siblings.
class ResizableFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    final childDef = properties['child'] as Map<String, dynamic>?;
    if (childDef == null) return const SizedBox.shrink();

    final widthBinding = twoWayPath(properties['width']);
    final heightBinding = twoWayPath(properties['height']);
    final handles = (listOf(properties['handles'], context) ??
            const ['bottomEnd'])
        .map((e) => e.toString())
        .toSet();
    final keepRatio =
        boolOf(properties['keepAspectRatio'], context) ?? false;
    final onResize = actionOf(properties['onResize'], context);
    final onResizeEnd = actionOf(properties['onResizeEnd'], context);

    // `resolve` handles both branches — a literal number and a binding
    // expression — so the read needs no special case for the bound form.
    double? read(dynamic raw) => numberOf(raw, context)?.toDouble();

    void emit(Map<String, dynamic>? action, double w, double h, String type) {
      if (action == null) return;
      context.actionHandler.execute(
        action,
        context.createChildContext(
          variables: {
            'event': {'width': w, 'height': h, 'type': type},
          },
        ),
      );
    }

    return _Resizable(
      width: read(properties['width']),
      height: read(properties['height']),
      minWidth: numberOf(properties['minWidth'], context)?.toDouble(),
      maxWidth: numberOf(properties['maxWidth'], context)?.toDouble(),
      minHeight: numberOf(properties['minHeight'], context)?.toDouble(),
      maxHeight: numberOf(properties['maxHeight'], context)?.toDouble(),
      handles: handles,
      keepAspectRatio: keepRatio,
      onResize: (w, h) {
        if (widthBinding != null) context.setValue(widthBinding, w);
        if (heightBinding != null) context.setValue(heightBinding, h);
        emit(onResize, w, h, 'resize');
      },
      // Prefer this for persistence — onResize fires per frame.
      onResizeEnd: (w, h) => emit(onResizeEnd, w, h, 'resizeEnd'),
      child: context.renderer.renderWidget(childDef, context),
    );
  }
}

class _Resizable extends StatefulWidget {
  const _Resizable({
    required this.handles,
    required this.keepAspectRatio,
    required this.onResize,
    required this.onResizeEnd,
    required this.child,
    this.width,
    this.height,
    this.minWidth,
    this.maxWidth,
    this.minHeight,
    this.maxHeight,
  });

  final Set<String> handles;
  final bool keepAspectRatio;
  final void Function(double width, double height) onResize;
  final void Function(double width, double height) onResizeEnd;
  final Widget child;
  final double? width;
  final double? height;
  final double? minWidth;
  final double? maxWidth;
  final double? minHeight;
  final double? maxHeight;

  @override
  State<_Resizable> createState() => _ResizableState();
}

class _ResizableState extends State<_Resizable> {
  double? _w;
  double? _h;

  @override
  void initState() {
    super.initState();
    _w = widget.width;
    _h = widget.height;
  }

  // The size a drag began at and how far it has gone. A size is whole
  // logical pixels, and the fractions a drag moves by are kept here so they
  // are neither lost to rounding nor summed into the bound value.
  double _fromW = 0;
  double _fromH = 0;
  double _movedW = 0;
  double _movedH = 0;

  void _begin() {
    _fromW = _w ?? 0;
    _fromH = _h ?? 0;
    _movedW = 0;
    _movedH = 0;
  }

  /// [byHeight]: the handle changes the height alone, so a kept ratio
  /// follows the height.
  void _apply(double dw, double dh, {bool byHeight = false}) {
    _movedW += dw;
    _movedH += dh;
    var w = _fromW + _movedW;
    var h = _fromH + _movedH;
    if (widget.keepAspectRatio && _w != null && _h != null && _fromW > 0 && _fromH > 0) {
      if (byHeight) {
        w = h * (_fromW / _fromH);
      } else {
        h = w * (_fromH / _fromW);
      }
    }
    w = w.roundToDouble();
    h = h.roundToDouble();
    if (widget.minWidth != null && w < widget.minWidth!) w = widget.minWidth!;
    if (widget.maxWidth != null && w > widget.maxWidth!) w = widget.maxWidth!;
    if (widget.minHeight != null && h < widget.minHeight!) h = widget.minHeight!;
    if (widget.maxHeight != null && h > widget.maxHeight!) h = widget.maxHeight!;
    setState(() {
      _w = w;
      _h = h;
    });
    widget.onResize(w, h);
  }

  /// One handle. [horizontal] and [vertical] say which way dragging it
  /// outwards points along each axis (+1 or -1), or 0 where the handle does
  /// not change that dimension; `start` and `end` follow the text direction.
  Widget _handle(BuildContext context, String name) {
    final toEnd = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    final horizontal = name.endsWith('End') || name == 'end'
        ? toEnd
        : name.endsWith('Start') || name == 'start'
            ? -toEnd
            : 0.0;
    final vertical = name.startsWith('top')
        ? -1.0
        : name.startsWith('bottom')
            ? 1.0
            : 0.0;
    final corner = horizontal != 0 && vertical != 0;
    final pointsRight = horizontal > 0;
    final cursor = corner
        ? ((pointsRight == (vertical > 0))
            ? SystemMouseCursors.resizeUpLeftDownRight
            : SystemMouseCursors.resizeUpRightDownLeft)
        : horizontal != 0
            ? SystemMouseCursors.resizeLeftRight
            : SystemMouseCursors.resizeUpDown;
    final atEnd = name.endsWith('End') || name == 'end';
    final atStart = name.endsWith('Start') || name == 'start';
    return PositionedDirectional(
      // A corner sits in its corner; an edge runs the length of its side.
      start: atEnd ? null : 0,
      end: atStart ? null : 0,
      top: vertical > 0 ? null : 0,
      bottom: vertical < 0 ? null : 0,
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          onPanStart: (_) => _begin(),
          onPanUpdate: (d) => _apply(d.delta.dx * horizontal, d.delta.dy * vertical, byHeight: horizontal == 0),
          onPanEnd: (_) => widget.onResizeEnd(_w ?? 0, _h ?? 0),
          // The whole area takes the drag; only a thin mark is painted, so
          // handles on every side do not cover the content they lie on.
          behavior: HitTestBehavior.opaque,
          child: Container(
            width: corner ? 16 : (horizontal != 0 ? 6 : null),
            height: corner ? 16 : (vertical != 0 ? 6 : null),
            alignment: corner
                ? AlignmentDirectional(atEnd ? 1 : -1, vertical)
                : Alignment.center,
            child: _mark(context, corner: corner, atEnd: atEnd, vertical: vertical, sideways: horizontal != 0),
          ),
        ),
      ),
    );
  }

  /// What a handle paints: a short bar in the middle of an edge, the two
  /// outer sides of a corner.
  Widget _mark(
    BuildContext context, {
    required bool corner,
    required bool atEnd,
    required double vertical,
    required bool sideways,
  }) {
    final color = Theme.of(context).dividerColor;
    if (!corner) {
      return Container(
        width: sideways ? 3 : 24,
        height: sideways ? 24 : 3,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(1.5),
        ),
      );
    }
    final side = BorderSide(color: color, width: 3);
    return Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(
        border: BorderDirectional(
          top: vertical < 0 ? side : BorderSide.none,
          bottom: vertical > 0 ? side : BorderSide.none,
          start: atEnd ? BorderSide.none : side,
          end: atEnd ? side : BorderSide.none,
        ),
      ),
    );
  }

  static const _handleNames = [
    'top',
    'bottom',
    'start',
    'end',
    'topStart',
    'topEnd',
    'bottomStart',
    'bottomEnd',
  ];

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        SizedBox(width: _w, height: _h, child: widget.child),
        // Edges first, so a corner that shares their end stays on top.
        for (final name in _handleNames)
          if (widget.handles.contains(name)) _handle(context, name),
      ],
    );
  }
}
