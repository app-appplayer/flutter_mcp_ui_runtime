import 'dart:async';

import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';

/// `carousel` (02 §2.7.5) — slides that may peek in, wrap round and advance
/// by themselves.
class CarouselWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    final slides = _slides(properties, context);
    if (slides.isEmpty) return const SizedBox.shrink();

    final autoPlay = context.resolve<Object?>(properties['autoPlay']);
    final onPageChanged = actionOf(properties['onPageChanged'], context);
    return applyCommonWrappers(
      _Carousel(
        slides: slides,
        vertical:
            readEnum(properties['scrollDirection'], context) == 'vertical',
        fraction: (numberOf(properties['viewportFraction'], context) ?? 1)
            .clamp(0.05, 1.0),
        initialIndex: intOf(properties['initialIndex'], context) ?? 0,
        loop: boolOf(properties['loop'], context) ?? false,
        interval: switch (autoPlay) {
          true => const Duration(seconds: 4),
          final num millis when millis > 0 =>
            Duration(milliseconds: millis.round()),
          _ => null,
        },
        transition: readEnum(properties['transition'], context) ?? 'slide',
        indicator:
            readEnum(properties['indicatorPosition'], context) ?? 'bottom',
        onPageChanged: onPageChanged == null
            ? null
            : (page) => context.actionHandler.execute(
                  onPageChanged,
                  context.createChildContext(variables: {
                    'event': {'page': page},
                  }),
                ),
      ),
      properties,
      context,
    );
  }

  List<Widget> _slides(Map<String, dynamic> properties, RenderContext context) {
    final children = properties['children'];
    if (children is List) {
      return [
        for (final child in children.whereType<Map>())
          context.buildWidget(Map<String, dynamic>.from(child)),
      ];
    }
    final items = listOf(properties['items'], context);
    final template = properties['itemTemplate'];
    if (items == null || template is! Map) return const [];
    return [
      for (final (index, item) in items.indexed)
        context.createChildContext(variables: {
          'item': item,
          'index': index,
        }).buildWidget(Map<String, dynamic>.from(template)),
    ];
  }
}

class _Carousel extends StatefulWidget {
  const _Carousel({
    required this.slides,
    required this.vertical,
    required this.fraction,
    required this.initialIndex,
    required this.loop,
    required this.interval,
    required this.transition,
    required this.indicator,
    this.onPageChanged,
  });

  final List<Widget> slides;
  final bool vertical;
  final double fraction;
  final int initialIndex;
  final bool loop;

  /// How long a slide stays; null stays for good.
  final Duration? interval;
  final String transition;
  final String indicator;
  final ValueChanged<int>? onPageChanged;

  @override
  State<_Carousel> createState() => _CarouselState();
}

class _CarouselState extends State<_Carousel> {
  /// Rounds there are before the first slide of a looping carousel, so it
  /// goes back past it as well.
  static const int _rounds = 1000;

  late PageController _pages = _controllerAt(widget.initialIndex);
  late int _shown = _indexOf(_pages.initialPage);
  Timer? _advance;

  int get _count => widget.slides.length;

  PageController _controllerAt(int index) {
    final page = index.clamp(0, _count - 1);
    return PageController(
      viewportFraction: widget.fraction,
      initialPage: widget.loop ? _rounds * _count + page : page,
    );
  }

  int _indexOf(int page) => page % _count;

  @override
  void initState() {
    super.initState();
    _wait();
  }

  @override
  void didUpdateWidget(_Carousel old) {
    super.didUpdateWidget(old);
    if (old.fraction != widget.fraction ||
        old.loop != widget.loop ||
        (widget.loop && old.slides.length != _count)) {
      final before = _pages;
      _shown = _shown.clamp(0, _count - 1);
      _pages = _controllerAt(_shown);
      WidgetsBinding.instance.addPostFrameCallback((_) => before.dispose());
    }
    if (old.interval != widget.interval || old.slides.length != _count) {
      _wait();
    }
  }

  @override
  void dispose() {
    _advance?.cancel();
    _pages.dispose();
    super.dispose();
  }

  void _wait() {
    _advance?.cancel();
    final interval = widget.interval;
    if (interval == null || _count < 2) return;
    _advance = Timer(interval, () {
      if (!mounted || !_pages.hasClients) return;
      final page = _pages.page!.round();
      if (!widget.loop && page >= _count - 1) return;
      // Out of sight nothing moves; it looks again after the next stay.
      if (!TickerMode.valuesOf(context).enabled) return _wait();
      _pages.nextPage(
        duration: const Duration(milliseconds: 400),
        curve: Easing.standard,
      );
    });
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) _advance?.cancel();
    if (notification is ScrollEndNotification) {
      final index = _indexOf(_pages.page!.round());
      if (index != _shown) {
        setState(() => _shown = index);
        widget.onPageChanged?.call(index);
      }
      _wait();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final view = NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: PageView.builder(
        key: ObjectKey(_pages),
        controller: _pages,
        scrollDirection: widget.vertical ? Axis.vertical : Axis.horizontal,
        itemCount: widget.loop ? null : _count,
        itemBuilder: (_, page) {
          final slide = widget.slides[_indexOf(page)];
          if (widget.transition == 'slide') return slide;
          return AnimatedBuilder(
            animation: _pages,
            child: slide,
            builder: (_, child) => _moved(page, child!),
          );
        },
      ),
    );
    if (widget.indicator == 'none' || _count < 2) return view;
    return Stack(
      children: [
        Positioned.fill(child: view),
        Positioned(
          left: 8,
          right: 8,
          top: widget.indicator == 'top' ? 8 : null,
          bottom: widget.indicator == 'top' ? null : 8,
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < _count; i++) _dot(context, i == _shown),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _dot(BuildContext context, bool active) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: 8,
      height: 8,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: active ? colors.primary : colors.surface.withValues(alpha: 0.7),
        // Seen over a picture of either colour.
        border: Border.all(color: colors.outline, width: 0.5),
      ),
    );
  }

  /// [slide] at [page], by how far the view is from it.
  Widget _moved(int page, Widget slide) {
    final position = _pages.hasClients && _pages.position.hasContentDimensions
        ? _pages.position
        : null;
    final at = position == null
        ? _pages.initialPage.toDouble()
        : _pages.page ?? _pages.initialPage.toDouble();
    final away = page - at;
    final near = away.abs().clamp(0.0, 1.0);
    final extent = (position?.viewportDimension ?? 0) * widget.fraction;
    Offset along(double amount) =>
        widget.vertical ? Offset(0, amount) : Offset(amount, 0);
    switch (widget.transition) {
      case 'fade':
        // Every slide in the same place, the one in view opaque.
        return IgnorePointer(
          ignoring: near > 0.5,
          child: Transform.translate(
            offset: along(-away * extent),
            child: Opacity(opacity: 1 - near, child: slide),
          ),
        );
      case 'coverflow':
        final turn = away.clamp(-1.0, 1.0) * 0.8;
        final matrix = Matrix4.identity()..setEntry(3, 2, 0.001);
        widget.vertical ? matrix.rotateX(-turn) : matrix.rotateY(turn);
        return Transform(
          alignment: Alignment.center,
          transform: matrix,
          child: Transform.scale(scale: 1 - 0.15 * near, child: slide),
        );
      case 'depth':
        // The one being left sinks where it is; the next slides over it.
        if (away >= 0) return slide;
        return Transform.translate(
          offset: along(-away * extent),
          child: Opacity(
            opacity: 1 - near,
            child: Transform.scale(scale: 1 - 0.25 * near, child: slide),
          ),
        );
      default:
        return slide;
    }
  }
}
