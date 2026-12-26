import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';

/// Factory for Stack widgets
class StackWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Stack is a multi-child widget, so children should be at root level
    final childrenProp = definition['children'];

    // Resolve children if it's a binding expression
    final resolvedChildren = context.resolve(childrenProp);

    List<Widget> children = [];
    if (resolvedChildren is List<dynamic>) {
      children = resolvedChildren
          .map((child) => context.buildWidget(child as Map<String, dynamic>))
          .toList();
    }

    // Build stack
    Widget stack = Stack(
      alignment: alignmentOf(properties['alignment'], context) ?? AlignmentDirectional.topStart,
      textDirection: _parseTextDirection(properties['textDirection']),
      fit: _parseStackFit(readEnum(properties['fit'], context)),
      clipBehavior: _parseClipBehavior(properties['clipBehavior']),
      children: children,
    );

    return applyCommonWrappers(stack, properties, context);
  }

  TextDirection? _parseTextDirection(String? value) {
    switch (value) {
      case 'ltr':
        return TextDirection.ltr;
      case 'rtl':
        return TextDirection.rtl;
      default:
        return null;
    }
  }

  StackFit _parseStackFit(String? value) {
    switch (value) {
      case 'loose':
        return StackFit.loose;
      case 'expand':
        return StackFit.expand;
      case 'passthrough':
        return StackFit.passthrough;
      default:
        return StackFit.loose;
    }
  }

  Clip _parseClipBehavior(String? value) {
    switch (value) {
      case 'antiAlias':
        return Clip.antiAlias;
      case 'antiAliasWithSaveLayer':
        return Clip.antiAliasWithSaveLayer;
      case 'hardEdge':
        return Clip.hardEdge;
      case 'none':
        return Clip.none;
      default:
        return Clip.hardEdge;
    }
  }
}
