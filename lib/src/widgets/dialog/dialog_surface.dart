import 'package:flutter/material.dart';

import '../../accessibility/accessibility_properties.dart';
import '../../renderer/render_context.dart';
import '../../utils/icon_resolver.dart';
import '../widget_factory.dart';

/// How a surface an action raised is left (MCP UI DSL 04 §4.6).
class DialogExit {
  DialogExit(this._pop);

  final void Function() _pop;

  /// The route the surface is shown on, once it is.
  ModalRoute<Object?>? route;

  /// Whether one of the controls the surface offers was chosen. `onClose` is
  /// for the ways out that are not.
  bool chosen = false;

  /// Leaves by a control, then runs what it stands for: the page rebuilds
  /// with the surface no longer on top of it.
  void choose(void Function()? then) {
    chosen = true;
    _pop();
    then?.call();
  }
}

/// Draws the surfaces of 02 §2.11 from their properties, for the `dialog`
/// action and for the same widgets laid out in a page.
///
/// With no [DialogExit] the surface sits in a page: a control runs its action
/// and there is nothing to close.
class DialogSurfaces extends WidgetFactory {
  const DialogSurfaces();

  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) =>
      custom(extractProperties(definition), context);

  // ---- alertDialog ---------------------------------------------------------

  Widget alert(
    Map<String, dynamic> p,
    RenderContext context, {
    DialogExit? exit,
  }) {
    final declared = listOf(p['actions'], context);
    // A dialog always has a way out that is drawn: with no actions of its
    // own, one control named by the host's word (12 §12.11).
    final actions = declared == null && exit != null
        ? [
            TextButton(
              onPressed: () => exit.choose(null),
              child: Text(context.word('action.ok')),
            ),
          ]
        : [
            for (final action in declared ?? const [])
              if (action is Map)
                _action(Map<String, dynamic>.from(action), context, exit),
          ];
    return _named(
      p,
      context,
      withFixedInsets(
        insetsOf(p['insetPadding'], context) ?? const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
        (inset) => AlertDialog(
        title: _textOrWidget(p['title'] ?? p['titleWidget'], context),
        content: _textOrWidget(
                p['content'] ?? p['text'] ?? p['contentWidget'], context) ??
            _childOf(p, context),
        actions: declared == null && exit == null ? null : actions,
        backgroundColor: _background(p, context),
        elevation: dimensionOf(p['elevation'], context),
        shadowColor: parseColor(context.resolve(p['shadowColor']), context),
        surfaceTintColor:
            parseColor(context.resolve(p['surfaceTintColor']), context),
        shape: shapeOf(p['shape'], context),
        alignment: alignmentOf(p['alignment'], context),
        insetPadding: inset,
        clipBehavior: clipOf(p['clipBehavior'], context),
        scrollable: boolOf(p['scrollable'], context) ?? false,
      ),
      ),
    );
  }

  Widget _action(
    Map<String, dynamic> action,
    RenderContext context,
    DialogExit? exit,
  ) {
    final handler =
        action['onTap'] ?? action['action'] ?? action['click'];
    void run() {
      if (handler == null || handler == 'close') return;
      final resolved = actionOf(handler, context);
      if (resolved != null) context.actionHandler.execute(resolved, context);
    }

    final primary = boolOf(action['primary'], context) ?? false;
    final emphasized = boolOf(action['isDefault'], context) ?? false;
    final destructive = boolOf(action['isDestructive'], context) ?? false;
    final color = destructive
        ? context.themeManager.colorOr('error', Colors.red)
        : null;
    final variant =
        readEnum(action['variant'], context) ?? (primary ? 'elevated' : 'text');
    final label = Text(
      exit == null
          ? context.word('action.ok', property: action['label'])
          : stringOf(action['label'], context) ?? '',
      style: emphasized ? const TextStyle(fontWeight: FontWeight.bold) : null,
    );
    void press() => exit == null ? run() : exit.choose(run);
    return switch (variant) {
      'filled' => FilledButton(
          onPressed: press,
          style: color == null
              ? null
              : FilledButton.styleFrom(backgroundColor: color),
          child: label),
      'elevated' => ElevatedButton(
          onPressed: press,
          style: color == null
              ? null
              : ElevatedButton.styleFrom(foregroundColor: color),
          child: label),
      'outlined' => OutlinedButton(
          onPressed: press,
          style: color == null
              ? null
              : OutlinedButton.styleFrom(foregroundColor: color),
          child: label),
      _ => TextButton(
          onPressed: press,
          style: color == null
              ? null
              : TextButton.styleFrom(foregroundColor: color),
          child: label),
    };
  }

  // ---- simpleDialog --------------------------------------------------------

  Widget simple(
    Map<String, dynamic> p,
    RenderContext context, {
    DialogExit? exit,
  }) {
    final onSelect = actionOf(p['onSelect'] ?? p['select'], context);
    final options = listOf(p['options'], context);
    final children = <Widget>[
      if (options != null)
        for (final option in options.whereType<Map>())
          _option(Map<String, dynamic>.from(option), onSelect, context, exit)
      else
        for (final child in listOf(p['children'], context) ?? const [])
          if (child is Map)
            context.renderer
                .renderWidget(Map<String, dynamic>.from(child), context),
    ];
    return _named(
      p,
      context,
      SimpleDialog(
        title: _textOrWidget(p['title'], context),
        backgroundColor: _background(p, context),
        elevation: dimensionOf(p['elevation'], context),
        shape: shapeOf(p['shape'], context),
        contentPadding: insetsOf(p['contentPadding'], context) ??
            const EdgeInsets.fromLTRB(0, 12, 0, 16),
        titlePadding: insetsOf(p['titlePadding'], context) ??
            const EdgeInsets.fromLTRB(24, 24, 24, 0),
        children: children,
      ),
    );
  }

  Widget _option(
    Map<String, dynamic> option,
    Map<String, dynamic>? onSelect,
    RenderContext context,
    DialogExit? exit,
  ) {
    final label = stringOf(option['label'], context) ?? '';
    final value = context.resolve<Object?>(option['value']);
    final icon = context.resolve<Object?>(option['icon']);
    void run() {
      if (onSelect == null) return;
      context.actionHandler.execute(
        // `selectedValue` is what documents read before `event.value`.
        {...onSelect, 'selectedValue': value},
        context.createChildContext(variables: {
          'event': {'value': value, 'label': label, 'type': 'select'},
        }),
      );
    }

    return SimpleDialogOption(
      onPressed: () => exit == null ? run() : exit.choose(run),
      child: icon == null
          ? Text(label)
          : Row(children: [
              Icon(resolveIconRef(icon)),
              const SizedBox(width: 16),
              Expanded(child: Text(label)),
            ]),
    );
  }

  // ---- customDialog --------------------------------------------------------

  Widget custom(Map<String, dynamic> p, RenderContext context) {
    final title = _textOrWidget(p['title'], context);
    final actions = listOf(p['actions'], context);
    final body = _childOf(p, context) ?? _textOrWidget(p['content'], context);
    final background = _background(p, context);
    final elevation = dimensionOf(p['elevation'], context);
    final shadowColor = parseColor(context.resolve(p['shadowColor']), context);
    final tint = parseColor(context.resolve(p['surfaceTintColor']), context);
    final inset = insetsOf(p['insetPadding'], context) ??
        const EdgeInsets.symmetric(horizontal: 40, vertical: 24);
    final clip = clipOf(p['clipBehavior'], context);
    final shape = shapeOf(p['shape'], context);
    final alignment = alignmentOf(p['alignment'], context);
    if (title != null || actions != null) {
      return _named(
        p,
        context,
        withFixedInsets(
          inset,
          (fixed) => AlertDialog(
          title: title,
          content: body,
          actions: [
            for (final action in actions ?? const [])
              if (action is Map)
                context.renderer
                    .renderWidget(Map<String, dynamic>.from(action), context),
          ],
          backgroundColor: background,
          elevation: elevation,
          shadowColor: shadowColor,
          surfaceTintColor: tint,
          insetPadding: fixed,
          clipBehavior: clip,
          shape: shape,
          alignment: alignment,
        ),
        ),
      );
    }
    return _named(
      p,
      context,
      withFixedInsets(
        inset,
        (fixed) => Dialog(
        backgroundColor: background,
        elevation: elevation,
        shadowColor: shadowColor,
        surfaceTintColor: tint,
        insetPadding: fixed,
        clipBehavior: clip,
        shape: shape,
        alignment: alignment,
        child: body,
      ),
      ),
    );
  }

  // ---- bottomSheet ---------------------------------------------------------

  /// What a sheet holds: the drag handle, where one is asked for, over its
  /// content.
  Widget sheetBody(Map<String, dynamic> p, RenderContext context) {
    final child = _childOf(p, context);
    if (boolOf(p['showDragHandle'], context) != true) {
      return _named(p, context, child ?? const SizedBox.shrink());
    }
    final size = context.resolve<Object?>(p['dragHandleSize']);
    return _named(
      p,
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: size is Map ? dimensionOf(size['width'], context) : 32,
            height: size is Map ? dimensionOf(size['height'], context) : 4,
            margin: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: parseColor(
                      context.resolve(p['dragHandleColor']), context) ??
                  context.themeManager
                      .colorOr('outlineVariant', Colors.grey.shade300),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          if (child != null) Flexible(child: child),
        ],
      ),
    );
  }

  // ---- snackBar ------------------------------------------------------------

  SnackBar bar(Map<String, dynamic> p, RenderContext context) {
    final rawAction = context.resolve<Object?>(p['action']);
    final action = rawAction is Map ? rawAction : null;
    final onVisible = actionOf(p['onVisible'], context);
    final width = dimensionOf(p['width'], context);
    // A bar has a width or a margin, and only a floating one has either.
    final margin = width == null ? insetsOf(p['margin'], context) : null;
    final behavior = switch (readEnum(p['behavior'], context)) {
      'floating' => SnackBarBehavior.floating,
      'fixed' => SnackBarBehavior.fixed,
      _ => width != null || margin != null ? SnackBarBehavior.floating : null,
    };
    final floats = behavior == SnackBarBehavior.floating;
    return SnackBar(
      content: _named(
        p,
        context,
        Text(
          stringOf(p['content'] ?? p['message'], context) ?? '',
          style: TextStyle(
              color: parseColor(context.resolve(p['textColor']), context)),
        ),
      ),
      backgroundColor: _background(p, context),
      elevation: dimensionOf(p['elevation'], context),
      margin: floats ? margin : null,
      width: floats ? width : null,
      padding: insetsOf(p['padding'], context),
      shape: shapeOf(p['shape'], context),
      behavior: behavior,
      duration: Duration(
          milliseconds: numberOf(p['duration'], context)?.round() ?? 4000),
      showCloseIcon: boolOf(p['showCloseIcon'], context) ?? false,
      closeIconColor:
          parseColor(context.resolve(p['closeIconColor']), context),
      dismissDirection:
          _directionOf(readEnum(p['dismissDirection'], context)),
      action: action == null
          ? null
          : SnackBarAction(
              // An action the document left unlabelled has no label (12
              // §12.11).
              label: stringOf(action['label'], context) ?? '',
              textColor:
                  parseColor(context.resolve(action['textColor']), context),
              backgroundColor: parseColor(
                  context.resolve(action['backgroundColor']), context),
              onPressed: () {
                final tap = actionOf(
                    action['onTap'] ?? action['onPressed'] ?? action['click'],
                    context);
                if (tap != null) context.actionHandler.execute(tap, context);
              },
            ),
      onVisible: onVisible == null
          ? null
          : () => context.actionHandler.execute(onVisible, context),
    );
  }

  /// Shows [p] as a bar and runs `onClose` once it has gone.
  void showBar(ScaffoldMessengerState messenger, Map<String, dynamic> p,
      RenderContext context) {
    final onClose = actionOf(p['onClose'], context);
    final shown = messenger.showSnackBar(bar(p, context));
    if (onClose == null) return;
    shown.closed.then(
        (_) => context.actionHandler.execute(onClose, context));
  }

  static DismissDirection _directionOf(String? name) => switch (name) {
        'vertical' => DismissDirection.vertical,
        'horizontal' => DismissDirection.horizontal,
        'endToStart' => DismissDirection.endToStart,
        'startToEnd' => DismissDirection.startToEnd,
        'up' => DismissDirection.up,
        'none' => DismissDirection.none,
        _ => DismissDirection.down,
      };

  // ---- shared --------------------------------------------------------------

  Color? _background(Map<String, dynamic> p, RenderContext context) =>
      parseColor(context.resolve(p['color'] ?? p['backgroundColor']), context);

  Widget? _textOrWidget(Object? raw, RenderContext context) {
    final value = raw is Map ? raw : context.resolve<Object?>(raw);
    if (value == null) return null;
    if (value is Map) {
      return context.renderer
          .renderWidget(Map<String, dynamic>.from(value), context);
    }
    return Text(value.toString());
  }

  /// `child`, a widget written as `content`, or `children`.
  Widget? _childOf(Map<String, dynamic> p, RenderContext context) {
    final child = p['child'] ?? p['content'];
    if (child is Map) {
      return context.renderer
          .renderWidget(Map<String, dynamic>.from(child), context);
    }
    final children = [
      for (final each in listOf(p['children'], context) ?? const [])
        if (each is Map)
          context.renderer
              .renderWidget(Map<String, dynamic>.from(each), context),
    ];
    return switch (children.length) {
      0 => null,
      1 => children.first,
      _ => Column(mainAxisSize: MainAxisSize.min, children: children),
    };
  }

  /// Whether a dialog or a sheet of these properties has anything to show.
  static bool hasContent(Map<String, dynamic> p) =>
      p['child'] is Map || p['content'] != null || p['children'] is List;

  /// The surface with what it declares to assistive technology. In a page
  /// the renderer adds it.
  Widget _named(
          Map<String, dynamic> p, RenderContext context, Widget surface) =>
      p[raised] == true
          ? AccessibilityProperties.of(p, context).apply(surface)
          : surface;

  /// Marks the properties of a surface the `dialog` action raises.
  static const String raised = '~raised';

  static Clip clipOf(Object? raw, RenderContext context) =>
      switch (readEnum(raw, context)) {
        'hardEdge' => Clip.hardEdge,
        'antiAlias' => Clip.antiAlias,
        'antiAliasWithSaveLayer' => Clip.antiAliasWithSaveLayer,
        _ => Clip.none,
      };

  /// A `shape` descriptor. `radius` is one number for every corner, or an
  /// object naming corners and sides (`{top: 16}`).
  static ShapeBorder? shapeOf(
    Object? raw,
    RenderContext context, {
    double radius = 8,
    bool topOnly = false,
  }) {
    final shape = context.resolve<Object?>(raw);
    if (shape is! Map) return null;
    switch (readEnum(shape['type'], context)) {
      case 'circle':
        return const CircleBorder();
      case 'stadium':
        return const StadiumBorder();
      case 'rounded':
        final declared = context.resolve<Object?>(shape['radius']);
        if (declared is Map && declared['value'] is! num) {
          double corner(List<String> names) {
            for (final name in [...names, 'all']) {
              final value = readDimension(declared[name], context);
              if (value != null) return value;
            }
            return 0;
          }

          return RoundedRectangleBorder(
            borderRadius: BorderRadiusDirectional.only(
              topStart:
                  Radius.circular(corner(['topStart', 'topLeft', 'top'])),
              topEnd: Radius.circular(corner(['topEnd', 'topRight', 'top'])),
              bottomStart: Radius.circular(
                  corner(['bottomStart', 'bottomLeft', 'bottom'])),
              bottomEnd: Radius.circular(
                  corner(['bottomEnd', 'bottomRight', 'bottom'])),
            ),
          );
        }
        final all =
            Radius.circular(readDimension(shape['radius'], context) ?? radius);
        return RoundedRectangleBorder(
          borderRadius: topOnly
              ? BorderRadius.vertical(top: all)
              : BorderRadius.all(all),
        );
      default:
        return null;
    }
  }
}
