/// How a path of the binding namespace is written, and who answers it.
library binding_source;

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' show DslRule;

import '../platform/host_platform.dart';
import '../renderer/render_context.dart';
import '../utils/json_path.dart';

/// A path as a document writes it: `a.b[0]["c.d"]`.
class BindingPath {
  BindingPath._(this.prefix, this.steps, {this.isAmbiguous = false});

  /// What stands before the first step: `client`, `channels`.
  final String prefix;

  /// What is stepped into below the prefix, in order.
  final List<String> steps;

  /// Whether a step holds a `-` outside quotes, which may as well be a
  /// subtraction: what names nothing is then read as an expression.
  final bool isAmbiguous;

  /// The steps as one dotted name.
  String get name => steps.join('.');

  static final RegExp _prefix = RegExp(r'^[A-Za-z_]\w*');
  static final RegExp _step = RegExp(
      r"""\.([^\s.\[\]"'(){}?:+*/%<>=!&|,]+)|\[(\d+)\]|\["([^"]*)"\]|\['([^']*)'\]""");

  /// [source] as a path; null where it is an expression.
  static BindingPath? parse(String source) {
    final text = source.trim();
    final prefix = _prefix.matchAsPrefix(text);
    if (prefix == null) return null;
    final steps = <String>[];
    var isAmbiguous = false;
    var at = prefix.end;
    while (at < text.length) {
      final match = _step.matchAsPrefix(text, at);
      if (match == null) return null;
      final plain = match.group(1);
      isAmbiguous |= plain != null && plain.contains('-');
      steps.add(
          plain ?? match.group(2) ?? match.group(3) ?? match.group(4) ?? '');
      at = match.end;
    }
    return BindingPath._(prefix.group(0)!, steps, isAmbiguous: isAmbiguous);
  }

  /// The path of an [expression] that is one binding of [prefix] and nothing
  /// beside it.
  static BindingPath? ofBinding(String expression, String prefix) {
    if (!expression.startsWith('{{') || !expression.endsWith('}}')) return null;
    if (expression.length < 4) return null;
    final path = parse(expression.substring(2, expression.length - 2));
    return path != null && path.prefix == prefix && path.steps.isNotEmpty
        ? path
        : null;
  }

  /// This path, one step further.
  BindingPath then(String step) => BindingPath._(prefix, [...steps, step]);

  /// [value] at [steps], read as a state path is: `items[0].name`,
  /// `items.0.name` and `items.length` are all paths.
  static dynamic walk(dynamic value, Iterable<String> steps) {
    dynamic current = value;
    for (final step in steps) {
      if (current == null) return null;
      if (current is Map && current.containsKey(step)) {
        current = current[step];
      } else if (step.contains('.')) {
        return null;
      } else {
        current = JsonPath.get({'value': current}, 'value.$step');
      }
    }
    return current;
  }

  @override
  String toString() => '$prefix.$name';
}

/// Who answers one prefix of the binding namespace.
///
/// A source keeps no value for a period of time: every read asks again. What
/// changed is told to [BindingEngine.changed].
abstract interface class PathSource {
  /// Whether [path] belongs to this source. A path under the prefix that
  /// does not is the document's own state.
  bool owns(BindingPath path, RenderContext context);

  /// The value at [path], as a document drawn in [context] reads it.
  Object? read(BindingPath path, RenderContext context);
}

/// `runtime.*`: what the runtime says of itself.
class RuntimeBindingSource implements PathSource {
  RuntimeBindingSource(this._version, this._client);

  final String _version;

  /// Reads a `client` path in a context.
  final Object? Function(BindingPath path, RenderContext context) _client;

  static final BindingPath _networkType =
      BindingPath.parse('client.network.type')!;

  static final Map<String, BindingPath> _sameAs = {
    'orientation': BindingPath.parse('client.orientation')!,
    'locale': BindingPath.parse('client.locale')!,
    'debug': BindingPath.parse('client.isDebug')!,
    'networkStatus': BindingPath.parse('client.network.status')!,
  };

  @override
  bool owns(BindingPath path, RenderContext context) =>
      path.name == 'version' ||
      path.name == 'formFactor' ||
      path.name == 'platform' ||
      path.name == 'networkType' ||
      _sameAs.containsKey(path.name);

  @override
  Object? read(BindingPath path, RenderContext context) => switch (path.name) {
        // The highest DSL version this runtime implements.
        'version' => _version,
        // The active class (14 §14.1.3), the same answer responsive values
        // and widgets use.
        'formFactor' => context.formFactorName,
        // Read through the tree, so what shows it is drawn again when the
        // window turns.
        'orientation' when context.orientationName != null =>
          context.orientationName,
        // The operating system (14 §14.5), the device class below 1.5.
        'platform' => DslRule.platformIsNamed
                .holds(context.documentScope.dslVersion)
            ? HostPlatform.name
            : HostPlatform.category,
        // Null where the kind is not known (15 §15.1).
        'networkType' => switch (_client(_networkType, context)) {
            'unknown' => null,
            final type => type,
          },
        final name => _client(_sameAs[name]!, context),
      };
}

/// `i18n.*` inside a larger expression: the translation of a key.
class I18nBindingSource implements PathSource {
  const I18nBindingSource();

  @override
  bool owns(BindingPath path, RenderContext context) => path.steps.isNotEmpty;

  @override
  Object? read(BindingPath path, RenderContext context) =>
      context.i18nManager.translate(path.name);
}
