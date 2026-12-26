import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'dialog_surface.dart';

/// `snackBar` laid out in a page (02 §2.11.4): the bar rises when the widget
/// comes on screen.
class SnackBarWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) =>
      _BarRaiser(properties: extractProperties(definition), context: context);
}

class _BarRaiser extends StatefulWidget {
  const _BarRaiser({required this.properties, required this.context});

  final Map<String, dynamic> properties;
  final RenderContext context;

  @override
  State<_BarRaiser> createState() => _BarRaiserState();
}

class _BarRaiserState extends State<_BarRaiser> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      const DialogSurfaces().showBar(
          ScaffoldMessenger.of(context), widget.properties, widget.context);
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
