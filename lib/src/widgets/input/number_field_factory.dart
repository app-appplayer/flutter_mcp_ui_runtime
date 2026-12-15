import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widget_factory.dart';
import '../../renderer/render_context.dart';

/// Factory for creating number input fields
class NumberFieldFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Extract properties
    final label = stringOf(properties['label'], context);
    final hint = stringOf(properties['hint'], context);
    final helperText = context.resolve(properties['helperText']) as String?;
    final suffix = stringOf(properties['suffix'], context);
    final prefix = stringOf(properties['prefix'], context);
    final min = dimensionOf(properties['min'], context);
    final max = dimensionOf(properties['max'], context);
    final step = dimensionOf(properties['step'], context) ?? 1;
    final decimals = intOf(properties['decimals'], context) ?? 0;
    // Support 'decimalPlaces' as alias for 'decimals'
    final decimalPlaces =
        dimensionOf(properties['decimalPlaces'], context)?.toInt();
    final effectiveDecimals = decimalPlaces ?? decimals;
    final format = readEnum(properties['format'], context);
    // `string | boolean`: a string is the separator, `true` groups with `,`,
    // `false` (or nothing) leaves the digits ungrouped.
    final rawSeparator =
        context.resolve<dynamic>(properties['thousandSeparator']);
    final thousandSeparator = rawSeparator == true
        ? ','
        : rawSeparator is String
            ? rawSeparator
            : '';
    final enabled = context.resolve(properties['enabled'] ?? true) as bool;

    // Handle error property
    final errorValue = context.resolve(properties['error']);
    final String? errorText;
    if (errorValue is String && errorValue.isNotEmpty) {
      errorText = errorValue;
    } else if (errorValue == true) {
      errorText = 'Invalid value';
    } else {
      errorText = null;
    }

    final binding = stringOf(properties['binding'], context);
    final rawValue = boundValueOf(properties, context);
    final currentValue = rawValue is num
        ? rawValue
        : rawValue == null
            ? null
            : num.tryParse(rawValue.toString());

    /// The display form of a number: `decimalPlaces` digits always (`0`
    /// writes `200`, not `200.0`), then grouped, then put into `format`.
    String display(num? value) {
      if (value == null) return '';
      var text = value.toStringAsFixed(effectiveDecimals);
      if (thousandSeparator.isNotEmpty) {
        text = _applyThousandSeparator(text, thousandSeparator);
      }
      if (format != null) text = format.replaceAll('{value}', text);
      return text;
    }

    /// The number a text stands for, or null when it holds none yet.
    ///
    /// The field's text is presentation: it may carry a thousand separator and
    /// a `format` wrapper ("$1,234 kg"). Everything that is not part of a
    /// number is dropped before parsing. Text that is only on its way to a
    /// number (`-`, `.`, `-.`) parses to null like an empty field; `typed`
    /// tells the two apart.
    String stripped(String text) {
      final ungrouped = thousandSeparator.isNotEmpty
          ? text.replaceAll(thousandSeparator, '')
          : text;
      return ungrouped.replaceAll(RegExp(r'[^0-9.\-]'), '');
    }

    num? parse(String text) {
      final digits = stripped(text);
      if (digits.isEmpty) return null;
      return double.tryParse(digits);
    }

    /// Values are written at the field's precision; with no decimal places
    /// the binding holds an integer.
    num round(num value) => effectiveDecimals > 0
        ? double.parse(value.toStringAsFixed(effectiveDecimals))
        : value.round();

    // `FilteringTextInputFormatter.allow` takes a pattern matching ALLOWED
    // CHARACTERS. An anchored whole-string pattern (`^\-?\d*$`) matches
    // nothing in a string that does not match in full, so one stray
    // keystroke would empty the whole field instead of being dropped.
    final separator =
        thousandSeparator.isEmpty ? '' : RegExp.escape(thousandSeparator);
    final inputFormatters = <TextInputFormatter>[
      FilteringTextInputFormatter.allow(
        RegExp(effectiveDecimals > 0
            ? '[0-9.\\-$separator]'
            : '[0-9\\-$separator]'),
      ),
    ];

    /// Runs the document's `onChange` with the new value visible as
    /// `{{event.value}}`.
    ///
    /// The event is published through a child context like every other input
    /// widget; the substitution of `{{event.value}}` keys inside `params` is
    /// kept for documents written against it.
    void fireChange(num? value) {
      final changeAction = properties['onChange'] ?? properties['change'];
      if (changeAction is! Map<String, dynamic>) return;
      final eventData = Map<String, dynamic>.from(changeAction);
      if (eventData['params'] is Map<String, dynamic>) {
        final params = Map<String, dynamic>.from(
            eventData['params'] as Map<String, dynamic>);
        params.forEach((key, raw) {
          if (raw == '{{event.value}}') params[key] = value;
        });
        eventData['params'] = params;
      }
      context.actionHandler.execute(
        eventData,
        context.createChildContext(
          variables: {
            'event': {'value': value, 'type': 'change'},
          },
        ),
      );
    }

    void write(num? value) {
      if (binding != null) context.setValue(binding, value);
      fireChange(value);
    }

    // `showStepper: false` leaves keyboard entry only — the document says the
    // field takes numbers, not that it must offer buttons for them.
    final showStepper =
        context.resolve<bool>(properties['showStepper'] ?? true);

    final field = _NumberField(
      value: currentValue,
      // A bound value that is not a number at all is shown as it is:
      // blanking it would hide what the state actually holds.
      shown: currentValue != null
          ? display(currentValue)
          : rawValue?.toString() ?? '',
      display: display,
      parse: parse,
      isPartial: (text) {
        final digits = stripped(text);
        return digits.isNotEmpty && double.tryParse(digits) == null;
      },
      round: round,
      write: write,
      step: step,
      min: min,
      max: max,
      stepper: step > 0 && showStepper,
      enabled: enabled,
      decimal: effectiveDecimals > 0,
      inputFormatters: inputFormatters,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helperText,
        errorText: errorText,
        suffixText: suffix,
        prefixText: prefix,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
    );

    return applyCommonWrappers(field, properties, context);
  }

  /// Apply thousand separator to a numeric string
  String _applyThousandSeparator(String value, String separator) {
    // Split into integer and decimal parts
    final parts = value.split('.');
    final integerPart = parts[0];
    final decimalPart = parts.length > 1 ? '.${parts[1]}' : '';

    // Determine if negative
    final isNegative = integerPart.startsWith('-');
    final digits = isNegative ? integerPart.substring(1) : integerPart;

    // Apply thousand separator from right to left
    final buffer = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) {
        buffer.write(separator);
      }
      buffer.write(digits[i]);
    }

    return '${isNegative ? '-' : ''}$buffer$decimalPart';
  }
}

