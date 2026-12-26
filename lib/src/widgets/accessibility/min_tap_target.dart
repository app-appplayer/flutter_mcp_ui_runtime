import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'touch_target_size.dart';

/// Gives [child] a hit region of at least 48×48 (13 §13.6). It is drawn at
/// its own size in the middle; a touch beside it counts as one on it.
class MinTapTarget extends SingleChildRenderObjectWidget {
  const MinTapTarget({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMinTapTarget();
}

class _RenderMinTapTarget extends RenderShiftedBox {
  _RenderMinTapTarget() : super(null);

  static const double _least = TouchTargetSize.minimum;

  @override
  double computeMinIntrinsicWidth(double height) =>
      math.max(super.computeMinIntrinsicWidth(height), _least);
  @override
  double computeMaxIntrinsicWidth(double height) =>
      math.max(super.computeMaxIntrinsicWidth(height), _least);
  @override
  double computeMinIntrinsicHeight(double width) =>
      math.max(super.computeMinIntrinsicHeight(width), _least);
  @override
  double computeMaxIntrinsicHeight(double width) =>
      math.max(super.computeMaxIntrinsicHeight(width), _least);

  Size _around(BoxConstraints constraints, Size child) => constraints.constrain(
      Size(math.max(child.width, _least), math.max(child.height, _least)));

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _around(constraints, child?.getDryLayout(constraints) ?? Size.zero);

  @override
  double? computeDryBaseline(
      BoxConstraints constraints, TextBaseline baseline) {
    final child = this.child;
    final own = child?.getDryBaseline(constraints, baseline);
    if (child == null || own == null) return null;
    final inner = child.getDryLayout(constraints);
    return own + (_around(constraints, inner).height - inner.height) / 2;
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = _around(constraints, Size.zero);
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    markNeedsSemanticsUpdate();
    size = _around(constraints, child.size);
    (child.parentData! as BoxParentData).offset =
        Alignment.center.alongOffset(size - child.size as Offset);
  }

  /// Assistive technology is told the region, not what is drawn in it.
  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    final child = this.child;
    if (child == null || !child.hasSize) return;
    if (child.size.width < _least || child.size.height < _least) {
      config.isSemanticBoundary = true;
      config.isMergingSemanticsOfDescendants = true;
    }
  }

  /// The region stands for the one thing to tap in it. With more than one,
  /// each stays a target of its own.
  @override
  void assembleSemanticsNode(SemanticsNode node, SemanticsConfiguration config,
      Iterable<SemanticsNode> children) {
    if (config.isMergingSemanticsOfDescendants) {
      var targets = 0;
      void count(SemanticsNode node) {
        if (node.getSemanticsData().hasAction(SemanticsAction.tap)) targets++;
        if (node.mergeAllDescendantsIntoThisNode) return;
        node.visitChildren((child) {
          count(child);
          return true;
        });
      }

      children.forEach(count);
      config.isMergingSemanticsOfDescendants = targets <= 1;
    }
    super.assembleSemanticsNode(node, config, children);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (super.hitTest(result, position: position)) return true;
    final child = this.child;
    if (child == null || !size.contains(position)) return false;
    final offset = (child.parentData! as BoxParentData).offset;
    if ((offset & child.size).contains(position)) return false;
    final center = child.size.center(Offset.zero);
    return result.addWithRawTransform(
      transform: MatrixUtils.forceToPoint(center),
      position: center,
      hitTest: (result, _) => child.hitTest(result, position: center),
    );
  }
}
