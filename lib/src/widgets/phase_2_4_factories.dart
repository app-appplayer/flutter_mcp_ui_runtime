// `imageFilter` and `staggeredGrid`.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../renderer/render_context.dart';
import 'widget_factory.dart';

/// `imageFilter` (since v1.3).
class ImageFilterWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    final filter =
        context.resolve(properties['filter']) as String? ?? 'grayscale';
    final intensity =
        (context.resolve(properties['intensity']) as num?)?.toDouble() ?? 1.0;
    final childDef = properties['child'] as Map<String, dynamic>?;
    final child =
        childDef != null ? context.buildWidget(childDef) : const SizedBox();

    switch (filter) {
      case 'sepia':
        return ColorFiltered(
          colorFilter: ColorFilter.matrix(_sepiaMatrix(intensity)),
          child: child,
        );
      case 'grayscale':
        return ColorFiltered(
          colorFilter: ColorFilter.matrix(_grayscaleMatrix(intensity)),
          child: child,
        );
      case 'invert':
        return ColorFiltered(
          colorFilter: ColorFilter.matrix(_invertMatrix(intensity)),
          child: child,
        );
      case 'saturation':
        return ColorFiltered(
          colorFilter: ColorFilter.matrix(_saturationMatrix(intensity)),
          child: child,
        );
      case 'brightness':
        return ColorFiltered(
          colorFilter: ColorFilter.matrix(_brightnessMatrix(intensity)),
          child: child,
        );
      case 'contrast':
        return ColorFiltered(
          colorFilter: ColorFilter.matrix(_contrastMatrix(intensity)),
          child: child,
        );
      case 'blur':
        return ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: intensity, sigmaY: intensity),
          child: child,
        );
    }
    return child;
  }

  List<double> _sepiaMatrix(double k) {
    // Linear blend between identity and sepia at strength `k`.
    final sepia = <double>[
      0.393, 0.769, 0.189, 0, 0,
      0.349, 0.686, 0.168, 0, 0,
      0.272, 0.534, 0.131, 0, 0,
      0,     0,     0,     1, 0,
    ];
    return _blendIdentity(sepia, k);
  }

  List<double> _grayscaleMatrix(double k) {
    final gray = <double>[
      0.2126, 0.7152, 0.0722, 0, 0,
      0.2126, 0.7152, 0.0722, 0, 0,
      0.2126, 0.7152, 0.0722, 0, 0,
      0,      0,      0,      1, 0,
    ];
    return _blendIdentity(gray, k);
  }

  List<double> _invertMatrix(double k) {
    final inv = <double>[
      -1, 0,  0,  0, 255,
      0,  -1, 0,  0, 255,
      0,  0,  -1, 0, 255,
      0,  0,  0,  1, 0,
    ];
    return _blendIdentity(inv, k);
  }

  List<double> _saturationMatrix(double s) {
    // Standard luminance-preserving saturation matrix (s=1 identity).
    const r = 0.2126;
    const g = 0.7152;
    const b = 0.0722;
    final inv = 1 - s;
    return [
      r * inv + s, g * inv,     b * inv,     0, 0,
      r * inv,     g * inv + s, b * inv,     0, 0,
      r * inv,     g * inv,     b * inv + s, 0, 0,
      0,           0,           0,           1, 0,
    ];
  }

  List<double> _brightnessMatrix(double k) {
    return [
      k, 0, 0, 0, 0,
      0, k, 0, 0, 0,
      0, 0, k, 0, 0,
      0, 0, 0, 1, 0,
    ];
  }

  List<double> _contrastMatrix(double k) {
    final t = (1 - k) * 128;
    return [
      k, 0, 0, 0, t,
      0, k, 0, 0, t,
      0, 0, k, 0, t,
      0, 0, 0, 1, 0,
    ];
  }

  List<double> _blendIdentity(List<double> m, double k) {
    final identity = <double>[
      1, 0, 0, 0, 0,
      0, 1, 0, 0, 0,
      0, 0, 1, 0, 0,
      0, 0, 0, 1, 0,
    ];
    final out = <double>[];
    for (var i = 0; i < 20; i++) {
      out.add(identity[i] * (1 - k) + m[i] * k);
    }
    return out;
  }
}

