import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'event_tree.dart';

/// Takes the taps on descendants without a handler of their own, for a widget
/// that delegates (14 §14.7) or listens to `tap` in its `on`.
class TapZone extends StatelessWidget {
  const TapZone({super.key, required this.node, required this.child});

  final EventNode node;
  final Widget child;

  void _tapped(BuildContext context, TapUpDetails details) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
        result, details.globalPosition, View.of(context).viewId);
    // The deepest is the first.
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && target.metaData is EventNode) {
        final hit = target.metaData as EventNode;
        node.context.actionHandler.events.tapped(hit);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        // Each activation is offered by the descendant it belongs to.
        excludeFromSemantics: true,
        onTapUp: (details) => _tapped(context, details),
        child: MetaData(
          metaData: node,
          behavior: HitTestBehavior.translucent,
          child: child,
        ),
      );
}

/// A widget that stands in a [TapZone].
class TapZoneMember extends StatelessWidget {
  const TapZoneMember({super.key, required this.node, required this.child});

  final EventNode node;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final member = MetaData(
      metaData: node,
      behavior: HitTestBehavior.translucent,
      child: child,
    );
    if (!node.offersDelegatedTap) return member;
    void activate() => node.context.actionHandler.events.tapped(node);
    return Semantics(
      container: true,
      onTap: activate,
      child: CallbackShortcuts(
        bindings: {
          for (final key in [
            LogicalKeyboardKey.enter,
            LogicalKeyboardKey.numpadEnter,
            LogicalKeyboardKey.space,
          ])
            SingleActivator(key): activate,
        },
        child: Focus(debugLabel: 'delegated tap', child: member),
      ),
    );
  }
}