/// The entry itself.
///
/// Stateful so one text controller lives as long as the field: a controller
/// rebuilt from the bound value on every build rewrote the text while it was
/// being typed — `-` became an empty field (it is not a number yet, so the
/// binding went null) and `3` became `3.0` the moment it was written back.
class _NumberField extends StatefulWidget {
  const _NumberField({
    required this.value,
    required this.shown,
    required this.display,
    required this.parse,
    required this.isPartial,
    required this.round,
    required this.write,
    required this.step,
    required this.min,
    required this.max,
    required this.stepper,
    required this.enabled,
    required this.decimal,
    required this.inputFormatters,
    required this.decoration,
  });

  final num? value;

  /// The bound value in display form.
  final String shown;
  final String Function(num?) display;
  final num? Function(String) parse;
  final bool Function(String) isPartial;
  final num Function(num) round;
  final void Function(num?) write;
  final num step;
  final num? min;
  final num? max;
  final bool stepper;
  final bool enabled;
  final bool decimal;
  final List<TextInputFormatter> inputFormatters;
  final InputDecoration decoration;

  @override
  State<_NumberField> createState() => _NumberFieldState();
}

class _NumberFieldState extends State<_NumberField> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.shown);
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  static bool _same(num? a, num? b) => a == null ? b == null : a == b;

  void _show(String text) {
    if (_controller.text == text) return;
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// Leaving the field rewrites what was typed in the display form; text
  /// that never became a number falls back to the bound value.
  void _onFocusChange() {
    if (!_focus.hasFocus) _show(widget.shown);
  }

  /// The bound value reaches the text unless it is the number being typed.
  ///
  /// While focused, the text stays as typed when the value did not change
  /// (another part of the page rebuilt) or when it is the number the text
  /// already stands for (this field's own write coming back). A value changed
  /// from outside — a reset, a tool answer — replaces it.
  @override
  void didUpdateWidget(covariant _NumberField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus) {
      _show(widget.shown);
      return;
    }
    if (_same(widget.value, oldWidget.value)) return;
    if (_same(widget.value, widget.parse(_controller.text))) return;
    _show(widget.shown);
  }

  void _onChanged(String text) {
    // `-`, `.`: on the way to a number, not a value yet.
    if (widget.isPartial(text)) return;
    final parsed = widget.parse(text);
    widget.write(parsed == null ? null : widget.round(parsed));
  }

  void _stepBy(num delta) {
    final current = widget.parse(_controller.text) ?? widget.value ?? 0;
    final next = widget.round(current + delta);
    if (delta < 0 && widget.min != null && next < widget.min!) return;
    if (delta > 0 && widget.max != null && next > widget.max!) return;
    _show(widget.display(next));
    widget.write(next);
  }

  @override
  Widget build(BuildContext context) {
    Widget field = TextField(
      controller: _controller,
      focusNode: _focus,
      keyboardType: TextInputType.numberWithOptions(
        decimal: widget.decimal,
        signed: widget.min == null || widget.min! < 0,
      ),
      inputFormatters: widget.inputFormatters,
      decoration: widget.decoration,
      enabled: widget.enabled,
      onChanged: _onChanged,
    );
    if (!widget.stepper) return field;
    return Row(
      children: [
        IconButton(
          icon: const Icon(Icons.remove),
          onPressed: widget.enabled ? () => _stepBy(-widget.step) : null,
        ),
        Expanded(child: field),
        IconButton(
          icon: const Icon(Icons.add),
          onPressed: widget.enabled ? () => _stepBy(widget.step) : null,
        ),
      ],
    );
  }
}
