import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'span_gradients.dart';

/// A paragraph whose first character stands enlarged beside its first lines.
///
/// The paragraph is cut where the last line beside the cap ends: the first
/// part flows in the column next to it, the rest across the full width below.
class DropCapText extends StatelessWidget {
  const DropCapText({
    super.key,
    required this.span,
    this.capStyle,
    this.glyph,
    this.lines = 3,
    this.textAlign,
    this.textDirection,
    this.textScaler,
    this.semanticsLabel,
  });

  /// The whole paragraph, its base style on the root.
  final TextSpan span;

  /// Laid over the style of the character the cap replaces.
  final TextStyle? capStyle;

  /// Drawn in place of the first character, which then stays in the text.
  final String? glyph;

  /// How many lines of the paragraph stand beside the cap.
  final int lines;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final TextScaler? textScaler;
  final String? semanticsLabel;

  static const double _gap = 8;

  @override
  Widget build(BuildContext context) {
    final glyph = this.glyph;
    final ornament = glyph != null && glyph.isNotEmpty;
    final leading = _firstText(span, null);
    if (leading == null) {
      return ornament || span.toPlainText().isNotEmpty
          ? Text.rich(span, textAlign: textAlign)
          : const SizedBox.shrink();
    }

    final direction =
        textDirection ?? Directionality.maybeOf(context) ?? TextDirection.ltr;
    final scaler = textScaler ?? MediaQuery.textScalerOf(context);
    final first = leading.text.characters.first;
    final body = ornament ? span : _cut(span, leading.at + first.length).$2;
    final fontSize =
        leading.style?.fontSize ?? DefaultTextStyle.of(context).style.fontSize;
    final capText = ornament ? glyph : first;
    final drawn = (leading.style ?? const TextStyle())
        .copyWith(fontSize: lines * (fontSize ?? 14), height: 1)
        .merge(capStyle);
    // A colour of its own takes the cap out of the run's gradient.
    final gradient = capStyle?.color == null ? leading.gradient : null;
    final cap = gradient == null
        ? TextSpan(text: capText, style: drawn)
        : GradientSpan(text: capText, style: drawn, gradient: gradient);
    // The inherited style reaches the drawn text, so it is measured with it.
    final inherited = DefaultTextStyle.of(context).style;

    final paragraph = LayoutBuilder(builder: (context, constraints) {
      final capPainter = TextPainter(
        text: TextSpan(style: inherited, children: [cap]),
        textDirection: direction,
        textScaler: scaler,
      )..layout();
      final capWidth = capPainter.width;
      capPainter.dispose();
      final width = constraints.hasBoundedWidth
          ? constraints.maxWidth
          : MediaQuery.sizeOf(context).width;
      final (beside, below) = _breakAfterLines(
        body,
        inherited,
        math.max(0, width - capWidth - _gap),
        direction,
        scaler,
      );
      return SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              textDirection: direction,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (gradient == null)
                  Text(capText,
                      style: drawn,
                      textDirection: direction,
                      textScaler: scaler)
                else
                  _rich(cap, direction, scaler),
                const SizedBox(width: _gap),
                Expanded(child: _rich(beside, direction, scaler)),
              ],
            ),
            if (below != null) _rich(below, direction, scaler),
          ],
        ),
      );
    });

    // The cap is a letter of the first word; read out, the paragraph is one.
    // A span with a gesture keeps its own node.
    if (_hasGesture(span)) return paragraph;
    return Semantics(
      label: semanticsLabel ??
          span.toPlainText(includePlaceholders: false),
      textDirection: direction,
      child: ExcludeSemantics(child: paragraph),
    );
  }

  Widget _rich(InlineSpan span, TextDirection direction, TextScaler scaler) =>
      Text.rich(
        span,
        textAlign: textAlign,
        textDirection: direction,
        textScaler: scaler,
      );

  /// [body] cut where the last line beside the cap ends, at [width].
  (InlineSpan, InlineSpan?) _breakAfterLines(
    TextSpan body,
    TextStyle inherited,
    double width,
    TextDirection direction,
    TextScaler scaler,
  ) {
    final painter = TextPainter(
      text: TextSpan(style: inherited, children: [body]),
      textDirection: direction,
      textScaler: scaler,
    );
    var placeholders = 0;
    body.visitChildren((child) {
      if (child is PlaceholderSpan) placeholders++;
      return true;
    });
    if (placeholders > 0) {
      // An inline widget has no size yet; a character of the line stands in.
      painter.setPlaceholderDimensions(List.filled(
        placeholders,
        PlaceholderDimensions(
          size: Size.square(
              body.style?.fontSize ?? inherited.fontSize ?? 14),
          alignment: PlaceholderAlignment.bottom,
        ),
      ));
    }
    painter.layout(maxWidth: width);
    final metrics = painter.computeLineMetrics();
    if (metrics.length <= lines) {
      painter.dispose();
      return (body, null);
    }
    final last = metrics[lines - 1];
    final within = painter.getPositionForOffset(
        Offset(last.left, last.baseline - last.ascent / 2));
    var end = painter.getLineBoundary(within).end;
    painter.dispose();
    final text = body.toPlainText(includeSemanticsLabels: false);
    final start = end;
    // The break takes the place of the space or line feed it falls on.
    while (end < text.length && (text[end] == ' ' || text[end] == '\n')) {
      end++;
      if (text[end - 1] == '\n') break;
    }
    return (_cut(body, start).$1, _cut(body, end).$2);
  }

  /// The first run with text in it, the style it is drawn in, and where in
  /// the paragraph it stands.
  static ({String text, TextStyle? style, int at, Gradient? gradient})?
      _firstText(InlineSpan span, TextStyle? above, [Gradient? filled]) {
    if (span is! TextSpan) return null;
    final style = above?.merge(span.style) ?? span.style;
    final gradient = span is GradientSpan ? span.gradient : filled;
    final text = span.text;
    if (text != null && text.isNotEmpty) {
      return (text: text, style: style, at: 0, gradient: gradient);
    }
    var at = 0;
    for (final child in span.children ?? const <InlineSpan>[]) {
      final found = _firstText(child, style, gradient);
      if (found != null) {
        return (
          text: found.text,
          style: found.style,
          at: at + found.at,
          gradient: found.gradient,
        );
      }
      at += _length(child);
    }
    return null;
  }

  static int _length(InlineSpan span) =>
      span.toPlainText(includeSemanticsLabels: false).length;

  static bool _hasGesture(InlineSpan span) {
    var found = false;
    span.visitChildren((child) {
      if (child is TextSpan && child.recognizer != null) found = true;
      return !found;
    });
    return found;
  }

  /// [span] cut at [offset] of its plain text, each side styled as before.
  static (TextSpan, TextSpan) _cut(TextSpan span, int offset) {
    var left = offset;
    final text = span.text ?? '';
    final at = math.min(left, text.length);
    left -= at;
    final before = <InlineSpan>[];
    final after = <InlineSpan>[];
    for (final child in span.children ?? const <InlineSpan>[]) {
      final length = _length(child);
      if (length <= left) {
        before.add(child);
        left -= length;
      } else if (left == 0 || child is! TextSpan) {
        after.add(child);
      } else {
        final (head, tail) = _cut(child, left);
        before.add(head);
        after.add(tail);
        left = 0;
      }
    }
    TextSpan side(String text, List<InlineSpan> children) {
      final own = text.isEmpty ? null : text;
      final within = children.isEmpty ? null : children;
      return span is GradientSpan
          ? GradientSpan(
              text: own,
              style: span.style,
              recognizer: span.recognizer,
              mouseCursor: span.mouseCursor,
              semanticsLabel: span.semanticsLabel,
              children: within,
              gradient: span.gradient,
            )
          : TextSpan(
              text: own,
              style: span.style,
              recognizer: span.recognizer,
              mouseCursor: span.mouseCursor,
              semanticsLabel: span.semanticsLabel,
              children: within,
            );
    }

    return (
      side(text.substring(0, at), before),
      side(text.substring(at), after),
    );
  }
}
