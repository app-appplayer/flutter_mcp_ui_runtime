// `client.*` arguments resolve their bindings in the context the action was
// dispatched from, before the permission gate weighs them; callbacks keep
// theirs for the result.

import 'dart:io';

import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/capabilities/runtime_capabilities.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart'
    show PermissionsConfig;
import 'package:flutter_mcp_ui_runtime/src/permissions/trust_level.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/runtime_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/host_parts/built_in_host_parts.dart';

class _Port implements NotificationPort {
  final List<NotificationRequest> posted = [];

  @override
  Future<NotificationFailure?> post(NotificationRequest request) async {
    posted.add(request);
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ActionHandler actions;
  late StateManager state;
  late RuntimeEngine engine;
  late RenderContext context;
  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('client_params_binding_');
    File('${tmp.path}/note.txt').writeAsStringSync('hello');

    state = StateManager()
      ..initialize(<String, dynamic>{
        'notifyMessage': 'Hello from the server',
        'storageKey': 'prefs',
        'storageValue': 'kept-value',
        'readBack': '',
        'path': '${tmp.path}/note.txt',
        'outside': '/etc/passwd',
        'msg': '',
      });
    final binding = BindingEngine();
    actions = ActionHandler();
    engine = RuntimeEngine(enableDebugMode: false);
    await engine.initialize(definition: {
      'type': 'page',
      'content': {'type': 'box'},
    });
    // The stock parts under the built-in policy, as a host that changes
    // nothing wires them.
    engine.capabilities = BuiltInHostParts.all();
    actions.capabilitiesSource = () => engine.capabilities;
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: WidgetRegistry(),
        bindingEngine: binding,
        actionHandler: actions,
        stateManager: state,
      ),
      stateManager: state,
      bindingEngine: binding,
      actionHandler: actions,
      themeManager: ThemeManager(),
      engine: engine,
    );
  });

  tearDown(() {
    engine.destroy();
    tmp.deleteSync(recursive: true);
  });

  test('client.notification posts the bound title and body', () async {
    final port = _Port();
    engine.capabilities = BuiltInHostParts.all(
        base: RuntimeCapabilities(notification: port));
    actions.permissionManager?.grant('system.notification');

    final r = await actions.execute({
      'type': 'client.notification',
      'params': {'title': 'To {{storageKey}}', 'body': '{{notifyMessage}}'},
    }, context);

    expect(r.success, isTrue, reason: r.error);
    expect(port.posted.single.title, 'To prefs');
    expect(port.posted.single.body, 'Hello from the server');
  });

  test('client.storage stores under the bound key and reads it back', () async {
    final set = await actions.execute({
      'type': 'client.storage.set',
      'params': {'key': '{{storageKey}}', 'value': '{{storageValue}}'},
    }, context);
    expect(set.success, isTrue, reason: set.error);

    // Read back under the literal key: the bound one is what was stored.
    final get = await actions.execute({
      'type': 'client.storage.get',
      'params': {'key': 'prefs'},
    }, context);
    expect(get.success, isTrue, reason: get.error);
    expect(get.data.toString(), contains('kept-value'));
    expect(get.data.toString(), isNot(contains('{{')));
  });

  test('client.readFile reads the bound path, and the gate weighs that path',
      () async {
    actions.permissionManager?.trustLevel = TrustLevel.elevated;
    actions.setPermissionsConfig(PermissionsConfig.fromJson({
      'file.read': {
        'allowedPaths': [tmp.path],
      },
    }));

    final allowed = await actions.execute({
      'type': 'client.readFile',
      'params': {'path': '{{path}}'},
    }, context);
    expect(allowed.success, isTrue, reason: allowed.error);
    expect((allowed.data as Map)['content'], 'hello');

    final refused = await actions.execute({
      'type': 'client.readFile',
      'params': {'path': '{{outside}}'},
    }, context);
    expect(refused.success, isFalse);
    expect(refused.errorCode, 'PERMISSION_DENIED');
  });

  test('callbacks keep their bindings for the result', () async {
    // No permission declared on a path with no surface: refused, and the
    // `onError` binding has to read the refusal, not an empty event.
    await actions.execute({
      'type': 'client.readFile',
      'params': {'path': '{{path}}'},
      'onError': {
        'type': 'state',
        'action': 'set',
        'binding': 'msg',
        'value': '{{event.message}}',
      },
    }, context);

    expect(state.get('msg'), isNotEmpty);
    expect(state.get('msg'), isNot(contains('{{')));
  });
}
