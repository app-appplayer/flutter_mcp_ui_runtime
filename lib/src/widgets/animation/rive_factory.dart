import 'package:flutter/material.dart';

import '../../capabilities/runtime_capabilities.dart';
import '../../channels/channel_wiring.dart' show resolveBindings;
import '../../renderer/render_context.dart';
import '../capability_absent.dart';
import '../widget_factory.dart';

/// `rive` (02 §2.12.11). The host plays the file; the runtime tells it what
/// the document declares, with `inputs` at their values of the moment.
class RiveWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    final width = dimensionOf(properties['width'], context);
    final height = dimensionOf(properties['height'], context);
    final surface = context.capabilities.riveBuilder;
    if (surface == null) {
      return CapabilityAbsent(
        capability: RuntimeCapability.rive,
        onError: actionOf(properties['onError'], context),
        renderContext: context,
        width: width,
        height: height,
      );
    }
    final declared = {
      ...properties,
      for (final name in const [
        'src', 'artboard', 'animation', 'stateMachine', 'inputs', 'fit',
        'alignment', //
      ])
        if (properties[name] != null)
          name: resolveBindings(properties[name], context),
    };
    return applyCommonWrappers(
      SizedBox(
        width: width,
        height: height,
        child: Builder(
          builder: (ctx) =>
              surface(ctx, declared, surfaceEventsFor(properties, context),
                  surfaceAssetsFor(context)) ??
              const SizedBox.shrink(),
        ),
      ),
      properties,
      context,
    );
  }
}
