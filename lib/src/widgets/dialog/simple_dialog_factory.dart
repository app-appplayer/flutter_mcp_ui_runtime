import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'dialog_surface.dart';

/// `simpleDialog` laid out in a page (02 §2.11.2).
class SimpleDialogWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) =>
      const DialogSurfaces().simple(extractProperties(definition), context);
}
