import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'dialog_surface.dart';

/// `alertDialog` laid out in a page (02 §2.11.1).
class AlertDialogWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) =>
      const DialogSurfaces().alert(extractProperties(definition), context);
}
