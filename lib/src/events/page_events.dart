import 'package:flutter/widgets.dart';

import '../actions/dispatch_origin.dart';
import '../animations/moved_area.dart';
import '../renderer/render_context.dart';
import '../widgets/widget_factory.dart' show readAction, readString;
import 'event_tree.dart';

/// What a page declares of events: `on` (14 §14.8), `onOrientationChange` and
/// `lockOrientation` (14 §14.4).
class PageEvents extends StatefulWidget {
  const PageEvents({
    super.key,
    required this.declared,
    required this.contextOf,
    required this.child,
  });

  /// The page's own properties.
  final Map<String, dynamic> declared;

  /// The context the page's handlers run in.
  final RenderContext Function(BuildContext context) contextOf;

  final Widget child;

  @override
  State<PageEvents> createState() => _PageEventsState();
}

class _PageEventsState extends State<PageEvents> {
  EventNode? _node;
  Orientation? _orientation;

  void _follow() {
    final before = _node;
    final context = widget.contextOf(this.context).withEventNode(null);
    final node = _node = EventNode.under(context, widget.declared);
    final events = context.actionHandler.events;
    if (before != null) events.unsubscribe(before);
    if (node.property('on') is Map) events.subscribe(node);
  }

  @override
  void didUpdateWidget(PageEvents old) {
    super.didUpdateWidget(old);
    _follow();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
    final now = MediaQuery.maybeOrientationOf(context);
    final before = _orientation;
    _orientation = now;
    final raw = _node!.property('onOrientationChange');
    if (before == null || now == before || raw == null) return;
    // After the frame that draws the new orientation: the action may write
    // state, and reads `runtime.orientation` as it is then.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final context = _node!.context;
      final action = readAction(raw, context);
      if (action == null) return;
      DispatchOrigin.run(DispatchOrigin.runtime,
          () => context.actionHandler.execute(action, context));
    });
  }

  @override
  void dispose() {
    final node = _node;
    if (node != null) {
      node.context.actionHandler.events.unsubscribe(node);
      node.context.renderer.releaseOrientation(this);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final node = _node!;
    // The page on screen says how it is held (14 §14.4.2).
    if (ModalRoute.isCurrentOf(context) ?? true) {
      node.context.renderer.lockOrientation(
          readString(node.property('lockOrientation'), node.context),
          page: this);
    }
    return PageEventScope(node: node, child: MovedArea(child: widget.child));
  }
}

/// Gives the content of a page the page's node.
class PageEventScope extends InheritedWidget {
  const PageEventScope({super.key, required this.node, required super.child});

  final EventNode node;

  static EventNode? nodeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PageEventScope>()?.node;

  @override
  bool updateShouldNotify(PageEventScope old) => false;
}

/// Keeps a widget with an `on` among the subscribers while it is mounted.
class EventSubscription extends StatefulWidget {
  const EventSubscription({super.key, required this.node, required this.child});

  final EventNode node;
  final Widget child;

  @override
  State<EventSubscription> createState() => _EventSubscriptionState();
}

class _EventSubscriptionState extends State<EventSubscription> {
  EventDispatcher get _events => widget.node.context.actionHandler.events;

  @override
  void initState() {
    super.initState();
    _events.subscribe(widget.node);
  }

  @override
  void didUpdateWidget(EventSubscription old) {
    super.didUpdateWidget(old);
    old.node.context.actionHandler.events.unsubscribe(old.node);
    _events.subscribe(widget.node);
  }

  @override
  void dispose() {
    _events.unsubscribe(widget.node);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
