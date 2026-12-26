import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../widget_factory.dart';
import '../../renderer/render_context.dart';
import 'selected_tab.dart';

/// Factory for tab bar view widget
class TabBarViewWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    final children = definition['children'] as List<dynamic>? ?? [];

    return SelectedTab(
      length: children.length,
      index: intOf(properties['selectedIndex'], context) ?? 0,
      builder: (_, controller) => TabBarView(
        controller: controller,
        physics: readScrollPhysics(properties['physics'], context),
        dragStartBehavior:
            _resolveDragStartBehavior(properties['dragStartBehavior']),
        children: children
            .map((child) => context.buildWidget(child as Map<String, dynamic>))
            .toList(),
      ),
    );
  }

  DragStartBehavior _resolveDragStartBehavior(String? behavior) {
    switch (behavior) {
      case 'down':
        return DragStartBehavior.down;
      case 'start':
        return DragStartBehavior.start;
      default:
        return DragStartBehavior.start;
    }
  }
}
