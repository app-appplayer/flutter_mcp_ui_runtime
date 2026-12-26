import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'dialog_surface.dart';

/// `customDialog` laid out in a page (02 §2.11.3).
///
/// `type` names the widget, so a document that asks this one for an alert or
/// a list of options does it with `dialogType`.
class DialogWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    const surfaces = DialogSurfaces();
    return switch (readEnum(properties['dialogType'], context)) {
      'alert' => surfaces.alert(properties, context),
      'simple' => surfaces.simple(properties, context),
      _ => surfaces.custom(properties, context),
    };
  }
}
