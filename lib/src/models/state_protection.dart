/// State paths an application protects from its own actions (07 §7.4.1).
library state_protection;

/// The `security.state` block of an application.
class StateProtection {
  const StateProtection({this.readOnly = const [], this.protected = const []});

  static const StateProtection none = StateProtection();

  /// Reads the block from an application definition's `security`.
  factory StateProtection.of(Object? security) {
    final state = security is Map ? security['state'] : null;
    if (state is! Map) return none;
    List<String> paths(Object? value) => [
          if (value is List)
            for (final path in value)
              if (path is String && path.trim().isNotEmpty) _bare(path),
        ];
    return StateProtection(
      readOnly: paths(state['readOnlyPaths']),
      protected: paths(state['protectedPaths']),
    );
  }

  /// Paths no `state` action may write.
  final List<String> readOnly;

  /// Paths a `state` action writes only with elevated trust.
  final List<String> protected;

  bool isReadOnly(String path) => _covers(readOnly, path);

  bool isProtected(String path) => _covers(protected, path);

  /// A write reaches a listed path at the path itself, below it, and above
  /// it: writing `user` replaces `user.id` with it.
  static bool _covers(List<String> listed, String path) {
    final written = _bare(path);
    return listed.any((entry) =>
        written == entry ||
        written.startsWith('$entry.') ||
        entry.startsWith('$written.'));
  }

  /// [path] as the state tree names it: without the prefix that names the
  /// scope, and with an index as one more step (`a[0].b` is `a.0.b`).
  static String _bare(String path) {
    var bare = path.trim();
    if (bare.startsWith('{{') && bare.endsWith('}}')) {
      bare = bare.substring(2, bare.length - 2).trim();
    }
    for (final prefix in const ['app.', 'page.', 'state.']) {
      if (bare.startsWith(prefix)) {
        bare = bare.substring(prefix.length);
        break;
      }
    }
    return bare.replaceAllMapped(
        RegExp(r'\[([^\]]*)\]'), (match) => '.${match[1]}');
  }
}
