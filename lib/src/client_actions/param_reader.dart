/// Reads the parameters of an action as its specification writes them.
library param_reader;

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show ActionSpecRegistry, DslRule, ParameterSpec;

import '../host/document_scope.dart';

/// What the specification of an action says of its parameters: the names
/// they have and the types they take.
abstract final class ParamReader {
  static Map<String, ParameterSpec> _of(String type) =>
      ActionSpecRegistry.getActionSpec(type)?.parameters ?? const {};

  /// [action] — resolved and flattened — with every parameter under its own
  /// name, whichever of its names the document wrote.
  static Map<String, dynamic> named(String type, Map<String, dynamic> action) {
    Map<String, dynamic>? read;
    for (final spec in _of(type).values) {
      if (action[spec.name] != null) continue;
      for (final alias in spec.aliases) {
        final value = action[alias];
        if (value == null) continue;
        (read ??= {...action})[spec.name] = value;
        break;
      }
    }
    return read ?? action;
  }

  static const List<ParameterSpec> _common = [
    ParameterSpec(name: 'confirmMessage', type: String),
    ParameterSpec(name: 'requireConfirmation', type: bool),
  ];

  /// The first parameter of [action] that is of a type [type] does not take;
  /// null where every one can be read.
  static ParameterSpec? wrongType(String type, Map<String, dynamic> action) {
    for (final spec in [..._common, ..._of(type).values]) {
      final value = action[spec.name];
      if (value != null && !spec.isOfType(value as Object)) return spec;
    }
    return null;
  }

  /// An integer as a document may write it: a number or a numeric string.
  /// Anything else reads as absent.
  static int? integer(Object? value) {
    if (value is int) return value;
    if (value is num) return value.isFinite ? value.toInt() : null;
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  /// The limit a `timeout` sets: 30000 ms where it is omitted, and none for
  /// `0` (04 §4.16). Where that rule does not hold, `0` is handed over as
  /// the zero it is.
  static Duration? timeout(Object? value, DocumentScope scope) {
    final milliseconds = integer(value) ?? 30000;
    if (milliseconds <= 0 &&
        DslRule.zeroTimeoutIsNoLimit.holds(scope.dslVersion)) {
      return null;
    }
    return Duration(milliseconds: milliseconds);
  }
}
