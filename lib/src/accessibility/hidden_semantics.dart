import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Hides [child] from assistive technology, all but what stands in a
/// [ShownSemantics] in it (13 §13.8).
class HiddenSemantics extends StatelessWidget {
  const HiddenSemantics({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      _Hidden(child: _HiddenScope(child: child));
}

/// Keeps [child] in the accessibility tree where something around it is
/// hidden. Anywhere else it is its child.
class ShownSemantics extends StatelessWidget {
  const ShownSemantics({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_HiddenScope>() == null
          ? child
          : _Shown(child: child);
}

class _HiddenScope extends InheritedWidget {
  const _HiddenScope({required super.child});

  @override
  bool updateShouldNotify(_HiddenScope oldWidget) => false;
}

class _Hidden extends SingleChildRenderObjectWidget {
  const _Hidden({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderHidden();
}

class _Shown extends SingleChildRenderObjectWidget {
  const _Shown({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderShown();
}

class _RenderShown extends RenderProxyBox {
  _RenderHidden? _under;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    var above = parent;
    while (above != null && above is! _RenderHidden) {
      above = above.parent;
    }
    _under = above as _RenderHidden?;
    _under?._add(this);
  }

  @override
  void detach() {
    _under?._remove(this);
    _under = null;
    super.detach();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = true;
  }
}

class _RenderHidden extends RenderProxyBox {
  final Set<_RenderShown> _shown = {};
  Map<_RenderShown, Matrix4> _places = const {};
  bool _watching = false;

  void _add(_RenderShown shown) {
    _shown.add(shown);
    markNeedsSemanticsUpdate();
    _watch();
  }

  void _remove(_RenderShown shown) {
    _shown.remove(shown);
    if (attached) markNeedsSemanticsUpdate();
  }

  /// What lies between the two is not in the semantics tree, so a scroll or a
  /// layout there does not say that the shown part has moved.
  void _watch() {
    if (_watching) return;
    _watching = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _watching = false;
      if (!attached || _shown.isEmpty) return;
      final places = {
        for (final shown in _shown)
          if (shown.hasSize) shown: shown.getTransformTo(this),
      };
      final moved = places.length != _places.length ||
          places.entries.any((entry) => _places[entry.key] != entry.value);
      _places = places;
      if (moved) {
        markNeedsSemanticsUpdate();
        SchedulerBinding.instance.ensureVisualUpdate();
      }
      _watch();
    }, debugLabel: 'HiddenSemantics');
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    // A node of its own, so that an update has somewhere to start.
    config
      ..isSemanticBoundary = true
      ..explicitChildNodes = true;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    // By the order of the tree, and past what is off stage.
    void find(RenderObject child) {
      if (child is _RenderShown || child is _RenderHidden) {
        visitor(child);
      } else {
        child.visitChildrenForSemantics(find);
      }
    }

    if (_shown.isNotEmpty) super.visitChildrenForSemantics(find);
  }
}
