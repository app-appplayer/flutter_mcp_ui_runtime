// The copy control of `codeEditor` writes through the host's clipboard part
// (spec 06 §6.6). A part that fails is the host's to hear about: the press
// ends there, and nothing reaches the zone as an unhandled error.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_test/flutter_test.dart';

class _Clipboard implements ClipboardPort {
  Object? failWith;
  final List<String> written = [];

  @override
  Future<String?> read(HostRequest request) async => null;

  @override
  Future<void> write(HostRequest request, String text) async {
    if (failWith != null) throw failWith!;
    written.add(text);
  }
}

class _Heard implements FailureSink {
  final List<HostFailure> seen = [];

  @override
  void report(HostFailure failure) => seen.add(failure);
}

void main() {
  late _Clipboard clipboard;
  late _Heard heard;
  late RenderContext context;

  setUp(() {
    clipboard = _Clipboard();
    heard = _Heard();
    final state = StateManager()..initialize(<String, dynamic>{});
    final registry = WidgetRegistry();
    DefaultWidgets.registerAll(registry);
    final bindings = BindingEngine();
    final parts = RuntimeCapabilities(clipboard: clipboard, failures: heard);
    final actions = ActionHandler()..capabilitiesSource = () => parts;
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: registry,
        bindingEngine: bindings,
        actionHandler: actions,
        stateManager: state,
      ),
      stateManager: state,
      bindingEngine: bindings,
      actionHandler: actions,
      themeManager: ThemeManager.instance,
    );
  });

  Future<void> pressCopy(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 300,
          child: context.renderer.renderWidget(const {
            'type': 'codeEditor',
            'code': 'final a = 1;',
            'copyable': true,
          }, context),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.copy));
    await tester.pumpAndSettle();
  }

  testWidgets('the text goes to the host\'s clipboard part', (tester) async {
    await pressCopy(tester);

    expect(clipboard.written, ['final a = 1;']);
    expect(heard.seen, isEmpty);
  });

  testWidgets('a refusal is handed to the host with its code', (tester) async {
    clipboard.failWith = const HostError.denied('not here');

    await pressCopy(tester);

    expect(heard.seen.single.code, 'PERMISSION_DENIED');
    expect(heard.seen.single.action, 'codeEditor.copy');
  });

  testWidgets('a part that fails without a code is FAILED, and not fatal',
      (tester) async {
    clipboard.failWith = StateError('pasteboard busy');

    await pressCopy(tester);

    expect(tester.takeException(), isNull);
    expect(heard.seen.single.code, 'FAILED');
    expect(heard.seen.single.action, 'codeEditor.copy');
  });
}
