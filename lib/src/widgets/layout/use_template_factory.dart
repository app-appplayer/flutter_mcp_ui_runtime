import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' show PropertyKeys;
import '../../models/ui_definition.dart' show LifecycleDefinition;
import '../capability_absent.dart';
import '../lifecycle_host.dart';
import '../widget_factory.dart';
import '../../renderer/render_context.dart';
import '../../templates/template_registry.dart';

/// Factory for `use` widget type that resolves template instances (TM-01)
///
/// Usage in DSL:
/// ```json
/// {
///   "type": "use",
///   "template": "myTemplate",
///   "params": { "title": "Hello" },
///   "slots": { "content": { "type": "text", "content": "World" } }
/// }
/// ```
class UseTemplateFactory extends WidgetFactory {
  final TemplateRegistry templateRegistry;

  UseTemplateFactory({required this.templateRegistry});

  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final resolved = templateRegistry.resolve(definition);

    if (resolved == null) {
      // A `use` that names no resolvable template draws nothing; the host's
      // failure part is told which one (spec 12 §12.11).
      final templateName = definition[PropertyKeys.template] ?? 'unknown';
      return Undrawn(
        message: 'Template not found: $templateName',
        action: 'use',
        renderContext: context,
        width: 0,
        height: 0,
      );
    }

    // A template definition's own `onMount` / `onUnmount` fire once
    // PER INSTANCE, after `stateDefaults` initialization. Conformance makes running
    // `onUnmount` a MUST. Nothing ran them before — a template could declare
    // both and be rendered with neither.
    //
    // The hooks live on the template definition, so they are read from the
    // resolved template, not from the `use` invocation.
    final hooks = LifecycleDefinition.fromDefinition(resolved);
    final rendered = context.renderer.renderWidget(resolved, context);
    if (hooks.isEmpty) return rendered;
    return LifecycleHost(
      hooks: hooks,
      context: context,
      label: 'template ${definition[PropertyKeys.template] ?? ''}',
      child: rendered,
    );
  }
}
