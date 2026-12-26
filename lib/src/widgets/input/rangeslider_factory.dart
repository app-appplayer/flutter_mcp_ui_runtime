import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import '../../renderer/render_context.dart';
import '../widget_factory.dart';

/// Factory for RangeSlider widgets
class RangeSliderWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Binding shorthand — read from state path if set.
    final binding = (stringOf(properties['binding'], context)) ??
        (stringOf(properties['bindTo'], context));
    final dynamic rawValue = boundValueOf(properties, context,
        valueKeys: const ['value', 'values'],
        bindingKeys: const ['binding', 'bindTo']);
    final values = _parseRangeValues(rawValue) ?? const RangeValues(0.2, 0.8);
    final min = numberOf(properties['min'], context) ?? 0.0;
    final max = numberOf(properties['max'], context) ?? 1.0;
    final divisions = dimensionOf(properties['divisions'], context)?.toInt();
    final labels = _parseRangeLabels(properties['labels'], context);
    final activeColor = parseColor(context.resolve(properties['activeColor']), context);
    final inactiveColor =
        parseColor(context.resolve(properties['inactiveColor']), context);

    // Extract action handlers
    final onChange = actionOf(properties['onChange'] ?? properties['change'], context);
    final onChangeStart = actionOf(properties['onChangeStart'], context);
    final onChangeEnd = actionOf(properties['onChangeEnd'], context);

    final shown = RangeValues(
      values.start.clamp(min, max).toDouble(),
      values.end.clamp(min, max).toDouble(),
    );
    final slider = RangeSlider(
      values: shown,
      min: min,
      max: max,
      divisions: divisions,
      labels: labels,
      activeColor: activeColor,
      inactiveColor: inactiveColor,
      // When `binding` is set, the runtime performs two-way
      // binding (read + write) automatically. `onChange` is optional; the
      // handler must be wired when either `binding` or an explicit
      // `onChange` action is present so the RangeSlider is interactive.
      onChanged: (binding != null || onChange != null)
          ? (newValues) {
              final payload = {
                'start': newValues.start,
                'end': newValues.end,
              };
              // Persist to state when `binding` (canonical) or legacy
              // `bindTo` is provided.
              final path = binding ?? (stringOf(properties['bindTo'], context));
              if (path != null) {
                context.setValue(path, payload);
              }
              if (onChange != null) {
                final eventData = Map<String, dynamic>.from(onChange);
                if (eventData['value'] == '{{event.value}}') {
                  eventData['value'] = payload;
                }
                context.actionHandler.execute(eventData, context);
              }
            }
          : null,
      onChangeStart: onChangeStart != null
          ? (values) {
              final eventData = Map<String, dynamic>.from(onChangeStart);
              if (eventData['value'] == '{{event.value}}') {
                eventData['value'] = {
                  'start': values.start,
                  'end': values.end,
                };
              }
              context.actionHandler.execute(eventData, context);
            }
          : null,
      onChangeEnd: onChangeEnd != null
          ? (values) {
              final eventData = Map<String, dynamic>.from(onChangeEnd);
              if (eventData['value'] == '{{event.value}}') {
                eventData['value'] = {
                  'start': values.start,
                  'end': values.end,
                };
              }
              context.actionHandler.execute(eventData, context);
            }
          : null,
    );

    return applyCommonWrappers(
        _RangeKeys(
          values: shown,
          min: min,
          max: max,
          divisions: divisions,
          onChanged: slider.onChanged,
          onChangeStart: slider.onChangeStart,
          onChangeEnd: slider.onChangeEnd,
          child: slider,
        ),
        properties,
        context);
  }

  RangeValues? _parseRangeValues(dynamic values) {
    if (values == null) return null;

    if (values is Map<String, dynamic>) {
      final start = values['start']?.toDouble() ?? 0.0;
      final end = values['end']?.toDouble() ?? 1.0;
      return RangeValues(start, end);
    }

    if (values is List && values.length >= 2) {
      return RangeValues(
        values[0].toDouble(),
        values[1].toDouble(),
      );
    }

    return null;
  }

  RangeLabels? _parseRangeLabels(dynamic labels, RenderContext context) {
    if (labels == null) return null;

    if (labels is Map<String, dynamic>) {
      final start = context.resolve<String?>(labels['start']);
      final end = context.resolve<String?>(labels['end']);
      if (start != null && end != null) {
        return RangeLabels(start, end);
      }
    }

    if (labels is List && labels.length >= 2) {
      final start = context.resolve<String?>(labels[0]);
      final end = context.resolve<String?>(labels[1]);
      if (start != null && end != null) {
        return RangeLabels(start, end);
      }
    }

    return null;
  }
}

/// Arrow Left and Right step the thumb that has the focus (13 §13.4.3):
/// Flutter's range slider gives each thumb a focus stop and answers no key
/// on it.
class _RangeKeys extends StatefulWidget {
  const _RangeKeys({
    required this.values,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
    required this.onChangeStart,
    required this.onChangeEnd,
    required this.child,
  });

  final RangeValues values;
  final double min;
  final double max;
  final int? divisions;
  final void Function(RangeValues values)? onChanged;
  final void Function(RangeValues values)? onChangeStart;
  final void Function(RangeValues values)? onChangeEnd;
  final Widget child;

  @override
  State<_RangeKeys> createState() => _RangeKeysState();
}

class _RangeKeysState extends State<_RangeKeys> {
  final FocusNode _around = FocusNode(
    debugLabel: 'rangeSlider',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void dispose() {
    _around.dispose();
    super.dispose();
  }

  void _step(int steps) {
    // The stops of the two thumbs, the start first.
    final onStart = _around.descendants.firstOrNull?.hasFocus ?? false;
    final RangeValues(:start, :end) = widget.values;
    // Without divisions, as far as one press moves Flutter's own slider.
    final by =
        steps * (widget.max - widget.min) / (widget.divisions ?? 20);
    final next = onStart
        ? RangeValues((start + by).clamp(widget.min, end).toDouble(), end)
        : RangeValues(start, (end + by).clamp(start, widget.max).toDouble());
    if (next == widget.values) return;
    widget.onChangeStart?.call(widget.values);
    widget.onChanged?.call(next);
    widget.onChangeEnd?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final right = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _step(right),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _step(-right),
      },
      child: Focus(focusNode: _around, child: widget.child),
    );
  }
}
