import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;

import '../../renderer/render_context.dart';
import '../widget_factory.dart';

/// Factory for `splitter`.
///
/// Divides a fixed area between siblings: dragging a gutter takes space from
/// one pane and gives it to the next, so the total never changes. `resizable`
/// is the other shape — one box sized against the layout around it.
class SplitterFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    final childDefs = properties['children'] as List<dynamic>? ?? const [];
    if (childDefs.length < 2) {
      // One pane has nothing to divide against.
      return childDefs.isEmpty
          ? const SizedBox.shrink()
          : context.renderer.renderWidget(
              Map<String, dynamic>.from(childDefs.first as Map), context);
    }

    final horizontal =
        (context.resolve<String?>(properties['orientation']) ?? 'horizontal') ==
            'horizontal';
    final gutterSize =
        context.resolve<num?>(properties['gutterSize'])?.toDouble() ?? 8.0;
    // `sizes` is `array<number> | binding`. A bare state path is read
    // from state; anything else (a literal array, a `{{...}}` expression)
    // goes through the normal resolver.
    final rawSizesProperty = properties['sizes'];
    final sizesBinding = rawSizesProperty is String
        ? RegExp(r'^\{\{\s*([\w.]+)\s*\}\}$')
                .firstMatch(rawSizesProperty)
                ?.group(1) ??
            (rawSizesProperty.contains('{{') ? null : rawSizesProperty)
        : null;
    final onDragEnd = actionOf(properties['onDragEnd'], context);

    final rawSizes = sizesBinding != null
        ? context.getState(sizesBinding)
        : context.resolve<dynamic>(rawSizesProperty);
    final sizes = rawSizes is List && rawSizes.length == childDefs.length
        ? rawSizes.map((e) => (e as num).toDouble()).toList()
        : List<double>.filled(childDefs.length, 1 / childDefs.length);

    final minSizes = listOf(properties['minSizes'], context)
            ?.map((e) => (e as num).toDouble())
            .toList() ??
        List<double>.filled(childDefs.length, 0.05);
    final declared = listOf(properties['collapsible'], context) ?? const [];

    return _Splitter(
      horizontal: horizontal,
      gutterSize: gutterSize,
      sizes: sizes,
      minSizes: [
        for (var i = 0; i < childDefs.length; i++)
          i < minSizes.length ? minSizes[i] : 0.05,
      ],
      collapsible: [
        for (var i = 0; i < childDefs.length; i++)
          i < declared.length && (boolOf(declared[i], context) ?? false),
      ],
      children: [
        for (final def in childDefs)
          context.renderer
              .renderWidget(Map<String, dynamic>.from(def as Map), context),
      ],
      onChanged: (next) {
        if (sizesBinding != null) context.setValue(sizesBinding, next);
      },
      onDragEnd: (next) {
        if (onDragEnd == null) return;
        context.actionHandler.execute(
          onDragEnd,
          context.createChildContext(
            variables: {
              'event': {'value': next, 'type': 'dragEnd'},
            },
          ),
        );
      },
    );
  }
}

class _Splitter extends StatefulWidget {
  const _Splitter({
    required this.children,
    required this.sizes,
    required this.minSizes,
    required this.collapsible,
    required this.horizontal,
    required this.gutterSize,
    required this.onChanged,
    required this.onDragEnd,
  });

  final List<Widget> children;
  final List<double> sizes;
  final List<double> minSizes;

  /// Whether a pane dragged below its minimum closes.
  final List<bool> collapsible;
  final bool horizontal;
  final double gutterSize;
  final ValueChanged<List<double>> onChanged;
  final ValueChanged<List<double>> onDragEnd;

  @override
  State<_Splitter> createState() => _SplitterState();
}

class _SplitterState extends State<_Splitter> {
  late List<double> _sizes = List<double>.from(widget.sizes);

