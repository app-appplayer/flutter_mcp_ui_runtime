import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'dialog_surface.dart';

/// Factory for BottomSheet widgets
class BottomSheetWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    final backgroundColor = parseColor(
        context.resolve(properties['color'] ?? properties['backgroundColor']),
        context);
    final elevation = dimensionOf(properties['elevation'], context);
    final shape = DialogSurfaces.shapeOf(properties['shape'], context,
        radius: 16, topOnly: true);
    final enableDrag = boolOf(properties['enableDrag'], context) ?? true;
    final shadowColor =
        parseColor(context.resolve(properties['shadowColor']), context);
    final onClosing = actionOf(properties['onClosing'], context);

    // In a page there is no route to raise the sheet on; it is a surface in
    // the layout.
    Widget bottomSheet = Container(
      clipBehavior: DialogSurfaces.clipOf(properties['clipBehavior'], context),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius:
            shape is RoundedRectangleBorder ? shape.borderRadius : null,
        boxShadow: elevation != null
            ? [
                BoxShadow(
                  color: shadowColor ?? Colors.black26,
                  blurRadius: elevation,
                  offset: Offset(0, -elevation / 2),
                ),
              ]
            : null,
      ),
      constraints:
          const DialogSurfaces().constraintsOf(properties['constraints'], context),
      child: const DialogSurfaces().sheetBody(properties, context),
    );

    // Apply drag behavior if enabled
    if (enableDrag) {
      bottomSheet = GestureDetector(
        onVerticalDragUpdate: (details) {
          // Handle drag if needed
          if (details.delta.dy > 10 && onClosing != null) {
            // User is dragging down, trigger onClosing
            context.actionHandler.execute(onClosing, context);
          }
        },
        child: bottomSheet,
      );
    }

    // If onClosing is specified but drag is disabled, wrap with NotificationListener
    if (onClosing != null && !enableDrag) {
      bottomSheet = NotificationListener<DraggableScrollableNotification>(
        onNotification: (notification) {
          if (notification.extent <= notification.minExtent) {
            context.actionHandler.execute(onClosing, context);
          }
          return false;
        },
        child: bottomSheet,
      );
    }

    return bottomSheet;
  }
}
