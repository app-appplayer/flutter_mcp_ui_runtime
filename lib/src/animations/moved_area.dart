import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A page, in which a [Moved] widget takes a touch where it is drawn, also
/// outside the bounds of the widgets around it.
class MovedArea extends SingleChildRenderObjectWidget {
  const MovedArea({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMovedArea();
}

/// A widget that is drawn away from where it was laid out.
class Moved extends SingleChildRenderObjectWidget {
  const Moved({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMoved();
}

class _RenderMovedArea extends RenderProxyBox {
  final Set<_RenderMoved> _moved = {};

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    // What lies outside a parent is drawn over what came before it, so it is
    // asked first.
    var hit = false;
    for (final moved in _moved.toList().reversed) {
      if (!moved._isBeyondParent(this, position)) continue;
      hit = result.addWithPaintTransform(
            transform: moved.getTransformTo(this),
            position: position,
            hitTest: (result, position) =>
                moved.hitTest(result, position: position),
          ) ||
          hit;
    }
    return super.hitTest(result, position: position) || hit;
  }
}

class _RenderMoved extends RenderProxyBox {
  _RenderMovedArea? _area;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    RenderObject? at = parent;
    while (at != null && at is! _RenderMovedArea) {
      at = at.parent;
    }
    _area = at as _RenderMovedArea?;
    _area?._moved.add(this);
  }

  @override
  void detach() {
    _area?._moved.remove(this);
    _area = null;
    super.detach();
  }

  /// Its own bounds say where it was laid out, not where it is.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      hitTestChildren(result, position: position);

  /// Whether a widget between this and [area] keeps a touch at [position]
  /// from it because it lies outside that widget, though it is drawn there.
  bool _isBeyondParent(_RenderMovedArea area, Offset position) {
    if (!hasSize) return false;
    var beyond = false;
    RenderObject child = this;
    for (var at = parent; at != null && at != area; at = at.parent) {
      // What is not drawn takes nothing.
      if (!at.paintsChild(child)) return false;
      final toArea = at.getTransformTo(area);
      final inverse = Matrix4.tryInvert(toArea);
      if (inverse == null) return false;
      final local = MatrixUtils.transformPoint(inverse, position);
      final clip = at.describeApproximatePaintClip(child);
      if (clip != null && !clip.contains(local)) return false;
      if (at is RenderIgnorePointer && at.ignoring) return false;
      if (at is RenderAbsorbPointer && at.absorbing) return false;
      if (at is RenderBox && at.hasSize && !at.size.contains(local)) {
        beyond = true;
      }
      child = at;
    }
    return beyond;
  }
}
