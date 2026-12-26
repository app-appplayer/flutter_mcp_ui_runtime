import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../decoration/box_decoration_resolver.dart';
import '../widget_factory.dart';
import 'drop_cap.dart';
import 'span_gradients.dart';
import 'text_style_reader.dart';

/// `richText` (02 §2.5.2) — runs of text and inline widgets as one paragraph.
class RichTextWidgetFactory extends WidgetFactory with TextStyleReader {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    final base = textStyleOf(properties['style'], context);
    final shader = styleMapOf(properties['style'], context)?['shader'];
    final gradient =
        BoxDecorationResolver.resolveGradient(shader, context, this);
    final drawn = baseTextStyle(base, context);

    final widget = _RichText(
      style: gradient == null
          ? drawn
          : (drawn ?? const TextStyle()).copyWith(color: Colors.white),
      spans: _spans(properties['spans'], context, drawn?.fontSize),
      dropCap: _dropCap(properties['dropCap'], context),
      textAlign: textAlignOf(readEnum(properties['textAlign'], context)),
      textDirection:
          textDirectionOf(readEnum(properties['textDirection'], context)),
      softWrap: boolOf(properties['softWrap'], context) ?? true,
      overflow: textOverflowOf(readEnum(properties['overflow'], context)),
      textScaler: switch (numberOf(properties['textScaleFactor'], context)) {
        final double factor => TextScaler.linear(factor),
        _ => null,
      },
      maxLines: intOf(properties['maxLines'], context),
    );
    final Widget filled = gradient == null
        ? widget
        : BoxDecorationResolver.filledWith(gradient, widget);
    return applyCommonWrappers(
      widget.spans.any((run) => run.isFilled)
          ? SpanGradients(child: filled)
          : filled,
      properties,
      context,
    );
  }

  _DropCap? _dropCap(Object? raw, RenderContext context) {
    final value = context.resolve<Object?>(raw);
    if (value is! Map) return null;
    return (
      lines: intOf(value['lines'], context) ?? 3,
      glyph: stringOf(value['glyph'], context),
      style: textStyleOf(value['style'], context),
    );
  }

  List<_Run> _spans(Object? raw, RenderContext context, double? fontSize) => [
        for (final span in listOf(raw, context) ?? const [])
          if (span is Map)
            _run(Map<String, dynamic>.from(span), context, fontSize),
      ];

  _Run _run(Map<String, dynamic> span, RenderContext context, double? size) {
    final inline = span['widget'];
    if (inline is Map) {
      final baseline = switch (readEnum(span['baseline'], context)) {
        'ideographic' => TextBaseline.ideographic,
        _ => TextBaseline.alphabetic,
      };
      final alignment = switch (readEnum(span['alignment'], context)) {
        'top' => PlaceholderAlignment.top,
        'middle' => PlaceholderAlignment.middle,
        'aboveBaseline' => PlaceholderAlignment.aboveBaseline,
        'belowBaseline' => PlaceholderAlignment.belowBaseline,
        'baseline' => PlaceholderAlignment.baseline,
        _ => PlaceholderAlignment.bottom,
      };
      return _Run(
        inline: WidgetSpan(
          alignment: alignment,
          baseline: baseline,
          child: context.buildWidget(Map<String, dynamic>.from(inline)),
        ),
      );
    }
    final style = context.themeManager
        .applyFonts(textStyleOf(span['style'], context, fontSize: size));
    final gradient = BoxDecorationResolver.resolveGradient(
        styleMapOf(span['style'], context)?['shader'], context, this);
    final onTap = actionOf(span['onTap'], context);
    return _Run(
      // A span list arrives resolved, so a bound number is a number here.
      text: context.resolve<Object?>(span['text'])?.toString(),
      style: gradient == null
          ? style
          : (style ?? const TextStyle()).copyWith(color: Colors.white),
      gradient: gradient,
      onTap: onTap == null
          ? null
          : () => context.actionHandler.execute(onTap, context),
      children: _spans(span['children'], context, style?.fontSize ?? size),
    );
  }
}

typedef _DropCap = ({int lines, String? glyph, TextStyle? style});

/// One span as the document wrote it: text, or an inline widget.
class _Run {
  const _Run({
    this.text,
    this.style,
    this.gradient,
    this.onTap,
    this.children = const [],
    this.inline,
  });

  final String? text;
  final TextStyle? style;

  /// Fills the run in place of a colour.
  final Gradient? gradient;
  final VoidCallback? onTap;

  bool get isFilled => gradient != null || children.any((run) => run.isFilled);
  final List<_Run> children;
  final WidgetSpan? inline;
}

class _RichText extends StatefulWidget {
  const _RichText({
    required this.style,
    required this.spans,
    required this.dropCap,
    required this.textAlign,
    required this.textDirection,
    required this.softWrap,
    required this.overflow,
    required this.textScaler,
    required this.maxLines,
  });

  final TextStyle? style;
  final List<_Run> spans;
  final _DropCap? dropCap;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final bool softWrap;
  final TextOverflow? overflow;
  final TextScaler? textScaler;
  final int? maxLines;

  @override
  State<_RichText> createState() => _RichTextState();
}

class _RichTextState extends State<_RichText> {
  /// The tap recognizers of the spans, in the order they are written. They
  /// outlive a redraw, so a tap under way is not lost with it.
  final List<TapGestureRecognizer> _taps = [];

  @override
  void dispose() {
    for (final tap in _taps) {
      tap.dispose();
    }
    super.dispose();
  }

  TapGestureRecognizer _tap(int index, VoidCallback onTap) {
    if (index == _taps.length) _taps.add(TapGestureRecognizer());
    return _taps[index]..onTap = onTap;
  }

  @override
  Widget build(BuildContext context) {
    var taps = 0;
    InlineSpan span(_Run run) {
      if (run.inline case final WidgetSpan inline) return inline;
      final onTap = run.onTap;
      final recognizer = onTap == null ? null : _tap(taps++, onTap);
      final children =
          run.children.isEmpty ? null : run.children.map(span).toList();
      final gradient = run.gradient;
      return gradient == null
          ? TextSpan(
              text: run.text,
              style: run.style,
              recognizer: recognizer,
              children: children)
          : GradientSpan(
              text: run.text,
              style: run.style,
              recognizer: recognizer,
              children: children,
              gradient: gradient);
    }

    final paragraph = TextSpan(
      style: widget.style,
      children: widget.spans.map(span).toList(),
    );
    final dropCap = widget.dropCap;
    if (dropCap != null) {
      return DropCapText(
        span: paragraph,
        capStyle: dropCap.style,
        glyph: dropCap.glyph,
        lines: dropCap.lines,
        textAlign: widget.textAlign,
        textDirection: widget.textDirection,
        textScaler: widget.textScaler,
      );
    }
    return Text.rich(
      paragraph,
      textAlign: widget.textAlign,
      textDirection: widget.textDirection,
      softWrap: widget.softWrap,
      overflow: widget.overflow ?? TextOverflow.clip,
      textScaler: widget.textScaler,
      maxLines: widget.maxLines,
    );
  }
}
