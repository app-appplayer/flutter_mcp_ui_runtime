import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';

/// Draws one of two subtrees by whether there is a network (15 §15.8).
class OfflineWrapperWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    final offline = context.isOffline;
    final mode = stringOf(properties['mode'], context);
    final left = mode == (offline ? 'onlineOnly' : 'offlineOnly');
    final shown = properties[offline ? 'offline' : 'online'];
    return applyCommonWrappers(
      left || shown is! Map<String, dynamic>
          ? const SizedBox.shrink()
          : context.renderer.renderWidget(shown, context),
      properties,
      context,
    );
  }
}
