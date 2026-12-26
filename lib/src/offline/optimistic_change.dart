import 'package:collection/collection.dart';

import '../actions/action_result.dart';
import '../renderer/render_context.dart';
import 'conflict_resolver.dart';

/// The change an action makes to the state before its answer is there
/// (15 §15.6).
class OptimisticChange {
  OptimisticChange._(this._context, this._run, this._rollbackOn, this._rollback,
      this._writes);

  /// Applies `optimistic.apply` of an action; null where it has none.
  static Future<OptimisticChange?> apply(
    Object? written,
    RenderContext context,
    Future<ActionResult> Function(Object? action, RenderContext context) run,
  ) async {
    if (written is! Map || written['apply'] == null) return null;
    final writes = <_Write>[];
    _collect(written['apply'], writes);
    for (final write in writes) {
      write.before = context.getValue(write.path);
    }
    final applied = await run(written['apply'], context);
    if (!applied.success) return null;
    for (final write in writes) {
      write.after = context.getValue(write.path);
    }
    return OptimisticChange._(
        context, run, written['rollbackOn'], written['rollback'], writes);
  }

  final RenderContext _context;
  final Future<ActionResult> Function(Object? action, RenderContext context)
      _run;
  final Object? _rollbackOn;
  final Object? _rollback;
  final List<_Write> _writes;

  static void _collect(Object? action, List<_Write> into) {
    if (action is List) {
      for (final each in action) {
        _collect(each, into);
      }
    } else if (action is Map) {
      if (action['type'] == 'state') {
        final path = action['binding'] ?? action['path'];
        if (path is String && !into.any((write) => write.path == path)) {
          into.add(_Write(path, action['action']));
        }
      } else {
        _collect(action['actions'], into);
      }
    }
  }

  /// Takes the change back after [failure], where the action asks for it.
  Future<void> undo(ActionResult failure) async {
    final conflict = failure.errorCode == ConflictResolver.conflictCode;
    if (_rollbackOn == (conflict ? 'error' : 'conflict')) return;
    if (_rollback != null) {
      await _run(_rollback, _context);
      return;
    }
    for (final write in _writes) {
      final (changed, value) =
          write.inverse(_context.getValue<Object?>(write.path));
      if (changed) _context.setValue(write.path, value, source: 'action');
    }
  }
}

class _Write {
  _Write(this.path, this.operation);

  final String path;
  final Object? operation;
  Object? before;
  Object? after;

  static const DeepCollectionEquality _same = DeepCollectionEquality();

  /// What the state holds without this change. Writes made since stay: a sum
  /// or a list loses this change alone, and any other value goes back only
  /// where nothing else has written it.
  (bool, Object?) inverse(Object? now) {
    final before = this.before, after = this.after;
    if (_same.equals(now, after)) return (true, before);
    switch (operation) {
      case 'increment' || 'decrement'
          when now is num && after is num && (before is num || before == null):
        return (true, now - (after - (before as num? ?? 0)));
      case 'append' || 'push' || 'pop' || 'remove' || 'removeAt'
          when now is List && after is List:
        final was = before is List ? before : const [];
        final result = [...now];
        for (final item in _without(after, was)) {
          final at = result.lastIndexWhere((each) => _same.equals(each, item));
          if (at >= 0) result.removeAt(at);
        }
        for (final item in _without(was, after)) {
          final at = was.indexWhere((each) => _same.equals(each, item));
          result.insert(at.clamp(0, result.length), item);
        }
        return (true, result);
      default:
        return (false, null);
    }
  }

  /// The items of [list] that [other] has not, counting repeats.
  static List<Object?> _without(List<Object?> list, List<Object?> other) {
    final rest = [...other];
    return [
      for (final item in list)
        if (rest.indexWhere((each) => _same.equals(each, item)) case final at
            when at >= 0)
          ...() {
            rest.removeAt(at);
            return const <Object?>[];
          }()
        else
          item,
    ];
  }
}
