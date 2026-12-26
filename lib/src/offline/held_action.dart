import '../renderer/render_context.dart';

/// An action whose values are those of the moment it was held (15 §15.2):
/// what the state becomes until it is sent does not change what is sent.
///
/// Its callbacks and nested actions stay as written; they run when they are
/// due.
class HeldAction {
  HeldAction._(this.values, this._from);

  factory HeldAction.of(Map<String, dynamic> action, RenderContext context) =>
      HeldAction._({
        for (final MapEntry(:key, :value) in action.entries)
          key: _staysWritten(value) ? value : context.resolve<dynamic>(value),
      }, context);

  /// The action with its values in place.
  final Map<String, dynamic> values;
  final RenderContext _from;

  static bool _staysWritten(Object? value) => switch (value) {
        Map() => value.containsKey('type') || value.containsKey('binding'),
        List() => value.any((item) => item is Map && _staysWritten(item)),
        _ => false,
      };

  static const String _variable = '_held';

  /// The action and the context to run it in. A value that reads like an
  /// expression — text a person typed — is handed over by reference, so it is
  /// not evaluated.
  (Map<String, dynamic>, RenderContext) get runnable {
    final held = <String, Object?>{};
    Object? carry(Object? value) {
      if (value is Map && !_staysWritten(value)) {
        return <String, dynamic>{
          for (final MapEntry(:key, :value) in value.entries)
            '$key': carry(value),
        };
      }
      if (!_readsLikeExpression(value)) return value;
      final name = 'v${held.length}';
      held[name] = value;
      return '{{$_variable.$name}}';
    }

    final action = <String, dynamic>{
      for (final MapEntry(:key, :value) in values.entries)
        key: _staysWritten(value) ? value : carry(value),
    };
    return (
      action,
      held.isEmpty
          ? _from
          : _from.createChildContext(variables: {_variable: held}),
    );
  }

  static bool _readsLikeExpression(Object? value) => switch (value) {
        String() => value.contains('{{') || value.startsWith('i18n:'),
        Map() => value.containsKey('binding') ||
            value.values.any(_readsLikeExpression),
        List() => value.any(_readsLikeExpression),
        _ => false,
      };

  /// The same action with [changed] in the place of its values.
  HeldAction having(Map<String, dynamic> changed) =>
      HeldAction._({...values, ...changed}, _from);
}
