import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A run of text filled with a gradient (02 §2.5.2 `spans[].style.shader`).
/// It is drawn in one opaque colour; [SpanGradients] lays the gradient over
/// what was drawn.
class GradientSpan extends TextSpan {
  const GradientSpan({
    super.text,
    super.children,
    super.style,
    super.recognizer,
    super.mouseCursor,
    super.semanticsLabel,
    required this.gradient,
  });

  final Gradient gradient;
}

/// Fills each [GradientSpan] of the paragraphs in it with its gradient, which
/// spans the box around the run: over every line the run stands on.
class SpanGradients extends SingleChildRenderObjectWidget {
  const SpanGradients({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSpanGradients(Directionality.maybeOf(context));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderSpanGradients)
        ..direction = Directionality.maybeOf(context)
        ..markNeedsPaint();
}

class _RenderSpanGradients extends RenderProxyBox {
  _RenderSpanGradients(this.direction);

  TextDirection? direction;

  @override
  bool get alwaysNeedsCompositing => true;

  /// The paragraphs of this text; not those of a widget standing in it.
  Iterable<RenderParagraph> _paragraphs(RenderObject from) {
    final found = <RenderParagraph>[];
    from.visitChildren((child) {
      if (child is RenderParagraph) {
        found.add(child);
      } else if (child is! _RenderSpanGradients) {
        found.addAll(_paragraphs(child));
      }
    });
    return found;
  }

  static int _collect(
      InlineSpan span, int at, List<(GradientSpan, TextRange)> into) {
    if (span is! TextSpan) return at + 1;
    final index = into.length;
    var end = at + (span.text?.length ?? 0);
    for (final child in span.children ?? const <InlineSpan>[]) {
      end = _collect(child, end, into);
    }
    // Before the runs in it, which are filled over it.
    if (span is GradientSpan) {
      into.insert(index, (span, TextRange(start: at, end: end)));
    }
    return end;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final masks = <ShaderMaskLayer>[];
    for (final paragraph in _paragraphs(this)) {
      final runs = <(GradientSpan, TextRange)>[];
      _collect(paragraph.text, 0, runs);
      if (runs.isEmpty) continue;
      final place = paragraph.getTransformTo(this);
      for (final (span, range) in runs) {
        final boxes = [
          for (final box in paragraph.getBoxesForSelection(TextSelection(
              baseOffset: range.start, extentOffset: range.end)))
            MatrixUtils.transformRect(place, box.toRect()),
        ];
        if (boxes.isEmpty) continue;
        final whole = boxes.reduce((a, b) => a.expandToInclude(b));
        if (whole.isEmpty) continue;
        for (final box in boxes) {
          masks.add(ShaderMaskLayer(
            // A mask draws its shader from its own corner.
            shader: span.gradient.createShader(whole.shift(-box.topLeft),
                textDirection: direction),
            maskRect: box.shift(offset),
            blendMode: BlendMode.srcATop,
          ));
        }
      }
    }
    void draw(PaintingContext context, Offset offset, int index) {
      if (index < 0) {
        super.paint(context, offset);
      } else {
        context.pushLayer(masks[index],
            (context, offset) => draw(context, offset, index - 1), offset);
      }
    }

    draw(context, offset, masks.length - 1);
  }
}
