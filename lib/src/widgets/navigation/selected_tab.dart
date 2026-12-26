import 'package:flutter/material.dart';

/// Holds the [TabController] of a `tabBar` or `tabBarView`: it follows the
/// declared index, which is bound to state another widget writes.
class SelectedTab extends StatefulWidget {
  const SelectedTab({
    super.key,
    required this.length,
    required this.index,
    required this.builder,
  });

  final int length;
  final int index;
  final Widget Function(BuildContext context, TabController controller)
      builder;

  @override
  State<SelectedTab> createState() => _SelectedTabState();
}

class _SelectedTabState extends State<SelectedTab>
    with TickerProviderStateMixin {
  late TabController _controller = _create();

  int get _declared =>
      widget.length == 0 ? 0 : widget.index.clamp(0, widget.length - 1);

  TabController _create() => TabController(
      length: widget.length, initialIndex: _declared, vsync: this);

  @override
  void didUpdateWidget(SelectedTab old) {
    super.didUpdateWidget(old);
    if (old.length != widget.length) {
      final before = _controller;
      _controller = _create();
      // The bar below still listens to it until it is rebuilt.
      WidgetsBinding.instance.addPostFrameCallback((_) => before.dispose());
    } else if (old.index != widget.index && _controller.index != _declared) {
      _controller.animateTo(_declared);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}
