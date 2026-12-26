import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import '../../accessibility/live_regions.dart';

/// Factory for creating accessible wrapper widgets
class AccessibleWrapperFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Get child widget
    final childDef = properties['child'] as Map<String, dynamic>?;
    if (childDef == null) {
      return const SizedBox.shrink();
    }

    Widget child = context.renderer.renderWidget(childDef, context);

    // Traversal goes through one group before it leaves it.
    if (stringOf(properties['focusGroup'], context) != null) {
      child = FocusTraversalGroup(
          policy: OrderedTraversalPolicy(), child: child);
    }

    // Apply live region if specified
    final liveRegion = stringOf(properties['liveRegion'], context);
    final announceOnChange = boolOf(properties['announceOnChange'], context) ?? false;

    if (liveRegion != null) {
      final liveRegionType = _parseLiveRegionType(liveRegion);

      if (announceOnChange) {
        // Monitor for changes and announce
        final watchPath = stringOf(properties['watchPath'], context);
        if (watchPath != null) {
          // Create a stateful widget that watches for changes
          child = _LiveRegionWatcher(
            path: watchPath,
            liveRegionType: liveRegionType,
            context: context,
            child: child,
          );
        }
      }

      // Wrap with semantics for live region
      child = Semantics(
        liveRegion: true,
        child: child,
      );
    }

    final message = stringOf(properties['navigationMessage'], context);
    if (message != null &&
        (boolOf(properties['announceNavigation'], context) ?? false)) {
      child = _ArrivalAnnouncer(message: message, child: child);
    }

    // The wrapper's own focus names are those of `accessibility` (13 §13.4),
    // which wins where both are written.
    final declared = context.resolve<Object?>(properties['accessibility']);
    final focus = {
      if (properties['focusOrder'] != null)
        'focusOrder': properties['focusOrder'],
      if (boolOf(properties['autoFocus'], context) ?? false)
        'initialFocus': true,
      if (declared is Map) ...declared,
    };
    return applyCommonWrappers(
      child,
      {...properties, if (focus.isNotEmpty) 'accessibility': focus},
      context,
    );
  }

  LiveRegionType _parseLiveRegionType(String type) {
    switch (type) {
      case 'assertive':
        return LiveRegionType.assertive;
      case 'status':
        return LiveRegionType.status;
      case 'alert':
        return LiveRegionType.alert;
      default:
        return LiveRegionType.polite;
    }
  }
}

/// Announces [message] when its subtree comes on screen, and again when the
/// message changes while it is there.
class _ArrivalAnnouncer extends StatefulWidget {
  const _ArrivalAnnouncer({required this.message, required this.child});

  final String message;
  final Widget child;

  @override
  State<_ArrivalAnnouncer> createState() => _ArrivalAnnouncerState();
}

class _ArrivalAnnouncerState extends State<_ArrivalAnnouncer> {
  @override
  void initState() {
    super.initState();
    _announce();
  }

  @override
  void didUpdateWidget(_ArrivalAnnouncer old) {
    super.didUpdateWidget(old);
    if (old.message != widget.message) _announce();
  }

  void _announce() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final region = 'arrival-${identityHashCode(this)}';
        LiveRegionManager.instance
          ..createRegion(region, LiveRegionType.polite)
          ..announce(region, widget.message)
          ..removeRegion(region);
      });

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Stateful widget that watches for changes and announces them
class _LiveRegionWatcher extends StatefulWidget {
  final String path;
  final LiveRegionType liveRegionType;
  final RenderContext context;
  final Widget child;

  const _LiveRegionWatcher({
    required this.path,
    required this.liveRegionType,
    required this.context,
    required this.child,
  });

  @override
  State<_LiveRegionWatcher> createState() => _LiveRegionWatcherState();
}

class _LiveRegionWatcherState extends State<_LiveRegionWatcher> {
  dynamic _lastValue;

  @override
  void initState() {
    super.initState();
    _lastValue = widget.context.getValue(widget.path);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _checkForChanges();
  }

  void _checkForChanges() {
    final currentValue = widget.context.getValue(widget.path);
    if (currentValue != _lastValue && currentValue != null) {
      // Create a region if it doesn't exist
      final regionId = 'watch_${widget.path}';
      LiveRegionManager.instance.createRegion(regionId, widget.liveRegionType);
      LiveRegionManager.instance.announce(regionId, currentValue.toString());
      _lastValue = currentValue;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Check for changes on each build
    _checkForChanges();
    return widget.child;
  }
}