/// `staggeredGrid` (since v1.3) — Pinterest-style masonry.
/// First-cut implementation distributes items into `columns` columns
/// by appending each next item to the shortest column. Final paint
/// is a `CustomMultiChildLayout`-style approximation using nested
/// `Column` per slot — good enough for shelves; a tighter pack
/// (full incremental-height aware) ships in a later runtime cycle.
class StaggeredGridWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    // `columns` is `number | object`. The object form is the per-form-factor
    // override map (`{ default: 2, medium: 3, large: 4 }`, §14.2). Responsive
    // resolution is opt-in per `RenderContext.pickResponsive`, so it has to be
    // asked for here.
    final rawColumns = context.resolve(properties['columns']);
    final resolvedColumns =
        rawColumns is Map ? context.pickResponsive(rawColumns) : rawColumns;
    final columns = (resolvedColumns as num?)?.toInt() ?? 2;
    final mainAxisSpacing =
        (context.resolve(properties['mainAxisSpacing']) as num?)?.toDouble() ??
            0.0;
    final crossAxisSpacing =
        (context.resolve(properties['crossAxisSpacing']) as num?)?.toDouble() ??
            0.0;
    final padding =
        parseInsets(context.resolve(properties['padding']));
    // The round-robin distribution is symmetric, so honoring
    // `scrollDirection` is a transpose: N columns scrolled vertically, or N
    // rows scrolled horizontally. Reading the property and ignoring it left
    // `scrollDirection: "horizontal"` looking like it had taken.
    final horizontal =
        context.resolve<String?>(properties['scrollDirection']) == 'horizontal';

    final children = _buildChildren(properties, context);
    if (children.isEmpty) return const SizedBox.shrink();

    // Distribute children round-robin into N columns. (Naive packing —
    // a heightless approximation suitable for first delivery.)
    final perColumn = List.generate(columns, (_) => <Widget>[]);
    for (var i = 0; i < children.length; i++) {
      perColumn[i % columns].add(children[i]);
    }

    final slots = List.generate(columns, (col) {
      final slotChildren = <Widget>[];
      for (var j = 0; j < perColumn[col].length; j++) {
        if (j > 0) {
          slotChildren.add(horizontal
              ? SizedBox(width: mainAxisSpacing)
              : SizedBox(height: mainAxisSpacing));
        }
        slotChildren.add(perColumn[col][j]);
      }
      final leading = col == 0 ? 0.0 : crossAxisSpacing / 2;
      final trailing = col == columns - 1 ? 0.0 : crossAxisSpacing / 2;
      return Expanded(
        child: Padding(
          padding: horizontal
              ? EdgeInsets.only(top: leading, bottom: trailing)
              : EdgeInsetsDirectional.only(start: leading, end: trailing),
          child: horizontal
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: slotChildren,
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: slotChildren,
                ),
        ),
      );
    });

    return SingleChildScrollView(
      scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
      padding: padding,
      child: horizontal
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: slots,
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: slots,
      ),
    );
  }

  List<Widget> _buildChildren(
      Map<String, dynamic> properties, RenderContext context) {
    final staticChildren = properties['children'] as List?;
    if (staticChildren != null) {
      return staticChildren
          .map((c) => context.buildWidget(c as Map<String, dynamic>))
          .toList();
    }
    final items = context.resolve<dynamic>(properties['items']);
    final template = properties['itemTemplate'] as Map<String, dynamic>?;
    if (items is List && template != null) {
      return items.asMap().entries.map((e) {
        final scoped = context.createChildContext(variables: {'item': e.value, 'index': e.key});
        return scoped.buildWidget(template);
      }).toList();
    }
    return const [];
  }
}
