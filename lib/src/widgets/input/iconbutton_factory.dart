import 'package:flutter/material.dart';
import '../widget_factory.dart';
import '../../renderer/render_context.dart';
import '../../utils/icon_resolver.dart';

/// Factory for icon button widget
class IconButtonWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);
    // Resolve icon through the shared resolver, so every widget reads an icon
    // name (and the codepoint / name-object forms) the same way. A private
    // name table here left names such as `chat` and `restart_alt` drawing the
    // error icon on an `iconButton` while the `icon` widget drew them.
    final icon = context.resolve(properties['icon']);
    IconData? iconData;
    if (icon is String || icon is Map) {
      iconData = resolveIconRef(icon);
    } else if (icon is int) {
      // Runtime codepoint + family — not const-able.
      // ignore: non_const_argument_for_const_parameter
      iconData = IconData(icon,
          // ignore: non_const_argument_for_const_parameter
          fontFamily: stringOf(properties['fontFamily'], context));
    }

    iconData ??= Icons.error;

    // Callback property: onTap as primary, event name 'click' as fallback
    final clickAction = actionOf(properties['onTap'] ?? properties['click'], context);
    final onPressed = clickAction != null
        ? () => context.handleAction(clickAction)
        : null;

    // `size` (canonical) and `enabled`. `iconSize` kept as legacy.
    final size = numberOf(properties['size'], context) ??
        numberOf(properties['iconSize'], context) ??
        24.0;
    final enabled = boolOf(properties['enabled'], context) ?? true;

    final button = IconButton(
      icon: Icon(iconData),
      onPressed: enabled ? onPressed : null,
      iconSize: size,
      color: resolveColor(properties['color'], context),
      disabledColor: resolveColor(properties['disabledColor'], context),
      splashColor: resolveColor(properties['splashColor'], context),
      highlightColor: resolveColor(properties['highlightColor'], context),
      tooltip: context.resolve(properties['tooltip']),
      padding:
          parseInsets(properties['padding']) ?? const EdgeInsets.all(8.0),
      alignment: alignmentOf(properties['alignment'], context) ?? Alignment.center,
      splashRadius: numberOf(properties['splashRadius'], context),
      enableFeedback: properties['enableFeedback'] ?? true,
    );
    // The button is its own tooltip, press and disabled look.
    return applyCommonWrappers(
      button,
      {...properties}
        ..remove('tooltip')
        ..remove('click')
        ..remove('enabled'),
      context,
    );
  }
}
