import 'dart:io';

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show ActionSpecRegistry, WidgetSpecRegistry;
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Every property the language declares is named in the code that serves it.
/// A name in the source is no proof that the property works — the behaviour
/// tests are — but a name that is nowhere is proof that it does not.
void main() {
  final sources = <String, String>{
    for (final file in Directory('lib/src').listSync(recursive: true))
      if (file is File && file.path.endsWith('.dart'))
        p.normalize(file.path): file.readAsStringSync(),
  };

  bool names(String source, String property) =>
      RegExp('[\'"]$property[\'"]').hasMatch(source) ||
      RegExp('\\b\\w*(Keys|Names)\\.$property\\b').hasMatch(source);

  /// [path] with the widget files it imports, the shared base left out: a
  /// name there says nothing about one widget.
  String reachable(String path) {
    final text = StringBuffer();
    final seen = <String>{};
    void visit(String at, int depth) {
      final source = sources[at];
      if (source == null || !seen.add(at)) return;
      text.writeln(source);
      if (depth == 0) return;
      for (final match
          in RegExp(r"^(?:import|part) '([^':]+)'", multiLine: true)
              .allMatches(source)) {
        final next =
            p.normalize(p.join(p.dirname(at), match.group(1)!));
        if (next.contains('/widgets/') &&
            !next.endsWith('widget_factory.dart')) {
          visit(next, depth - 1);
        }
      }
    }

    visit(path, 2);
    return text.toString();
  }

  final shared = [
    'lib/src/renderer/renderer.dart',
    'lib/src/widgets/widget_factory.dart',
    'lib/src/accessibility/accessibility_properties.dart',
  ].map((path) => sources[path]!).join();

  /// Read somewhere else than the widget's own files, and where.
  const elsewhere = <String, String>{
    'codeEditor.expandAll': 'nothing folds, so every region is expanded',
    'alertDialog.dismissible': 'the dialog action, which opens it',
    'customDialog.dismissible': 'the dialog action, which opens it',
    'bottomSheet.isDismissible': 'the dialog action, which opens it',
  };

  /// Handed with every property to the host part that draws them.
  const drawnByHost = {'map', 'webView', 'lottieAnimation', 'rive'};

  test('widgets', () async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'content': {'type': 'text', 'content': 'x'}
    });
    addTearDown(runtime.destroy);
    final registry = runtime.engine.widgetRegistry;

    final missing = <String>[];
    for (final MapEntry(key: type, value: spec)
        in WidgetSpecRegistry.allSpecs.entries) {
      final factory = registry.get(type);
      if (factory == null) {
        missing.add('$type (no factory)');
        continue;
      }
      final declared = RegExp('class ${factory.runtimeType}\\b');
      final path = sources.keys
          .firstWhere((path) => declared.hasMatch(sources[path]!));
      final source = reachable(path);
      for (final property in spec.parameters.keys) {
        if (property == 'type') continue;
        if (names(source, property) || names(shared, property)) continue;
        if (elsewhere.containsKey('$type.$property')) continue;
        if (drawnByHost.contains(type)) continue;
        missing.add('$type.$property');
      }
    }
    expect(missing, isEmpty);
  });

  test('actions', () {
    final handler = sources['lib/src/actions/action_handler.dart']!;
    final all = [
      for (final MapEntry(key: path, value: source) in sources.entries)
        if (path.contains('/client_actions/') ||
            path.contains('/channels/') ||
            path.contains('/dialog') ||
            path.contains('/animations/'))
          source,
    ].join();
    final missing = <String>[];
    ActionSpecRegistry.actions.forEach((type, spec) {
      for (final parameter in spec.parameters.values) {
        if (names(handler, parameter.name) || names(all, parameter.name)) {
          continue;
        }
        missing.add('$type.${parameter.name}');
      }
    });
    expect(missing, isEmpty);
  });
}