  @override
  void didUpdateWidget(_Splitter old) {
    super.didUpdateWidget(old);
    if (!listEquals(old.sizes, widget.sizes)) _sizes = List<double>.from(widget.sizes);
  }

  /// The sizes a drag began from, and how far the pointer has gone since.
  /// A pane follows the pointer, so it opens again where it closed.
  List<double> _from = const [];
  double _travel = 0;

  void _start() {
    _from = List<double>.from(_sizes);
    _travel = 0;
  }

  /// What pane [index] is when it is asked to be [size].
  double _allowed(int index, double size) => size >= widget.minSizes[index]
      ? size
      : widget.collapsible[index]
          ? 0
          : widget.minSizes[index];

  void _drag(int gutter, double deltaFraction) {
    _travel += deltaFraction;
    final next = List<double>.from(_from);
    final a = gutter, b = gutter + 1;
    // Space moves between the two adjacent panes only, so the total stays.
    final both = _from[a] + _from[b];
    next[a] = _allowed(a, _from[a] + _travel);
    next[b] = both - next[a];
    final allowed = _allowed(b, next[b]);
    if (allowed != next[b]) {
      next[b] = allowed;
      next[a] = both - allowed;
    }
    if (listEquals(next, _sizes)) return;
    setState(() => _sizes = next);
    widget.onChanged(next);
  }

  /// A pane that can close keeps its child: at nothing the child is laid out
  /// at the pane's minimum, out of sight and out of reach.
  Widget _pane(int index, double available) {
    final child = widget.children[index];
    if (!widget.collapsible[index]) return child;
    final closed = _sizes[index] == 0;
    final extent =
        available * (closed ? widget.minSizes[index] : _sizes[index]);
    final horizontal = widget.horizontal;
    return ExcludeFocus(
      excluding: closed,
      child: ExcludeSemantics(
        excluding: closed,
        child: ClipRect(
          child: OverflowBox(
            fit: OverflowBoxFit.deferToChild,
            alignment: AlignmentDirectional.topStart,
            minWidth: horizontal ? extent : null,
            maxWidth: horizontal ? extent : null,
            minHeight: horizontal ? null : extent,
            maxHeight: horizontal ? null : extent,
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, constraints) {
        final extent =
            widget.horizontal ? constraints.maxWidth : constraints.maxHeight;
        final gutters = widget.children.length - 1;
        final available = extent - gutters * widget.gutterSize;

        final slivers = <Widget>[];
        for (var i = 0; i < widget.children.length; i++) {
          slivers.add(
            SizedBox(
              width: widget.horizontal ? available * _sizes[i] : null,
              height: widget.horizontal ? null : available * _sizes[i],
              child: _pane(i, available),
            ),
          );
          if (i < gutters) {
            slivers.add(
              MouseRegion(
                cursor: widget.horizontal
                    ? SystemMouseCursors.resizeColumn
                    : SystemMouseCursors.resizeRow,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart:
                      widget.horizontal ? (_) => _start() : null,
                  onVerticalDragStart:
                      widget.horizontal ? null : (_) => _start(),
                  onHorizontalDragUpdate: widget.horizontal
                      ? (d) => _drag(i, d.delta.dx / available)
                      : null,
                  onVerticalDragUpdate: widget.horizontal
                      ? null
                      : (d) => _drag(i, d.delta.dy / available),
                  onHorizontalDragEnd:
                      widget.horizontal ? (_) => widget.onDragEnd(_sizes) : null,
                  onVerticalDragEnd:
                      widget.horizontal ? null : (_) => widget.onDragEnd(_sizes),
                  child: Container(
                    width: widget.horizontal ? widget.gutterSize : null,
                    height: widget.horizontal ? null : widget.gutterSize,
                    color: Theme.of(context).dividerColor,
                  ),
                ),
              ),
            );
          }
        }

        return widget.horizontal
            ? Row(children: slivers)
            : Column(children: slivers);
      },
    );
  }
}
